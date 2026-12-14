import Foundation

public enum ThemeSetting: String, Codable, CaseIterable, Sendable {
    case system
    case light
    case sepia
    case dark
}

public enum EffectiveTheme: String, Codable, CaseIterable, Sendable {
    case light
    case sepia
    case dark

    /// Section 2.8.3 cycle: light -> sepia -> dark -> light
    public var next: EffectiveTheme {
        switch self {
        case .light: return .sepia
        case .sepia: return .dark
        case .dark:  return .light
        }
    }
}

public enum DarkPageMode: String, Codable, CaseIterable, Sendable {
    case invert
    case dim
    case off
}

public enum UILanguage: String, Codable, CaseIterable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en
}

public struct ImportedFolderBookmark: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var bookmarkDataBase64: String
    public var addedAt: Int64

    public init(path: String, bookmarkData: Data, addedAt: Int64 = FolioTime.nowMillis()) {
        self.path = path
        self.bookmarkDataBase64 = bookmarkData.base64EncodedString()
        self.addedAt = addedAt
    }

    public var bookmarkData: Data? {
        Data(base64Encoded: bookmarkDataBase64)
    }
}

/// All required settings keys from Sections 2.11 and 3.3.
public enum SettingKey: String, CaseIterable, Sendable {
    case deviceId = "device_id"
    case schemaCreatedAt = "schema_created_at"
    case restoreSession = "restore_session"
    case uiLanguage = "ui_language"
    case theme = "theme"
    case darkPageMode = "dark_page_mode"
    case darkPreserveImages = "dark_preserve_images"
    case defaultLayout = "default_layout"
    case defaultZoom = "default_zoom"
    case defaultCoverOffset = "default_cover_offset"
    case autoCropScanned = "auto_crop_scanned"
    case pageGapPt = "page_gap_pt"
    case pageTurnAnimation = "page_turn_animation"
    case defaultHighlightColor = "default_highlight_color"
    case cacheLimitMB = "cache_limit_mb"
    case prefetchPages = "prefetch_pages"
    case lastOpenBookId = "last_open_book_id"
    case importedFolders = "imported_folders"
}

public struct AppSettings: Equatable, Sendable {
    public var deviceId: String
    public var restoreSession: Bool
    public var uiLanguage: UILanguage
    public var theme: ThemeSetting
    public var darkPageMode: DarkPageMode
    public var darkPreserveImages: Bool
    public var defaultLayout: LayoutMode
    public var defaultZoom: ZoomMode
    public var defaultCoverOffset: Bool
    public var autoCropScanned: Bool
    public var pageGapPt: Double
    public var pageTurnAnimation: Bool
    public var defaultHighlightColor: HighlightColor
    public var cacheLimitMB: Int
    public var prefetchPages: Int
    public var lastOpenBookId: String?

    public init(
        deviceId: String = FolioUUID.generate(),
        restoreSession: Bool = true,
        uiLanguage: UILanguage = .system,
        theme: ThemeSetting = .system,
        darkPageMode: DarkPageMode = .invert,
        darkPreserveImages: Bool = true,
        defaultLayout: LayoutMode = .continuous,
        defaultZoom: ZoomMode = .fitWidth,
        defaultCoverOffset: Bool = true,
        autoCropScanned: Bool = true,
        pageGapPt: Double = 8.0,
        pageTurnAnimation: Bool = true,
        defaultHighlightColor: HighlightColor = .yellow,
        cacheLimitMB: Int = 512,
        prefetchPages: Int = 2,
        lastOpenBookId: String? = nil
    ) {
        self.deviceId = deviceId
        self.restoreSession = restoreSession
        self.uiLanguage = uiLanguage
        self.theme = theme
        self.darkPageMode = darkPageMode
        self.darkPreserveImages = darkPreserveImages
        self.defaultLayout = defaultLayout
        self.defaultZoom = defaultZoom
        self.defaultCoverOffset = defaultCoverOffset
        self.autoCropScanned = autoCropScanned
        self.pageGapPt = min(max(pageGapPt, 0), 32)
        self.pageTurnAnimation = pageTurnAnimation
        self.defaultHighlightColor = defaultHighlightColor
        self.cacheLimitMB = min(max(cacheLimitMB, 128), 2048)
        self.prefetchPages = min(max(prefetchPages, 0), 6)
        self.lastOpenBookId = lastOpenBookId
    }

    public func resolvedTheme(systemIsDark: Bool) -> EffectiveTheme {
        switch theme {
        case .system: return systemIsDark ? .dark : .light
        case .light:  return .light
        case .sepia:  return .sepia
        case .dark:   return .dark
        }
    }
}
