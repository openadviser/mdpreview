# Install MD Preview and enable Quick Look

> **Before the first release:** Neither the DMG nor the Homebrew cask is
> available yet. [Build from source](build-from-source.md) and follow
> the [local signing guide](sign-and-install-a-local-build.md) instead.
> After installing the local build, continue with enabling Quick Look below.

This guide installs MD Preview, turns on its Quick Look extension, and confirms
that previews work. For a guided first run with a sample file, follow the
[getting started tutorial](../tutorials/getting-started.md) instead.

You need macOS 13 (Ventura) or later, on Apple Silicon or Intel.

## Install the app

Choose one method.

### With Homebrew

```sh
brew tap openadviser/mdpreview
brew trust --cask openadviser/mdpreview/mdpreview
brew install --cask openadviser/mdpreview/mdpreview
```

The cask installs `MD Preview.app` into `/Applications`. The app is signed with
a Developer ID and notarized, so Gatekeeper opens it without extra steps.

### From the disk image

1. Download `mdpreview-<version>.dmg` from the
   [Releases page](https://github.com/openadviser/mdpreview/releases).
2. Open the disk image.
3. Drag **MD Preview** onto the **Applications** shortcut.
4. Eject the disk image.

## Register the extension

Open **MD Preview** from `/Applications` or Spotlight once.

The first launch registers the embedded Quick Look extension with macOS. Keep
the app in `/Applications`; macOS registers the extension from the installed
app bundle.

On the first launch the app shows the **Enable MD Preview** sheet. It reports
the current state (**Not yet enabled**, **Registered — not yet enabled**, or
**Enabled**) and walks you through the next step.

## Turn on the Quick Look extension

macOS keeps every new Quick Look extension turned off until you turn it on.

1. In the **Enable MD Preview** sheet, click **Open Quick Look Settings**.
   If the button does not open the right pane, open **System Settings** and go
   to the Quick Look extensions list:
   - macOS 15 Sequoia and later: **General › Login Items & Extensions ›
     Quick Look**.
   - macOS 13 Ventura and 14 Sonoma: **Privacy & Security › Extensions ›
     Quick Look**.
2. Turn on **MD Preview**.
3. Return to MD Preview and click **Check Again**. The state changes to
   **Enabled**.
4. Click **Run Self-Test** to check the installation, or **Done** to close the
   sheet.

To open the sheet again later, go to the **General** tab and click
**Show Enable / Onboarding Guide…**, or go to the **Status** tab and click
**Enable Guide**.

## Confirm that previews work

1. In Finder, select a file with one of these extensions: `.md`, `.markdown`,
   `.mdown`, `.mkd`, `.mdwn`, `.mkdn`, `.markdn`, `.mdtxt`, `.mdtext`.
2. Press Space.

The preview shows the rendered document with **Rendered**, **Source**, and
**Open in MD Preview** buttons at the top.

If the preview shows plain text, or MD Preview is not listed in System
Settings, see [Troubleshoot Quick Look](troubleshoot-quick-look.md).

## Check the installation with the Self-Test

1. Open MD Preview and select the **Status** tab.
2. Click **Run Self-Test**.

The Self-Test checks that the extension is registered and enabled, lists other
Quick Look extensions that compete for Markdown files, confirms that settings
reach the extension, checks the bundled renderer, renders a sample document
offline, and confirms that the preview cannot reach the network. Click
**Copy Diagnostics** to copy the report.

## Open Markdown files in the app

MD Preview registers as an alternate editor for Markdown. It never replaces
your default Markdown app, so double-clicking a `.md` file still opens the app
that opened it before.

To open a file in MD Preview, do one of the following:

- In Finder, Control-click the file and choose **Open With › MD Preview**.
- In MD Preview, choose **File › Open…** (⌘O).
- In a Quick Look preview, click **Open in MD Preview**.

MD Preview appears in the **Open With** menu after you have launched it once.

### Make MD Preview the default app for Markdown (optional)

1. In Finder, select a Markdown file and choose **File › Get Info** (⌘I).
2. Under **Open with**, choose **MD Preview**.
3. Click **Change All…** to use MD Preview for every file with that extension.

Repeat for each extension you use, for example `.md` and `.markdown`.

## Update MD Preview

- **Homebrew:** run `brew upgrade --cask mdpreview`.
- **Disk image:** download the new disk image and replace the app in
  `/Applications`.

The app has no built-in updater. After you update, open MD Preview once so
macOS registers the new extension and editor role. You do not need to turn the
extension on again.

## Related

- [Troubleshoot Quick Look](troubleshoot-quick-look.md)
- [Uninstall MD Preview](uninstall.md)
- [Supported file types](../reference/supported-file-types.md)
- [Settings reference](../reference/settings.md)
