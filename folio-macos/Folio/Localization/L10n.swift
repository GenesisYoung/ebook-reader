import FolioCore
import Foundation

/// Section 2.1 & 2.11: Runtime Simplified Chinese / English localization respecting `settings.ui_language`
/// (`system` / `zh-Hans` / `en`) immediately without requiring app restart.
public enum L10n {
    public static func isChinese(_ language: UILanguage) -> Bool {
        switch language {
        case .zhHans:
            return true
        case .en:
            return false
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            return preferred.lowercased().hasPrefix("zh")
        }
    }

    public static func t(_ key: String, lang: UILanguage) -> String {
        guard isChinese(lang) else { return key }
        return zhHansTable[key] ?? key
    }

    private static let zhHansTable: [String: String] = [
        // Library
        "Continue Reading": "继续阅读",
        "All Books": "全部书籍",
        "Search title, author, or file name": "搜索书名、作者或文件名",
        "Recently Read": "最近阅读",
        "Title": "书名",
        "Author": "作者",
        "Date Added": "添加时间",
        "Progress": "阅读进度",
        "Open PDF…": "打开 PDF…",
        "Import Folder…": "导入文件夹…",
        "Your Folio Library is Empty": "书库为空",
        "Drop PDF files or folders here, or click Open PDF… to start reading.": "拖放 PDF 文件或文件夹到此处，或点击「打开 PDF…」开始阅读。",
        "Unread": "未读",
        "Finished": "已读完",
        "File missing": "文件缺失",
        "Already in library": "已在书库中",
        "Open": "打开",
        "Locate…": "定位文件…",
        "Edit Metadata…": "编辑元数据…",
        "Remove from Library": "从书库移除",
        "Edit Book Metadata": "编辑书籍元数据",
        "Cancel": "取消",
        "Save": "保存",

        // Reader & Toolbar
        "Library": "书库",
        "Back to Library": "返回书库",
        "Single Page": "单页",
        "Two-Page Spread": "双页对开",
        "Continuous Scroll": "连续滚动",
        "Show Cover Separately": "首页单独显示",
        "Fit Width": "适应宽度",
        "Fit Page": "适应页面",
        "Actual Size (100%)": "实际大小 (100%)",
        "Zoom In": "放大",
        "Zoom Out": "缩小",
        "Auto Crop Margins (⌥⌘C)": "自动裁边 (⌥⌘C)",
        "Disable Auto Crop (⌥⌘C)": "关闭自动裁边 (⌥⌘C)",
        "Manual Crop…": "手动裁边…",
        "Clear Crop": "清除裁边",
        "Cycle Theme": "切换主题",
        "Toggle Focus Mode": "专注模式",
        "Toggle Full Screen": "全屏模式",
        "Opening PDF…": "正在打开 PDF…",
        "Copied": "已复制",

        // Sidebars & Navigation
        "Table of Contents": "目录",
        "Thumbnails": "缩略图",
        "Bookmarks & Annotations": "书签与标注",
        "This book has no table of contents": "本书无目录",
        "No bookmarks yet": "暂无书签",
        "No highlights yet": "暂无高亮",
        "No highlights matching filter": "无匹配颜色的高亮",
        "Go to Page": "跳转到页",
        "Go": "跳转",
        "Back": "后退",
        "Forward": "前进",

        // Search
        "Search": "搜索",
        "Find in book…": "在书中搜索…",
        "Match Case": "区分大小写",
        "Whole Words": "全词匹配",
        "This is a scanned book with no searchable text": "此书为扫描版，无文本层可搜索",
        "No matches": "无匹配结果",

        // Highlights & Notes
        "Copy": "复制",
        "Add Note": "添加笔记",
        "Edit Note": "编辑笔记",
        "Delete Note": "删除笔记",
        "Delete Highlight": "删除高亮",
        "Note": "笔记",

        // Password & Errors
        "Password Required": "需要密码",
        "Unlock": "解锁",
        "This is not the same book": "这不是同一本书",
        "This page failed to render": "此页渲染失败",

        // Preferences
        "General": "通用",
        "Appearance": "外观",
        "Reading": "阅读",
        "Annotations": "标注",
        "Performance": "性能",
        "Data": "数据",
        "Restore last session on launch": "启动时恢复上次会话",
        "UI Language": "界面语言",
        "Theme": "主题",
        "Follow System": "跟随系统",
        "Light": "浅色",
        "Sepia": "护眼纸张",
        "Dark": "深色",
        "Dark Page Handling": "深色页面处理",
        "Lightness Inversion (Hue-Preserving)": "亮度反转（保色相）",
        "Dark Tint (Dim)": "暗色滤镜",
        "Unchanged": "不处理",
        "Keep images in original colors in dark mode (Text PDFs)": "深色模式下保留图片原色（仅文字版 PDF）",
        "Default Layout": "默认布局",
        "Default Zoom": "默认缩放",
        "Show cover separately in spreads by default": "双页模式默认首页单独显示",
        "Auto crop scanned books by default": "扫描书默认开启自动裁边",
        "Page turn animation": "翻页动画",
        "Default Highlight Color": "默认高亮颜色",
        "Export All Annotations (JSON)…": "导出全部标注 (JSON)…",
        "Import Annotations (JSON)…": "导入标注 (JSON)…",
        "Open Data Folder": "打开数据文件夹",
        "Clear Thumbnail Cache": "清理缩略图缓存",
        "Keyboard Shortcuts": "快捷键一览",
    ]
}
