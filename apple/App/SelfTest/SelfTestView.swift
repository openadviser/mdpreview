//
//  SelfTestView.swift
//  mdpreview — Companion app
//
//  Surfaces `SelfTestRunner` (FR-17): an overall verdict, the ordered checks with
//  plain-language remediation, a one-click run, and a copy-pasteable diagnostic block
//  for bug reports. Auto-runs once when first shown.
//

import SwiftUI
import AppKit

struct SelfTestView: View {
    @EnvironmentObject private var runner: SelfTestRunner
    @EnvironmentObject private var navigation: AppNavigation

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if let report = runner.report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(report.checks) { check in
                            SelfTestCheckRow(check: check)
                        }
                    }
                    .padding(.vertical, 4)
                }
                footer(report)
            } else {
                Spacer()
                HStack {
                    Spacer()
                    if runner.isRunning {
                        ProgressView("Running self-test…")
                    } else {
                        Text("Run the self-test to check that Quick Look previews work.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                Spacer()
            }
        }
        .padding(16)
        .task {
            if runner.report == nil && !runner.isRunning {
                await runner.run()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let report = runner.report {
                StatusBadge(status: report.overall)
                Text(overallTitle(report.overall))
                    .font(.title3.weight(.semibold))
            } else {
                Text("Self-Test")
                    .font(.title3.weight(.semibold))
            }
            Spacer()
            Button {
                Task { await runner.run() }
            } label: {
                Label("Run Self-Test", systemImage: "play.circle")
            }
            .disabled(runner.isRunning)
        }
    }

    private func footer(_ report: SelfTestReport) -> some View {
        HStack {
            Text("\(report.appVersion) (\(report.appBuild)) · \(report.osVersion)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                navigation.showOnboarding = true
            } label: {
                Label("Enable Guide", systemImage: "questionmark.circle")
            }
            Button {
                copyDiagnostics(report.diagnosticBlock)
            } label: {
                Label("Copy Diagnostics", systemImage: "doc.on.clipboard")
            }
        }
    }

    private func overallTitle(_ status: SelfTestStatus) -> String {
        switch status {
        case .pass: return "Everything looks good"
        case .warn: return "Working, with warnings"
        case .fail: return "Action needed"
        case .info: return "Self-Test"
        }
    }

    private func copyDiagnostics(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

// MARK: - Rows

struct SelfTestCheckRow: View {
    let check: SelfTestCheck

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            StatusBadge(status: check.status)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.title)
                    .font(.body.weight(.semibold))
                Text(check.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let remediation = check.remediation {
                    Text(remediation)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct StatusBadge: View {
    let status: SelfTestStatus

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .imageScale(.large)
            .accessibilityLabel(status.token)
    }

    private var symbol: String {
        switch status {
        case .pass: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var color: Color {
        switch status {
        case .pass: return .green
        case .warn: return .orange
        case .fail: return .red
        case .info: return .secondary
        }
    }
}
