# Third-party notices

MD Preview bundles open-source libraries for Markdown parsing, syntax highlighting,
math rendering, diagrams, sanitization, and supporting utilities.

The complete generated inventory and license texts are in
[`shared/THIRD_PARTY_LICENSES.txt`](shared/THIRD_PARTY_LICENSES.txt). The same file
is embedded in release builds under the Quick Look extension's `Resources/web`
directory, alongside the project's `LICENSE.txt` and `NOTICE.txt`.

The inventory is generated from the lockfile's complete shipped dependency closure:

```sh
cd shared
npm ci
npm run licenses
```

CI runs `npm run check:licenses` so dependency changes cannot leave the committed
inventory stale. The most visible bundled projects include markdown-it, KaTeX,
highlight.js, js-yaml, Mermaid, and DOMPurify. The inventory includes Mermaid's own
third-party notices for code embedded in its browser script.
