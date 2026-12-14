import Foundation
import GRDB

public enum DatabaseMigrationError: Error, LocalizedError, Sendable {
    case missingSchemaResource
    case unsupportedNewerSchemaVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .missingSchemaResource:
            return "Bundled schema_v1.sql resource could not be loaded"
        case .unsupportedNewerSchemaVersion(let v):
            return "Database schema version \(v) is newer than supported version \(DatabaseMigrations.currentSchemaVersion)"
        }
    }
}

/// Manages schema migrations via `PRAGMA user_version` using the verbatim DDL from Section 3.3 (see DEC-001).
public enum DatabaseMigrations {
    public static let currentSchemaVersion = 1

    public static func loadSchemaV1SQL() throws -> String {
        guard let url = Bundle.module.url(forResource: "schema_v1", withExtension: "sql") else {
            throw DatabaseMigrationError.missingSchemaResource
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    public static func migrate(_ dbWriter: any DatabaseWriter) throws {
        try dbWriter.write { db in
            let currentVersion = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
            if currentVersion > currentSchemaVersion {
                throw DatabaseMigrationError.unsupportedNewerSchemaVersion(currentVersion)
            }
            if currentVersion < 1 {
                let sql = try loadSchemaV1SQL()
                try db.execute(sql: sql)
                // Ensure user_version is set to 1
                try db.execute(sql: "PRAGMA user_version = 1")
            }
            try seedRequiredSettings(in: db)
        }
    }

    /// Seeds `device_id`, `schema_created_at`, and every key from Section 2.11 if not yet present.
    public static func seedRequiredSettings(in db: Database) throws {
        let now = FolioTime.nowMillis()
        let defaults: [(SettingKey, String)] = [
            (.deviceId, encodeJSONString(FolioUUID.generate())),
            (.schemaCreatedAt, "\(now)"),
            (.restoreSession, "true"),
            (.uiLanguage, encodeJSONString(UILanguage.system.rawValue)),
            (.theme, encodeJSONString(ThemeSetting.system.rawValue)),
            (.darkPageMode, encodeJSONString(DarkPageMode.invert.rawValue)),
            (.darkPreserveImages, "true"),
            (.defaultLayout, encodeJSONString(LayoutMode.continuous.rawValue)),
            (.defaultZoom, encodeJSONString(ZoomMode.fitWidth.rawValue)),
            (.defaultCoverOffset, "true"),
            (.autoCropScanned, "true"),
            (.pageGapPt, "8"),
            (.pageTurnAnimation, "true"),
            (.defaultHighlightColor, encodeJSONString(HighlightColor.yellow.rawValue)),
            (.cacheLimitMB, "512"),
            (.prefetchPages, "2"),
        ]
        for (key, value) in defaults {
            try db.execute(
                sql: "INSERT OR IGNORE INTO settings (key, value) VALUES (?, ?)",
                arguments: [key.rawValue, value]
            )
        }
    }

    private static func encodeJSONString(_ string: String) -> String {
        if let data = try? JSONEncoder().encode(string), let s = String(data: data, encoding: .utf8) {
            return s
        }
        return "\"\(string)\""
    }
}
