//
//  mdpreviewApp.swift
//  mdpreview — Companion app (NOT sandboxed; entitlements carry app-groups only)
//
//  @main SwiftUI entry. A single Settings-style window with tabbed sections:
//    • General — Frontmatter mode + default source/preview mode (FR-7/10)
//    • Status & Self-Test (FR-17)
//    • Themes + custom CSS editor + live in-app preview (FR-9)
//    • Markdown Features — flavor toggles + strict presets + math delimiters (FR-3/5)
//
//  Onboarding (FR-16) is presented as a sheet on first launch and is re-openable from
//  the General tab. The app reuses the SAME shared web bundle (located via
//  `BundleLocator.resolved()` inside the embedded appex) for the live preview + self-test.
//
//  This target may freely use AppKit (NSWorkspace, etc.) — only the appex is forbidden
//  from touching NSApp / NSWorkspace.
//

import SwiftUI
import AppKit

// MARK: - App delegate (NSDocumentController bridging + mdpreview:// handoff)

/// Bridges the SwiftUI lifecycle to AppKit's document machinery: file URLs (File >
/// Open, Finder "Open With", drag-to-Dock, reopen) route through the shared
/// `NSDocumentController`, and `mdpreview://` activations consume the App Group
/// pending-open handoff written by the appex (M2a writes it; the app-side handler +
/// Quick-Look-temp guard land now).
final class AppDelegate: NSObject, NSApplicationDelegate {

    /// The settings Window stays the launch surface — never an untitled document.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// An open block can be the only unsaved change. AppKit otherwise sees
    /// a clean document and can quit without calling its close check.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let controller = NSDocumentController.shared
        guard !controller.documents.isEmpty else { return .terminateNow }
        DispatchQueue.main.async {
            controller.closeAllDocuments(
                withDelegate: self, didCloseAllSelector: #selector(self.didCloseDocuments), contextInfo: nil)
        }
        return .terminateLater
    }

    @objc private func didCloseDocuments(
        _ controller: NSDocumentController, didCloseAll: Bool, contextInfo: UnsafeMutableRawPointer?
    ) {
        NSApp.reply(toApplicationShouldTerminate: didCloseAll)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme?.lowercased() == "mdpreview" {
                handleHandoffURL()
            } else if url.isFileURL {
                openDocument(at: url)
            } else {
                NSLog("[mdpreview] ignoring unsupported URL: %@", url.absoluteString)
            }
        }
    }

    /// `mdpreview://` carries NO file identity (plan-locked); the pending path lives
    /// in the App Group and is consumed exactly once. A Quick Look temp copy is never
    /// opened — the file QL previews from a transient container would be edited in
    /// place and then deleted by the system (full instruction UX is M2a).
    private func handleHandoffURL() {
        switch PendingOpenHandoff.consume(defaults: AppGroup.defaults) {
        case .open(let fileURL):
            openDocument(at: fileURL)
        case .rejectedQuickLookCopy(let path):
            NSLog("[mdpreview] handoff refused: %@ is a Quick Look temp copy — use Finder's Open With instead", path)
        case .none:
            NSLog("[mdpreview] mdpreview:// received with no pending file; showing the app")
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func openDocument(at url: URL) {
        NSDocumentController.shared.openDocument(
            withContentsOf: url, display: true
        ) { _, _, error in
            if let error {
                NSLog("[mdpreview] open failed for %@: %@", url.path, error.localizedDescription)
            }
        }
    }
}

// MARK: - Persisted flags

enum AppStorageKey {
    static let onboardingComplete = "com.openadviser.mdpreview.onboardingComplete"
}

// MARK: - Navigation

/// Tabs of the single companion window.
enum MainTab: Hashable {
    case general
    case status
    case themes
    case markdown
}

/// Lightweight app-wide navigation state shared across the window + onboarding sheet.
@MainActor
final class AppNavigation: ObservableObject {
    @Published var selectedTab: MainTab = .general
    @Published var showOnboarding: Bool = false
}

// MARK: - App

@main
struct MdPreviewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @StateObject private var settings = SettingsModel()
    @StateObject private var selfTest = SelfTestRunner()
    @StateObject private var navigation = AppNavigation()

    @AppStorage(AppStorageKey.onboardingComplete) private var onboardingComplete = false

    var body: some Scene {
        Window("MD Preview", id: "main") {
            MainView()
                .environmentObject(settings)
                .environmentObject(selfTest)
                .environmentObject(navigation)
                .frame(minWidth: 820, minHeight: 600)
                .onAppear {
                    if !onboardingComplete {
                        navigation.showOnboarding = true
                    }
                }
                .sheet(isPresented: $navigation.showOnboarding) {
                    OnboardingView()
                        .environmentObject(selfTest)
                        .environmentObject(navigation)
                }
        }
        .defaultSize(width: 980, height: 680)
        .windowResizability(.contentMinSize)
        .commands {
            // File > Open routes through NSDocumentController (the SwiftUI Window
            // scene alone provides no document commands).
            CommandGroup(after: .newItem) {
                Button("Open…") {
                    NSDocumentController.shared.openDocument(nil)
                }
                .keyboardShortcut("o", modifiers: .command)

                Divider()

                // Export (M2b): routed through the responder chain so the action
                // lands on the FOCUSED document window's controller. SwiftUI menu
                // buttons don't auto-validate, so `sendDocumentWindowAction`
                // consults the controller's `validateMenuItem` (N1) before sending;
                // no responder or a disabled action beeps (the standard cue).
                Menu("Export") {
                    Button("HTML…") {
                        sendDocumentWindowAction(#selector(DocumentWindowController.exportDocumentAsHTML(_:)))
                    }
                    Button("PDF…") {
                        sendDocumentWindowAction(#selector(DocumentWindowController.exportDocumentAsPDF(_:)))
                    }
                    Button("Word (.docx)…") {
                        sendDocumentWindowAction(#selector(DocumentWindowController.exportDocumentAsDocx(_:)))
                    }
                    Button("OpenDocument (.odt)…") {
                        sendDocumentWindowAction(#selector(DocumentWindowController.exportDocumentAsOdt(_:)))
                    }
                }
            }

            // File > Save / Duplicate / Revert To Saved, after Close / Close All (the
            // `.saveItem` group SwiftUI keeps for Close). A non-document Window scene
            // provides none of these, so ⌘S would otherwise do nothing. They route to
            // the FOCUSED document's NSDocument actions; `saveDocument:` lands in
            // MarkdownDocument's settle-before-save path. MarkdownDocument autosaves
            // in place, so ⇧⌘S is Duplicate rather than Save As (macOS convention).
            // `duplicateDocument:` writes through `duplicateAndReturnError`, not
            // `save(to:ofType:for:)`, so MarkdownDocument overrides `duplicate(_:)`
            // to settle an open block edit first, the same way explicit saves do.
            // Validated on invocation (see `DocumentMenuCommand`): no document window,
            // or an action the document disables (e.g. Revert with nothing to
            // revert) → beep.
            CommandGroup(after: .saveItem) {
                Button("Save…") {
                    sendDocumentWindowAction(DocumentMenuCommand.save)
                }
                .keyboardShortcut("s", modifiers: .command)

                Button("Duplicate") {
                    sendDocumentWindowAction(DocumentMenuCommand.duplicate)
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("Revert To Saved") {
                    sendDocumentWindowAction(DocumentMenuCommand.revertToSaved)
                }
            }

            // View (N1): editing/surface shortcuts, same responder-chain pattern as
            // Export above — the @objc targets live on DocumentWindowController and
            // mutate its ViewState (applyViewState(pushModeToWeb: true)); the
            // controller's `validateMenuItem` carries the state (checkmark/enabled)
            // for AppKit menu consumers. `.toolbar` placement = the View menu.
            CommandGroup(before: .toolbar) {
                Button("Toggle Editing") {
                    sendDocumentWindowAction(#selector(DocumentWindowController.toggleEditingMode(_:)))
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])

                Button("Rendered") {
                    sendDocumentWindowAction(#selector(DocumentWindowController.showRenderedSurface(_:)))
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("Source") {
                    sendDocumentWindowAction(#selector(DocumentWindowController.showSourceSurface(_:)))
                }
                .keyboardShortcut("2", modifiers: .command)

                Divider()
            }
        }
    }
}

/// Sends a document-window action down the responder chain (key window → its window
/// controller → its NSDocument). SwiftUI menu buttons are never auto-validated, so
/// the target's own menu validation is consulted first; no handler (no focused
/// document window) or a disabled action → nothing is sent → beep.
@MainActor
private func sendDocumentWindowAction(_ selector: Selector) {
    if !DocumentMenuCommand.send(selector) {
        NSSound.beep()
    }
}

// MARK: - Window shell

struct MainView: View {
    @EnvironmentObject private var navigation: AppNavigation

    var body: some View {
        TabView(selection: $navigation.selectedTab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(MainTab.general)

            MarkdownFeaturesView()
                .tabItem { Label("Markdown", systemImage: "text.alignleft") }
                .tag(MainTab.markdown)

            ThemesSettingsView()
                .tabItem { Label("Theme", systemImage: "paintbrush") }
                .tag(MainTab.themes)

            SelfTestView()
                .tabItem { Label("Status", systemImage: "checkmark.seal") }
                .tag(MainTab.status)
        }
        .padding(.top, 4)
    }
}
