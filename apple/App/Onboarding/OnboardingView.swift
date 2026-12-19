//
//  OnboardingView.swift
//  mdpreview — Companion app
//
//  First-launch enablement flow (FR-16 / IMPL §12). "Enabled but not working" is the
//  field's top support burden, so this is first-class: it explains the one-time
//  host-launch requirement, gives the exact System Settings path, deep-links to the
//  Quick Look extensions pane where the OS allows, reflects the live enabled state, warns
//  about competing Markdown extensions, and ends by running the self-test.
//
//  This target is NOT the appex, so NSWorkspace is allowed here for the deep link.
//

import SwiftUI
import AppKit

struct OnboardingView: View {
    @EnvironmentObject private var runner: SelfTestRunner
    @EnvironmentObject private var navigation: AppNavigation

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppStorageKey.onboardingComplete) private var onboardingComplete = false

    @State private var state: ExtensionState?
    @State private var checking = false

    /// Exact, OS-accurate path (macOS 13+). Verified per supported OS in QA.
    private let settingsPath = QuickLookSettingsLocation.fullPath

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            title

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    enableState

                    OnboardingStep(number: 1, title: "MD Preview is installed") {
                        Text("Keep the app in your Applications folder. Launching it once (you just did) registers the Quick Look extension with macOS.")
                    }

                    OnboardingStep(number: 2, title: "Turn on the Quick Look extension") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Open:")
                            Text(settingsPath)
                                .font(.callout.monospaced())
                                .padding(8)
                                .background(Color(nsColor: .controlBackgroundColor))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            Text("Find “MD Preview” and switch it on.")
                            Button {
                                openExtensionSettings()
                            } label: {
                                Label("Open Quick Look Settings", systemImage: "arrow.up.forward.app")
                            }
                            Text("If the button doesn't open the right pane, the exact location varies by macOS version — use the path above.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    OnboardingStep(number: 3, title: "Preview a Markdown file") {
                        Text("Select any .md file in Finder and press the space bar. MD Preview renders it. If it still shows plain text, another extension may be claiming Markdown — see below.")
                    }

                    competingExtensions
                }
                .padding(20)
            }

            footer
        }
        .frame(width: 560, height: 620)
        .task { await refreshState() }
    }

    // MARK: Sections

    private var title: some View {
        HStack {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.largeTitle)
                .foregroundStyle(.tint)
            VStack(alignment: .leading) {
                Text("Enable MD Preview")
                    .font(.title.weight(.bold))
                Text("A quick one-time setup for Quick Look previews.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(20)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var enableState: some View {
        HStack(spacing: 10) {
            if checking {
                ProgressView().controlSize(.small)
                Text("Checking status…").foregroundStyle(.secondary)
            } else if let state, state.registered, state.enabled {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Enabled").font(.headline)
            } else if let state, state.registered {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Registered — not yet enabled").font(.headline)
            } else {
                Image(systemName: "circle.dashed").foregroundStyle(.secondary)
                Text("Not yet enabled").font(.headline)
            }
            Spacer()
            Button("Check Again") { Task { await refreshState() } }
                .disabled(checking)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var competingExtensions: some View {
        if let state, !state.competitors.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label("Other preview extensions detected", systemImage: "exclamationmark.bubble")
                    .font(.headline)
                Text("These Quick Look preview extensions are also installed. macOS picks a winner nondeterministically, so if Markdown shows as plain text, try disabling the others:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                ForEach(state.competitors, id: \.self) { id in
                    Text("• \(id)").font(.callout.monospaced())
                }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private var footer: some View {
        HStack {
            Button("Run Self-Test") {
                finish(runSelfTest: true)
            }
            Spacer()
            Button("Done") {
                finish(runSelfTest: false)
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(20)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: Actions

    private func refreshState() async {
        checking = true
        state = await runner.enablementState()
        checking = false
    }

    private func finish(runSelfTest: Bool) {
        onboardingComplete = true
        navigation.showOnboarding = false
        dismiss()
        if runSelfTest {
            navigation.selectedTab = .status
            Task { await runner.run() }
        }
    }

    /// Best-effort deep link to the Quick Look extensions pane (location varies by OS).
    private func openExtensionSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.ExtensionsPreferences",
            "x-apple.systempreferences:com.apple.preferences.extensions?Quick Look",
        ]
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) {
                return
            }
        }
    }
}

// MARK: - Step container

private struct OnboardingStep<Content: View>: View {
    let number: Int
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.headline)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.accentColor.opacity(0.15)))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                content
                    .font(.callout)
                    .foregroundStyle(.primary)
            }
        }
    }
}

/// Where System Settings lists Quick Look extensions. macOS 15 moved the list
/// from Privacy & Security › Extensions to General › Login Items & Extensions.
enum QuickLookSettingsLocation {
    static var isLoginItemsAndExtensions: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0))
    }

    /// The pane that holds the Quick Look list, without the leading app name.
    static var pane: String {
        isLoginItemsAndExtensions
            ? "General › Login Items & Extensions"
            : "Privacy & Security › Extensions"
    }

    static var fullPath: String { "System Settings › \(pane) › Quick Look" }
}
