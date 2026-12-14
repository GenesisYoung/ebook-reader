import AppKit
import FolioCore
import SwiftUI

/// Section 2.11 Preferences view backed by the SQLite `settings` table (all P0/P1 groups & keys).
struct SettingsView: View {
    @ObservedObject var appState: AppState
    private var lang: UILanguage { appState.settings.uiLanguage }

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label(L10n.t("General", lang: lang), systemImage: "gearshape") }
            appearanceTab
                .tabItem { Label(L10n.t("Appearance", lang: lang), systemImage: "paintbrush") }
            readingTab
                .tabItem { Label(L10n.t("Reading", lang: lang), systemImage: "book") }
            annotationsTab
                .tabItem { Label(L10n.t("Annotations", lang: lang), systemImage: "highlighter") }
            performanceTab
                .tabItem { Label(L10n.t("Performance", lang: lang), systemImage: "speedometer") }
            dataTab
                .tabItem { Label(L10n.t("Data", lang: lang), systemImage: "externaldrive") }
        }
        .padding(20)
        .frame(width: 520, height: 360)
    }

    private var generalTab: some View {
        Form {
            Toggle(L10n.t("Restore last session on launch", lang: lang), isOn: binding(\.restoreSession))
            Picker(L10n.t("UI Language", lang: lang), selection: binding(\.uiLanguage)) {
                Text(L10n.t("Follow System", lang: lang)).tag(UILanguage.system)
                Text("English").tag(UILanguage.en)
                Text("简体中文").tag(UILanguage.zhHans)
            }
        }
    }

    private var appearanceTab: some View {
        Form {
            Picker(L10n.t("Theme", lang: lang), selection: binding(\.theme)) {
                Text(L10n.t("Follow System", lang: lang)).tag(ThemeSetting.system)
                Text(L10n.t("Light", lang: lang)).tag(ThemeSetting.light)
                Text(L10n.t("Sepia", lang: lang)).tag(ThemeSetting.sepia)
                Text(L10n.t("Dark", lang: lang)).tag(ThemeSetting.dark)
            }
            Picker(L10n.t("Dark Page Handling", lang: lang), selection: binding(\.darkPageMode)) {
                Text(L10n.t("Lightness Inversion (Hue-Preserving)", lang: lang)).tag(DarkPageMode.invert)
                Text(L10n.t("Dark Tint (Dim)", lang: lang)).tag(DarkPageMode.dim)
                Text(L10n.t("Unchanged", lang: lang)).tag(DarkPageMode.off)
            }
            Toggle(L10n.t("Keep images in original colors in dark mode (Text PDFs)", lang: lang), isOn: binding(\.darkPreserveImages))
        }
    }

    private var readingTab: some View {
        Form {
            Picker("Default Layout", selection: binding(\.defaultLayout)) {
                Text("Single Page").tag(LayoutMode.single)
                Text("Two-Page Spread").tag(LayoutMode.spread)
                Text("Continuous Scroll").tag(LayoutMode.continuous)
            }
            Picker("Default Zoom", selection: binding(\.defaultZoom)) {
                Text("Fit Width").tag(ZoomMode.fitWidth)
                Text("Fit Page").tag(ZoomMode.fitPage)
            }
            Toggle("Show cover separately in spreads by default", isOn: binding(\.defaultCoverOffset))
            Toggle("Auto crop scanned books by default", isOn: binding(\.autoCropScanned))
            HStack {
                Text("Page Gap: \(Int(appState.settings.pageGapPt)) pt")
                Slider(value: binding(\.pageGapPt), in: 0...32, step: 2)
            }
            Toggle("Page turn animation", isOn: binding(\.pageTurnAnimation))
        }
    }

    private var annotationsTab: some View {
        Form {
            Picker("Default Highlight Color", selection: binding(\.defaultHighlightColor)) {
                ForEach(HighlightColor.allCases, id: \.self) { color in
                    HStack {
                        Circle()
                            .fill(color.swiftUIColor)
                            .frame(width: 10, height: 10)
                        Text(color.rawValue.capitalized)
                    }
                    .tag(color)
                }
            }
        }
    }

    private var performanceTab: some View {
        Form {
            HStack {
                Text("Page Cache Limit: \(appState.settings.cacheLimitMB) MB")
                Slider(
                    value: Binding(
                        get: { Double(appState.settings.cacheLimitMB) },
                        set: { newVal in
                            var s = appState.settings
                            s.cacheLimitMB = Int(newVal.rounded())
                            appState.updateSettings(s)
                        }
                    ),
                    in: 128...2048,
                    step: 64
                )
            }
            Stepper(
                "Pages to Prefetch: \(appState.settings.prefetchPages)",
                value: binding(\.prefetchPages),
                in: 0...6
            )
            let stats = ThumbnailCache.shared.stats()
            Text(String(format: "Current cache: %.1f MB / %.0f MB (%d items)",
                        Double(stats.estimatedBytes) / (1024 * 1024),
                        Double(stats.limitBytes) / (1024 * 1024),
                        stats.entryCount))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var dataTab: some View {
        Form {
            Section("Cross-Platform Exchange (.folio.json)") {
                HStack(spacing: 12) {
                    Button("Export All Annotations (JSON)…") {
                        appState.exportJSON(singleBook: false)
                    }
                    Button("Import Annotations (JSON)…") {
                        appState.importJSON()
                    }
                }
            }
            Section("Storage & Cache") {
                HStack(spacing: 12) {
                    Button("Open Data Folder") {
                        if let url = try? AppDatabase.defaultDatabaseURL().deletingLastPathComponent() {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("Clear Thumbnail Cache") {
                        ThumbnailCache.shared.clearAll()
                        CoverGenerator.clearCoverCache()
                        appState.showToast("Thumbnail cache cleared")
                    }
                }
            }
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { appState.settings[keyPath: keyPath] },
            set: { newValue in
                var copy = appState.settings
                copy[keyPath: keyPath] = newValue
                appState.updateSettings(copy)
            }
        )
    }
}
