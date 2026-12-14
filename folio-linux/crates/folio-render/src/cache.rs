//! LRU bitmap/texture cache with a byte budget (spec 2.10 #5, PERF-6).

use crate::theme::PixelTheme;
use std::collections::HashMap;
use std::hash::Hash;

pub const WIDTH_BUCKET: u32 = 64;

/// Round a pixel width up to the 64 px bucket.
pub fn bucket(width: u32) -> u32 {
    width.div_ceil(WIDTH_BUCKET).max(1) * WIDTH_BUCKET
}

/// Cache key: (doc, page, width bucket, theme processing, crop hash, quality level).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct CacheKey {
    pub doc: u32,
    pub page: usize,
    pub width_bucket: u32,
    pub theme: PixelTheme,
    pub preserve_images: bool,
    pub crop_hash: u64,
    /// 0 = low-resolution preview, 1 = full.
    pub quality: u8,
}

struct Slot<V> {
    value: V,
    bytes: usize,
    tick: u64,
}

pub struct LruCache<K: Eq + Hash + Copy, V> {
    map: HashMap<K, Slot<V>>,
    bytes: usize,
    limit: usize,
    tick: u64,
}

impl<K: Eq + Hash + Copy, V> LruCache<K, V> {
    pub fn new(limit_bytes: usize) -> Self {
        Self {
            map: HashMap::new(),
            bytes: 0,
            limit: limit_bytes,
            tick: 0,
        }
    }
    pub fn bytes(&self) -> usize {
        self.bytes
    }
    pub fn limit(&self) -> usize {
        self.limit
    }
    pub fn len(&self) -> usize {
        self.map.len()
    }
    pub fn is_empty(&self) -> bool {
        self.map.is_empty()
    }
    pub fn set_limit(&mut self, limit: usize, protected: &dyn Fn(&K) -> bool) {
        self.limit = limit;
        self.evict(protected);
    }
    pub fn get(&mut self, k: &K) -> Option<&V> {
        self.tick += 1;
        let t = self.tick;
        self.map.get_mut(k).map(|s| {
            s.tick = t;
            &s.value
        })
    }
    pub fn keys(&self) -> impl Iterator<Item = &K> {
        self.map.keys()
    }
    pub fn peek(&self, k: &K) -> Option<&V> {
        self.map.get(k).map(|s| &s.value)
    }
    pub fn contains(&self, k: &K) -> bool {
        self.map.contains_key(k)
    }
    /// Insert, then evict least-recently-used entries not `protected` (visible pages)
    /// until under the limit. If only protected entries remain, the limit is still
    /// enforced by evicting the oldest protected ones except the newly inserted key.
    pub fn insert(&mut self, k: K, v: V, bytes: usize, protected: &dyn Fn(&K) -> bool) {
        self.tick += 1;
        if let Some(old) = self.map.insert(
            k,
            Slot {
                value: v,
                bytes,
                tick: self.tick,
            },
        ) {
            self.bytes -= old.bytes;
        }
        self.bytes += bytes;
        self.evict_except(protected, Some(k));
    }
    pub fn remove(&mut self, k: &K) -> Option<V> {
        self.map.remove(k).map(|s| {
            self.bytes -= s.bytes;
            s.value
        })
    }
    pub fn retain(&mut self, mut f: impl FnMut(&K) -> bool) {
        let mut freed = 0;
        self.map.retain(|k, s| {
            let keep = f(k);
            if !keep {
                freed += s.bytes;
            }
            keep
        });
        self.bytes -= freed;
    }
    pub fn clear(&mut self) {
        self.map.clear();
        self.bytes = 0;
    }
    /// Shrink to a fraction of the limit (memory pressure: 0.25).
    pub fn shrink_to_fraction(&mut self, f: f64, protected: &dyn Fn(&K) -> bool) {
        let keep = self.limit;
        self.limit = (keep as f64 * f) as usize;
        self.evict(protected);
        self.limit = keep;
    }
    fn evict(&mut self, protected: &dyn Fn(&K) -> bool) {
        self.evict_except(protected, None)
    }
    fn evict_except(&mut self, protected: &dyn Fn(&K) -> bool, keep: Option<K>) {
        if self.bytes <= self.limit {
            return;
        }
        let mut order: Vec<(u64, bool, K)> = self
            .map
            .iter()
            .map(|(k, s)| (s.tick, protected(k), *k))
            .collect();
        // Unprotected first, then by age.
        order.sort_by_key(|(t, p, _)| (*p, *t));
        for (_, _, k) in order {
            if self.bytes <= self.limit {
                break;
            }
            if Some(k) == keep {
                continue;
            }
            self.remove(&k);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn buckets() {
        assert_eq!(bucket(1), 64);
        assert_eq!(bucket(64), 64);
        assert_eq!(bucket(65), 128);
    }
    #[test]
    fn lru_and_budget() {
        let mut c: LruCache<u32, ()> = LruCache::new(300);
        let none = |_: &u32| false;
        c.insert(1, (), 100, &none);
        c.insert(2, (), 100, &none);
        c.insert(3, (), 100, &none);
        c.get(&1);
        c.insert(4, (), 100, &none);
        assert!(c.contains(&1) && !c.contains(&2));
        assert_eq!(c.bytes(), 300);
        // protected entries survive while unprotected exist
        let prot = |k: &u32| *k == 3;
        c.insert(5, (), 100, &prot);
        assert!(c.contains(&3) && c.contains(&5));
        assert!(c.bytes() <= 300);
        c.shrink_to_fraction(0.25, &none);
        assert!(c.bytes() <= 75);
    }
}
