//! Book identity: content hash (spec 3.2).

use sha2::{Digest, Sha256};
use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::path::Path;

/// 4 MiB.
pub const N: u64 = 4 * 1024 * 1024;
const PREFIX: &[u8; 8] = b"folio-v1";

/// Compute the `book_id` of any seekable reader of known size.
/// Never reads more than 2N bytes and never reads the whole file into memory.
pub fn book_id_from_reader<R: Read + Seek>(r: &mut R, size: u64) -> io::Result<String> {
    let mut h = Sha256::new();
    h.update(PREFIX);
    h.update(size.to_le_bytes());
    let mut buf = vec![0u8; 256 * 1024];
    let mut feed = |r: &mut R, mut remaining: u64, h: &mut Sha256| -> io::Result<()> {
        while remaining > 0 {
            let n = remaining.min(buf.len() as u64) as usize;
            r.read_exact(&mut buf[..n])?;
            h.update(&buf[..n]);
            remaining -= n as u64;
        }
        Ok(())
    };
    r.seek(SeekFrom::Start(0))?;
    if size <= 2 * N {
        feed(r, size, &mut h)?;
    } else {
        feed(r, N, &mut h)?;
        r.seek(SeekFrom::Start(size - N))?;
        feed(r, N, &mut h)?;
    }
    Ok(hex(&h.finalize()))
}

/// Compute the `book_id` of a file on disk.
pub fn book_id_of_file(path: &Path) -> io::Result<String> {
    let mut f = File::open(path)?;
    let size = f.metadata()?.len();
    book_id_from_reader(&mut f, size)
}

fn hex(bytes: &[u8]) -> String {
    const D: &[u8; 16] = b"0123456789abcdef";
    let mut s = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        s.push(D[(b >> 4) as usize] as char);
        s.push(D[(b & 15) as usize] as char);
    }
    s
}

/// Check a file header for `%PDF-` within the first 1024 bytes (spec 2.2 step 2).
pub fn looks_like_pdf(path: &Path) -> bool {
    let ext_ok = path
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.eq_ignore_ascii_case("pdf"))
        .unwrap_or(false);
    if !ext_ok {
        return false;
    }
    let mut head = [0u8; 1024];
    let n = match File::open(path).and_then(|mut f| f.read(&mut head)) {
        Ok(n) => n,
        Err(_) => return false,
    };
    head[..n].windows(5).any(|w| w == b"%PDF-")
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    /// Virtual reader producing byte[i] = i mod 251 without allocating the file.
    struct Pattern {
        size: u64,
        pos: u64,
    }
    impl Read for Pattern {
        fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
            let n = (self.size - self.pos).min(buf.len() as u64) as usize;
            for (i, b) in buf[..n].iter_mut().enumerate() {
                *b = ((self.pos + i as u64) % 251) as u8;
            }
            self.pos += n as u64;
            Ok(n)
        }
    }
    impl Seek for Pattern {
        fn seek(&mut self, p: SeekFrom) -> io::Result<u64> {
            self.pos = match p {
                SeekFrom::Start(s) => s,
                SeekFrom::End(e) => (self.size as i64 + e) as u64,
                SeekFrom::Current(c) => (self.pos as i64 + c) as u64,
            };
            Ok(self.pos)
        }
    }

    #[derive(serde::Deserialize)]
    struct Vector {
        size: u64,
        book_id: String,
    }

    #[test]
    fn spec_test_vectors() {
        let raw = include_str!("../../../shared/book_id_vectors.json");
        let vectors: Vec<Vector> = serde_json::from_str(raw).unwrap();
        assert_eq!(vectors.len(), 3);
        for v in vectors {
            let mut r = Pattern {
                size: v.size,
                pos: 0,
            };
            assert_eq!(
                book_id_from_reader(&mut r, v.size).unwrap(),
                v.book_id,
                "size {}",
                v.size
            );
        }
    }

    #[test]
    fn real_file_matches_reader() {
        let data: Vec<u8> = (0..1000u32).map(|i| (i % 251) as u8).collect();
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("x.pdf");
        std::fs::write(&p, &data).unwrap();
        let mut c = Cursor::new(data);
        assert_eq!(
            book_id_of_file(&p).unwrap(),
            book_id_from_reader(&mut c, 1000).unwrap()
        );
    }

    #[test]
    fn pdf_header_detection() {
        let dir = tempfile::tempdir().unwrap();
        let ok = dir.path().join("a.PDF");
        std::fs::write(&ok, b"\n\n  %PDF-1.7\n").unwrap();
        assert!(looks_like_pdf(&ok));
        let bad = dir.path().join("b.pdf");
        std::fs::write(&bad, b"hello").unwrap();
        assert!(!looks_like_pdf(&bad));
        let wrong_ext = dir.path().join("c.txt");
        std::fs::write(&wrong_ext, b"%PDF-1.7").unwrap();
        assert!(!looks_like_pdf(&wrong_ext));
    }
}
