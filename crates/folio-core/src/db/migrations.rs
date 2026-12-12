//! Schema migrations, managed with `PRAGMA user_version` (spec 3.3).

use rusqlite::Connection;

/// Schema v1 DDL, verbatim from the spec (shared/schema_v1.sql).
pub const SCHEMA_V1: &str = include_str!("../../../../shared/schema_v1.sql");
pub const LATEST: i64 = 1;

pub fn user_version(conn: &Connection) -> rusqlite::Result<i64> {
    conn.query_row("PRAGMA user_version", [], |r| r.get(0))
}

/// Run all pending migrations, each in its own transaction.
pub fn migrate(conn: &mut Connection) -> anyhow::Result<()> {
    let v = user_version(conn)?;
    if v > LATEST {
        anyhow::bail!("database schema version {v} is newer than this app supports ({LATEST})");
    }
    if v < 1 {
        let tx = conn.transaction()?;
        tx.execute_batch(SCHEMA_V1)?;
        tx.commit()?;
    }
    // Future: if v < 2 { … }
    Ok(())
}
