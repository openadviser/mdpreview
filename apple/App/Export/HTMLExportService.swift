//
//  HTMLExportService.swift
//  mdpreview — App/Export
//
//  High-fidelity self-contained HTML export (v1.1 plan, "Export"). The pipeline:
//
//   1. IN THE WEBVIEW (one `callAsyncJavaScript`): `prepareExportHTML` captures the
//      live post-Mermaid/post-KaTeX DOM (it awaits render-complete, fonts.ready and
//      the Mermaid settle), then the renderer bundle's PURE `assembleExportHTML`
//      strips chrome, sanitizes Mermaid SVGs/styles, placeholders remote images,
//      inlines base+KaTeX+theme+custom CSS (KaTeX fonts → data: via the Swift-built
//      fontMap) and emits the doctype + locked CSP document. The TS helpers are the
//      single implementation — Swift never re-implements the inlining logic.
//
//   2. IN SWIFT (background queue): `AssetDataURIBuilder` re-inlines every
//      `mdpreview-asset://`/local image as a capped `data:` URI (SVG never inlined,
//      remote leftovers → placeholder), then the zero-script / CSP / zero-asset-ref
//      invariants are ASSERTED before the file is written atomically.
//
//  Warnings from both stages are merged for the post-export sheet.
//

import WebKit

@MainActor
final class HTMLExportService {

    enum Failure: LocalizedError {
        case bundleMissing
        case captureFailed(String)
        case invariantViolated(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .bundleMissing:
                return "The bundled themes are missing — reinstall MD Preview."
            case .captureFailed(let message):
                return "Could not capture the rendered document: \(message)"
            case .invariantViolated(let message):
                return "Export blocked by a safety check: \(message)"
            case .writeFailed(let message):
                return "Could not write the export file: \(message)"
            }
        }
    }

    /// Everything the capture needs besides the webview itself.
    struct Request {
        let webDirectoryURL: URL
        /// The previewed file (asset scope anchor); nil for never-saved documents.
        let documentURL: URL?
        /// The window session's render token (asset URL authority).
        let renderToken: String
        let title: String
        let themeId: String
        let customCss: String
        let destination: URL
        /// The live preview resolver's FROZEN scope (root + document directory). When set,
        /// export inlines images under exactly this scope — never re-discovering a vault root
        /// from `documentURL` — so it cannot embed an image the open preview refuses. Nil
        /// (no live resolver) falls back to discovering the scope from `documentURL`.
        var assetScope: AssetResolver.Scope? = nil
    }

    /// Runs the full pipeline; `completion` is called on the MAIN queue with the
    /// merged warnings (TS assembly + Swift image inlining) or the first error.
    func export(
        webView: WKWebView,
        request: Request,
        completion: @escaping (Result<[String], Error>) -> Void
    ) {
        let styles: Styles
        do {
            styles = try Self.loadStyles(
                webDirectoryURL: request.webDirectoryURL,
                themeId: request.themeId,
                customCss: request.customCss)
        } catch {
            completion(.failure(error))
            return
        }

        // One structured-arguments call: capture + assemble inside the page, so the
        // captured DOM string never round-trips through Swift before sanitizing.
        let js = """
        const captured = await window.mdpreview.prepareExportHTML({});
        const renderer = globalThis.mdpreviewRenderer;
        if (!renderer || typeof renderer.assembleExportHTML !== 'function') {
          throw new Error('renderer export surface unavailable');
        }
        return renderer.assembleExportHTML({
          bodyHtml: captured,
          title: title,
          styles: { baseCss: baseCss, katexCss: katexCss, themeCss: themeCss, customCss: customCss },
          fontMap: fontMap,
        });
        """
        webView.callAsyncJavaScript(
            js,
            arguments: [
                "title": request.title,
                "baseCss": styles.baseCss,
                "katexCss": styles.katexCss,
                "themeCss": styles.themeCss,
                "customCss": request.customCss,
                "fontMap": styles.fontMap,
            ],
            in: nil,
            in: .page
        ) { result in
            switch result {
            case .failure(let error):
                completion(.failure(Failure.captureFailed(error.localizedDescription)))
            case .success(let value):
                guard let dict = value as? [String: Any],
                      let html = dict["html"] as? String,
                      let assemblyWarnings = (dict["warnings"] as? [Any])?
                        .compactMap({ $0 as? String }) else {
                    completion(.failure(Failure.captureFailed("assembler returned an unexpected shape")))
                    return
                }
                Self.finishOffMain(
                    assembledHTML: html,
                    assemblyWarnings: assemblyWarnings,
                    request: request,
                    completion: completion)
            }
        }
    }

    /// Stage 2 (background): image inlining, invariants, atomic write. Internal so tests can
    /// drive it with an assembled document (no webview); `completion` runs on the main queue.
    nonisolated static func finishOffMain(
        assembledHTML: String,
        assemblyWarnings: [String],
        request: Request,
        completion: @escaping (Result<[String], Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<[String], Error>
            defer { DispatchQueue.main.async { completion(result) } }

            let builder: AssetDataURIBuilder
            if let frozen = request.assetScope {
                // The live preview's frozen scope, verbatim: same boundary, same base.
                builder = AssetDataURIBuilder(scope: frozen, renderToken: request.renderToken)
            } else {
                // No live resolver: discover the scope now. Untitled documents have no
                // directory: the builder gets a never-created temp scope, so every local ref
                // degrades to a placeholder + warning (mirrors the live preview's untitled
                // behavior).
                let scopeAnchor = request.documentURL ?? FileManager.default.temporaryDirectory
                    .appendingPathComponent("mdpreview-export-\(UUID().uuidString)", isDirectory: true)
                    .appendingPathComponent("Untitled.md", isDirectory: false)
                builder = AssetDataURIBuilder(
                    documentURL: scopeAnchor, renderToken: request.renderToken)
            }
            let inlined = builder.inlineImages(in: assembledHTML)

            if let violation = Self.invariantViolation(in: inlined.html) {
                result = .failure(Failure.invariantViolated(violation))
                return
            }
            do {
                try inlined.html.write(to: request.destination, atomically: true, encoding: .utf8)
                result = .success(assemblyWarnings + inlined.warnings)
            } catch {
                result = .failure(Failure.writeFailed(error.localizedDescription))
            }
        }
    }

    /// Final belt-and-suspenders over the finished document: the locked CSP meta is
    /// present, zero `<script`, zero `mdpreview-asset:` refs, zero `srcset`
    /// attributes, and every `<img>` carries a raster `data:` src within the
    /// per-image cap (pre-existing data: images go through the
    /// same gate as inlined ones, and none may slip past it). Nil ⇒ safe to write.
    nonisolated static func invariantViolation(in html: String) -> String? {
        let lower = html.lowercased()
        if !lower.contains("content-security-policy") {
            return "missing Content-Security-Policy meta"
        }
        if lower.contains("<script") {
            return "a <script> element survived assembly"
        }
        if lower.contains("mdpreview-asset:") {
            return "an mdpreview-asset: reference survived image inlining"
        }
        if html.range(
            of: "\\s(?:srcset|imagesrcset)\\s*=",
            options: [.regularExpression, .caseInsensitive]) != nil {
            return "a srcset attribute survived image inlining"
        }
        var imageViolation: String?
        _ = AssetDataURIBuilder.replaceImgTags(in: html) { tag in
            if imageViolation == nil {
                imageViolation = AssetDataURIBuilder.imageInvariantViolation(in: tag)
            }
            return tag
        }
        return imageViolation
    }

    // MARK: - Bundled styles + font map

    struct Styles {
        let baseCss: String
        let katexCss: String
        let themeCss: String
        /// `fonts/<name>.woff2` → `data:font/woff2;base64,…` for every bundled font.
        let fontMap: [String: String]
    }

    /// Reads the ordered stylesheet parts from the bundle `web/themes/` directory
    /// and builds the woff2 fontMap. The TS assembler drops the KaTeX part (and
    /// with it the fonts) for math-free captures, so building the map eagerly here
    /// costs only the local reads.
    static func loadStyles(
        webDirectoryURL: URL,
        themeId: String,
        customCss: String
    ) throws -> Styles {
        let themesDir = webDirectoryURL.appendingPathComponent("themes", isDirectory: true)

        func read(_ name: String) throws -> String {
            let url = themesDir.appendingPathComponent(name, isDirectory: false)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                throw Failure.bundleMissing
            }
            return text
        }

        let baseCss = try read("base.css")
        let katexCss = try read("katex.min.css")
        // Theme id is validated upstream (settings + viewer THEME_ID_RE); a missing
        // curated file still fails loudly here rather than exporting unstyled.
        let themeCss = try read("\(themeId).css")

        var fontMap: [String: String] = [:]
        let fontsDir = themesDir.appendingPathComponent("fonts", isDirectory: true)
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: fontsDir, includingPropertiesForKeys: nil) {
            for url in entries where url.pathExtension.lowercased() == "woff2" {
                if let data = try? Data(contentsOf: url) {
                    fontMap["fonts/\(url.lastPathComponent)"] =
                        "data:font/woff2;base64,\(data.base64EncodedString())"
                }
            }
        }
        return Styles(baseCss: baseCss, katexCss: katexCss, themeCss: themeCss, fontMap: fontMap)
    }
}
