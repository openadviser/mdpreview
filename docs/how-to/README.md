# How-to guides

These guides help you complete a specific task with MD Preview. Each one
assumes you know the basics. If you are new to MD Preview, start with the
[tutorials](../tutorials/README.md). For exact values and lists, see the
[reference](../reference/README.md). For background and design reasons, see
the [explanation](../explanation/README.md) pages.

## Install and set up

- [Install MD Preview and enable Quick Look](install-and-enable-quick-look.md):
  install with Homebrew or the disk image, turn on the extension, open files in
  the app, and update.
- [Troubleshoot Quick Look](troubleshoot-quick-look.md): fix missing, stale, or
  plain-text previews, settings that do not reach Quick Look, and other
  preview messages.
- [Uninstall MD Preview](uninstall.md): remove the app, the extension, and
  optionally its settings and caches.

## Write and view documents

- [Edit a document](edit-a-document.md): switch to editing, edit a block or the
  whole source, undo, and save files in their original encoding.
- [Customize the appearance of previews](customize-appearance.md): choose a
  theme, add custom CSS for light and dark mode, choose how YAML frontmatter
  appears, and choose whether files open rendered or as source.
- [Write math and diagrams](write-math-and-diagrams.md): use KaTeX math
  delimiters and Mermaid diagrams, and fix math that does not render.
- [Use Obsidian syntax](use-obsidian-syntax.md): write callouts, highlights,
  comments, wikilinks, embeds, and tags, and know what needs a full vault.
- [Include images and local files](include-images-and-local-files.md):
  reference images so they load in previews and exports.
- [Export a document](export-a-document.md): export to HTML, PDF, Word, or
  OpenDocument, and fix common export problems.

## Develop and release

- [Build MD Preview from source](build-from-source.md): build the renderer and
  the unsigned app, and try the renderer in a browser.
- [Run the tests](run-the-tests.md): run the renderer, Swift, drift, and Quick
  Look checks that CI and release QA use.
- [Sign and install a local build](sign-and-install-a-local-build.md): ad-hoc
  sign and install your build to test it in Finder without a paid Apple
  account.
- [Release a new version](release-a-new-version.md): bump versions, date the
  changelog, tag, and publish a signed, notarized release (maintainers).
