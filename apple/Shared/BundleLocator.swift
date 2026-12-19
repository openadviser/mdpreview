//
//  BundleLocator.swift
//  mdpreview — Shared
//
//  Locates the embedded shared web bundle (`Contents/Resources/web`), reads
//  `manifest.json`, and verifies asset integrity (sha256) for the self-test —
//  catching a stale or partial bundle copy ("enabled but renders old"), §4b.
//
//  No AppKit here — compiled into the app-extension target.
//

import Foundation
import CryptoKit

/// The parsed `manifest.json` shipped inside `web/`.
struct BundleManifest: Codable, Equatable {
    let name: String
    let version: String
    /// Null in the committed manifest until the build pipeline stamps it.
    let buildDate: String?
    let gitSha: String?
    /// Relative asset path -> expected sha256 hex digest.
    let assets: [String: String]

    init(
        name: String,
        version: String,
        buildDate: String?,
        gitSha: String?,
        assets: [String: String]
    ) {
        self.name = name
        self.version = version
        self.buildDate = buildDate
        self.gitSha = gitSha
        self.assets = assets
    }
}

/// Resolves the `web/` resource directory within a bundle and exposes manifest +
/// integrity helpers.
struct BundleLocator {
    let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    /// The `web/` directory (folder reference) inside the bundle's resources.
    var webDirectoryURL: URL? {
        if let url = bundle.url(forResource: "web", withExtension: nil) {
            return url
        }
        return bundle.resourceURL?.appendingPathComponent("web", isDirectory: true)
    }

    var previewHTMLURL: URL? {
        webDirectoryURL?.appendingPathComponent("preview.html", isDirectory: false)
    }

    var manifestURL: URL? {
        webDirectoryURL?.appendingPathComponent("manifest.json", isDirectory: false)
    }

    /// True if `web/manifest.json` exists in this bundle.
    var hasWebBundle: Bool {
        guard let url = manifestURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Reads + decodes the manifest, or nil if absent/unreadable/invalid.
    func loadManifest() -> BundleManifest? {
        guard let url = manifestURL, let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(BundleManifest.self, from: data)
    }

    /// Returns the relative paths of assets that are missing or whose sha256 does not
    /// match the manifest. An empty array means the bundle is intact. A nil manifest
    /// yields `["manifest.json"]`.
    func integrityProblems() -> [String] {
        guard let manifest = loadManifest(), let web = webDirectoryURL else {
            return ["manifest.json"]
        }
        var problems: [String] = []
        for (relativePath, expected) in manifest.assets {
            let assetURL = web.appendingPathComponent(relativePath, isDirectory: false)
            guard let data = try? Data(contentsOf: assetURL) else {
                problems.append(relativePath)
                continue
            }
            if Self.sha256Hex(data) != expected.lowercased() {
                problems.append(relativePath)
            }
        }
        return problems.sorted()
    }

    /// Lowercase hex sha256 of `data`.
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Resolution across app + embedded appex

    /// Best-effort locator for the web bundle: prefers `Bundle.main` (the appex), then
    /// scans embedded `.appex` plug-ins (the companion app's case, for the in-app
    /// live preview + self-test).
    static func resolved() -> BundleLocator {
        let main = BundleLocator(bundle: .main)
        if main.hasWebBundle { return main }

        if let pluginsURL = Bundle.main.builtInPlugInsURL,
           let entries = try? FileManager.default.contentsOfDirectory(
                at: pluginsURL,
                includingPropertiesForKeys: nil)
        {
            for entry in entries where entry.pathExtension == "appex" {
                if let appexBundle = Bundle(url: entry) {
                    let locator = BundleLocator(bundle: appexBundle)
                    if locator.hasWebBundle { return locator }
                }
            }
        }
        return main
    }
}
