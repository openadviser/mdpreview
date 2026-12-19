# Explanation

These pages explain how MD Preview works and why it is built the way it is.
They are for reading away from the keyboard, not for following step by step.
For instructions, see the [how-to guides](../how-to/README.md). For exact
values, labels and limits, see the [reference](../reference/README.md).

| Page | What it explains |
|---|---|
| [Architecture](architecture.md) | How the portable renderer, the Quick Look extension and the companion app fit together, and how they communicate. |
| [Rendering pipeline](rendering-pipeline.md) | Each step from Markdown text to the page you see: markdown-it and plugins, KaTeX, highlighting, the source map, the viewer and lazy Mermaid. |
| [Editing model](editing-model.md) | How block editing and raw source editing share one file, and how undo, saving, line endings, text encodings and external changes work. |
| [Security and privacy model](security-and-privacy-model.md) | Why documents are treated as hostile, and the layers that keep previews offline, inert and confined to the document's folder. |
| [Design decisions](design-decisions.md) | The main choices (Quick Look plus an app, offline first, Developer ID distribution, a portable renderer, markdown-it, a superset of flavors), their trade-offs, and known limitations. |

New to MD Preview? Start with the [tutorials](../tutorials/README.md).
