//
//  SettingsView.swift
//  mdpreview — Companion app
//
//  The settings surface (FR-15), split into four tabbed sections, plus the
//  reusable in-app live preview that reuses the SAME shared web bundle in an
//  embedded WKWebView. Every control writes straight through `SettingsModel`,
//  which persists to the App Group via `SettingsStore` so the appex reads the
//  change on the next preview (no app restart — the App Group round-trip).
//

import SwiftUI
import WebKit
import AppKit

// MARK: - Observable settings wrapper

/// App-side `ObservableObject` around the Shared `SettingsStore`. Holds the current
/// `Settings` value and persists on every mutation (auto-save). SwiftUI binds directly
/// to `model.settings.<field>`.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var settings: Settings {
        // Property observers don't fire during init → no save on load. We record
        // whether the write actually reached the App Group so the UI can warn when a
        // change only *looks* saved.
        didSet { saveFailed = !store.save(settings) }
    }

    /// True when the most recent save could not be persisted (write error). Distinct
    /// from `containerAvailable == false` (no container at all).
    @Published private(set) var saveFailed = false

    private let store: SettingsStore

    /// Whether settings can be shared with the Quick Look extension at all.
    var containerAvailable: Bool { store.isAvailable }

    /// True when changes here may not reach the extension — either no App Group
    /// container, or the last write failed. Drives the in-app warning banner.
    var hasSyncWarning: Bool { !containerAvailable || saveFailed }

    init(store: SettingsStore = .shared) {
        self.store = store
        self.settings = store.load()
    }

    /// Reload from the persisted container (e.g. if another process changed it).
    func reload() {
        settings = store.load()
    }

    /// Reset every setting to the v1 defaults.
    func resetAll() {
        settings = .defaults
    }

    /// Reset only the theme id + custom CSS to defaults.
    func resetTheme() {
        var s = settings
        s.themeId = Settings.defaults.themeId
        s.customCss = Settings.defaults.customCss
        settings = s
    }
}

// MARK: - Curated catalog

/// Curated theme ids shipped in `web/themes/<id>.css` (FR-9). At least GitHub + Typeset.
enum CuratedTheme: String, CaseIterable, Identifiable {
    case github
    case typeset

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .github: return "GitHub"
        case .typeset: return "Classic Typeset"
        }
    }
}

/// A configurable KaTeX delimiter pair (FR-5). The `$ … $` and `$$ … $$` pairs are the
/// locked core of the default set; the others are user-toggleable.
struct MathDelimiterOption: Identifiable {
    let token: String      // the canonical token stored in `Settings.mathDelimiters`
    let label: String
    let locked: Bool
    var id: String { token }

    static let all: [MathDelimiterOption] = [
        .init(token: "$",       label: "Inline  $ … $",        locked: true),
        .init(token: "$$",      label: "Display  $$ … $$",     locked: true),
        .init(token: "\\(",     label: "Inline  \\( … \\)",    locked: false),
        .init(token: "\\[",     label: "Display  \\[ … \\]",   locked: false),
        .init(token: "```math", label: "Fenced  ```math",      locked: false),
    ]
}

// MARK: - Display-name helpers for the bridge enums

// The bridge enums are intentionally not `CaseIterable` (generated). The App declares
// the picker order + labels explicitly.

extension FlavorPreset {
    static let pickerCases: [FlavorPreset] = [.smartSuperset, .githubLike, .commonmarkStrict]
    var displayName: String {
        switch self {
        case .smartSuperset:    return "Smart Superset (CommonMark + GFM + Obsidian)"
        case .githubLike:       return "GitHub-like (strict — Obsidian off)"
        case .commonmarkStrict: return "CommonMark Strict"
        }
    }
}

extension FrontmatterMode {
    static let pickerCases: [FrontmatterMode] = [.table, .raw, .hidden]
    var displayName: String {
        switch self {
        case .table:  return "Properties table"
        case .raw:    return "Show raw"
        case .hidden: return "Hidden"
        }
    }
}

extension Surface {
    static let pickerCases: [Surface] = [.rendered, .source]
    var displayName: String {
        switch self {
        case .rendered: return "Rendered"
        case .source:   return "Source"
        }
    }
}

extension Appearance {
    init(_ scheme: ColorScheme) {
        self = (scheme == .dark) ? .dark : .light
    }
}

// MARK: - Render request dispatch
//
// Request assembly lives in Shared/RenderRequestFactory.swift so the app and the
// appex construct requests one way (and the render token is lowercased once, there).

/// Sends a render request into a loaded webview via `callAsyncJavaScript` — the request
/// is passed as a JSON *argument* (never string-concatenated into the script body).
enum WebRender {
    static func send(_ request: RenderRequest, to webView: WKWebView) {
        guard
            let data = try? JSONEncoder().encode(request),
            let json = String(data: data, encoding: .utf8)
        else { return }

        webView.callAsyncJavaScript(
            "window.mdpreview.renderDocument(JSON.parse(req));",
            arguments: ["req": json],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }
}

// MARK: - Sample content

enum SampleMarkdown {
    /// Representative doc for the live theme/feature preview (no Mermaid → fast).
    static let preview = """
    ---
    title: MD Preview
    tags: [preview, sample]
    ---

    # Live preview

    A **smart superset** of Markdown — _italics_, `inline code`, and
    [links](https://example.com).

    > [!NOTE]
    > Obsidian callouts render when the Obsidian group is enabled.

    - [x] task lists
    - [ ] ==highlights== and ~~strikethrough~~

    | Feature | State |
    | ------- | ----- |
    | GFM     | on    |
    | Math    | on    |

    Inline math $E = mc^2$ and a block:

    $$\\int_0^1 x^2\\,dx = \\tfrac{1}{3}$$

    ```swift
    func greet(_ name: String) { print("Hello, \\(name)") }
    ```
    """
}

// MARK: - Live preview (NSViewRepresentable)

/// Embeds the shared `preview.html` bundle and renders the supplied request. Re-sends on
/// every `request` change (i.e. whenever settings or appearance change).
///
/// Backed by the SHARED hardened `WebPreviewHost` (v1.1, "Shared infrastructure" —
/// blocking gate: full hardening in ALL app webviews): no-network rule list + denied
/// navigation + `mdpreview-asset:` handler. Constraint: the sample markdown has no
/// local assets and each settings change mints a request with a FRESH render token,
/// while the AssetResolver stays bound to the panel's session token — local-asset
/// URLs from later requests would be token-rejected. That is by design here (the
/// panel previews themes/features, never sibling files).
struct LivePreviewWebView: NSViewRepresentable {
    let request: RenderRequest

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let locator = BundleLocator.resolved()
        guard let dir = locator.webDirectoryURL, locator.hasWebBundle else {
            return NSView()  // no bundle → empty pane (self-test surfaces the problem)
        }
        // Inert asset scope: a never-created temp directory, so every sibling-file
        // read is rejected — the settings preview must never touch user files.
        let scopeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-settings-preview-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("sample.md", isDirectory: false)
        let resolver = AssetResolver(
            documentURL: scopeURL, renderToken: RenderRequestFactory.makeRenderToken())
        let host = WebPreviewHost(webDirectoryURL: dir, assetResolver: resolver)
        host.delegate = context.coordinator
        context.coordinator.host = host
        context.coordinator.pending = request
        host.load()
        return host.webView
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.pending = request
        context.coordinator.flush()
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency WebPreviewHostDelegate {
        var host: WebPreviewHost?  // retains the host for the webview's lifetime
        var pending: RenderRequest?
        private var ready = false

        func flush() {
            guard ready, let host, let request = pending else { return }
            host.render(request)
        }

        func webPreviewHostDidBecomeReady(_ host: WebPreviewHost, schemaVersion: Int) {
            ready = true
            flush()
        }

        // The settings preview ignores everything else — including openURL (links in
        // the sample are inert here) and mode changes (the panel has no chrome).
        func webPreviewHost(_ host: WebPreviewHost, didRenderHeight height: Double) {}
        func webPreviewHost(_ host: WebPreviewHost, didFailStage stage: String, message: String) {
            NSLog("[mdpreview] settings preview render error (%@): %@", stage, message)
        }
        func webPreviewHost(_ host: WebPreviewHost, didRequestOpen url: URL) {}
        func webPreviewHost(_ host: WebPreviewHost, didChangeMode view: ViewState) {}
        func webPreviewHostDidRequestOpenInApp(_ host: WebPreviewHost) {}
        func webPreviewHost(_ host: WebPreviewHost, didApplyEdit edit: WebPreviewHost.AppliedEdit) {}
        func webPreviewHost(_ host: WebPreviewHost, didLog level: String, message: String) {}
        func webPreviewHost(_ host: WebPreviewHost, didDegradeNetworkPolicy reason: String) {
            NSLog("[mdpreview] settings preview DEGRADED: %@ (CSP remains)", reason)
        }
    }
}

// MARK: - App Group sync warning

/// Surfaces, at the top of every settings tab, the case where edits won't reach the
/// Quick Look extension — a missing App Group container or a failed write.
/// Without it the UI looks saved while the appex silently uses built-in defaults.
struct AppGroupWarningBanner: View {
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(10)
        .background(Color.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.orange.opacity(0.4))
        )
    }

    private var title: String {
        model.containerAvailable
            ? "Last change couldn’t be saved"
            : "Settings aren’t shared with Quick Look"
    }

    private var detail: String {
        model.containerAvailable
            ? "Your most recent change wasn’t written to the shared container, so the Quick Look preview may still use the previous settings."
            : "The App Group container is unavailable, so changes here won’t reach the Quick Look extension — it will use built-in defaults. Reinstalling MD Preview usually fixes this."
    }
}

/// Bordered live-preview pane bound to the current model + system appearance.
struct LivePreviewPane: View {
    var markdown: String = SampleMarkdown.preview

    @EnvironmentObject private var model: SettingsModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Live preview")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            LivePreviewWebView(
                request: RenderRequestFactory.request(
                    markdown: markdown,
                    settings: model.settings,
                    appearance: Appearance(colorScheme)
                )
            )
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color(nsColor: .separatorColor))
            )
        }
    }
}

// MARK: - Themes tab

struct ThemesSettingsView: View {
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            if model.hasSyncWarning {
                AppGroupWarningBanner().padding([.horizontal, .top], 16)
            }
            HStack(alignment: .top, spacing: 16) {
            Form {
                Section("Theme") {
                    Picker("Curated theme", selection: $model.settings.themeId) {
                        ForEach(CuratedTheme.allCases) { theme in
                            Text(theme.displayName).tag(theme.id)
                        }
                    }
                }

                Section("Custom CSS") {
                    Text("Injected last, so it always overrides the curated base. Invalid CSS never breaks the preview; remote url()/@import are blocked by CSP.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $model.settings.customCss)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 200)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color(nsColor: .separatorColor))
                        )
                }

                Section {
                    Button("Reset Theme & Custom CSS", role: .destructive) {
                        model.resetTheme()
                    }
                }
            }
            .formStyle(.grouped)
            .frame(width: 360)

            LivePreviewPane()
                .frame(minWidth: 360)
            }
            .padding(16)
        }
    }
}

// MARK: - Markdown features tab

struct MarkdownFeaturesView: View {
    @EnvironmentObject private var model: SettingsModel

    /// Picking a preset applies its feature-group template in a single mutation.
    private var presetBinding: Binding<FlavorPreset> {
        Binding(
            get: { model.settings.flavorPreset },
            set: { newPreset in
                var s = model.settings
                s.flavorPreset = newPreset
                switch newPreset {
                case .smartSuperset:    s.gfm = true;  s.obsidian = true
                case .githubLike:       s.gfm = true;  s.obsidian = false
                case .commonmarkStrict: s.gfm = false; s.obsidian = false
                }
                model.settings = s
            }
        )
    }

    private func delimiterBinding(_ token: String) -> Binding<Bool> {
        Binding(
            get: { model.settings.mathDelimiters.contains(token) },
            set: { isOn in
                var s = model.settings
                if isOn {
                    if !s.mathDelimiters.contains(token) { s.mathDelimiters.append(token) }
                } else {
                    s.mathDelimiters.removeAll { $0 == token }
                }
                model.settings = s
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.hasSyncWarning {
                AppGroupWarningBanner().padding([.horizontal, .top], 16)
            }
            HStack(alignment: .top, spacing: 16) {
            Form {
                Section("Preset") {
                    Picker("Flavor preset", selection: presetBinding) {
                        ForEach(FlavorPreset.pickerCases, id: \.self) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .pickerStyle(.radioGroup)
                }

                Section("Feature groups") {
                    Toggle("GitHub Flavored Markdown (tables, task lists, strikethrough)", isOn: $model.settings.gfm)
                    Toggle("Obsidian basics (callouts, ==highlight==, wikilinks, embeds)", isOn: $model.settings.obsidian)
                    Toggle("Math (KaTeX)", isOn: $model.settings.math)
                    Toggle("Diagrams (Mermaid)", isOn: $model.settings.mermaid)
                }

                Section("Math delimiters") {
                    ForEach(MathDelimiterOption.all) { option in
                        if option.locked {
                            Toggle(option.label, isOn: .constant(true))
                                .disabled(true)
                        } else {
                            Toggle(option.label, isOn: delimiterBinding(option.token))
                        }
                    }
                }
                .disabled(!model.settings.math)
            }
            .formStyle(.grouped)
            .frame(width: 360)

            LivePreviewPane()
                .frame(minWidth: 360)
            }
            .padding(16)
        }
    }
}

// MARK: - General tab

struct GeneralSettingsView: View {
    @EnvironmentObject private var model: SettingsModel
    @EnvironmentObject private var navigation: AppNavigation

    var body: some View {
        VStack(spacing: 0) {
            if model.hasSyncWarning {
                AppGroupWarningBanner().padding([.horizontal, .top], 16)
            }
            HStack(alignment: .top, spacing: 16) {
                Form {
                    Section("Frontmatter") {
                        Picker("YAML frontmatter", selection: $model.settings.frontmatter) {
                            ForEach(FrontmatterMode.pickerCases, id: \.self) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                    }

                    Section("Default reading surface") {
                        Picker("Open new previews in", selection: $model.settings.defaultReadingSurface) {
                            ForEach(Surface.pickerCases, id: \.self) { surface in
                                Text(surface.displayName).tag(surface)
                            }
                        }
                        .pickerStyle(.segmented)
                        Text("A preview also remembers the last surface you toggled to.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section("Setup") {
                        Button("Show Enable / Onboarding Guide…") {
                            navigation.showOnboarding = true
                        }
                    }

                    Section {
                        Button("Reset All Settings to Defaults", role: .destructive) {
                            model.resetAll()
                        }
                    } footer: {
                        Text(AppInfo.versionLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
                .frame(width: 360)

                LivePreviewPane()
                    .frame(minWidth: 360)
            }
            .padding(16)
        }
    }
}

// MARK: - App metadata

enum AppInfo {
    static var shortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }
    static var versionLine: String {
        "MD Preview \(shortVersion) (\(build))"
    }
}
