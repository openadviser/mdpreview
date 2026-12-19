# Troubleshoot Quick Look

Use this guide when pressing Space on a Markdown file does not show an MD
Preview rendering, or shows something unexpected. Start with the Self-Test,
then go to the section that matches what you see.

## Run the Self-Test first

1. Open MD Preview and select the **Status** tab.
2. Click **Run Self-Test**.
3. Read each check marked as a warning or failure. Each one includes the fix.

The summary at the top reads **Everything looks good**, **Working, with
warnings**, or **Action needed**. The checks are:

| Check | What it tells you |
|---|---|
| **Extension registered** | macOS knows about the MD Preview extension. |
| **Extension enabled** | The extension is turned on in System Settings. |
| **Markdown UTI conflicts** | Other Quick Look extensions that can claim `.md` files. |
| **Settings sync (App Group)** | Your settings reach the Quick Look extension. |
| **Bundle integrity** | The bundled renderer is complete and matches the app. |
| **Live render (offline)** | A sample document with math, a diagram, and an image renders. |
| **No-network defense** | The preview blocks remote requests. |
| **macOS version** | Information only. |

Click **Copy Diagnostics** to copy the full report, for example to attach to a
support request.

## MD Preview is not listed in System Settings

The extension is not registered yet.

1. Make sure `MD Preview.app` is in `/Applications`.
2. Open MD Preview once.
3. Reopen the Quick Look extensions list in System Settings:
   **General › Login Items & Extensions › Quick Look** on macOS 15 and later,
   or **Privacy & Security › Extensions › Quick Look** on macOS 13 and 14.

To check registration from Terminal:

```sh
pluginkit -mAvvv | grep -i mdpreview
```

Look for `com.openadviser.mdpreview.PreviewExtension`. If the line is listed,
the extension is registered. A leading `+` means it is enabled. Any other
character, or none, means it is not enabled.

## The preview shows plain text or another app's preview

Another Quick Look extension that handles Markdown, or broad text types, can
win the file. macOS does not choose between competing extensions in a
predictable way.

1. Run the Self-Test and read **Markdown UTI conflicts**. It names the bundle
   IDs of the competing extensions. The **Enable MD Preview** sheet lists them
   under **Other preview extensions detected**.
2. In System Settings, turn off the competing extensions. They are under
   **General › Login Items & Extensions › Quick Look** on macOS 15 and later,
   or **Privacy & Security › Extensions › Quick Look** on macOS 13 and 14.
3. Reset Quick Look:

   ```sh
   qlmanage -r && qlmanage -r cache
   ```

4. Select the file in Finder and press Space again.

## The preview is out of date after an update or rebuild

macOS caches Quick Look previews and keeps the Quick Look agent running.

1. Open MD Preview once so macOS registers the new extension.
2. Reset Quick Look:

   ```sh
   qlmanage -r && qlmanage -r cache
   ```

3. If the old preview still appears, log out and log back in.

If you work from a source checkout, `scripts/dev-reset-quicklook.sh` runs both
reset commands and also restarts `quicklookd`. See
[Sign and install a local build](sign-and-install-a-local-build.md).

## Settings changes do not reach Quick Look

Quick Look reads your settings each time it renders a preview. If your changes
do not appear:

- Look for a banner at the top of the settings window:
  - **Settings aren’t shared with Quick Look** means the shared App Group
    container is unavailable. Quick Look uses the built-in defaults.
    Reinstalling MD Preview usually fixes this.
  - **Last change couldn’t be saved** means the last write failed. Change the
    setting again.
- Run the Self-Test and read **Settings sync (App Group)**.

Quick Look also remembers the last surface you chose with **Rendered** or
**Source**, so that choice can override the **Open new previews in** setting.

In local builds signed with `scripts/dev-sign-install.sh Debug`, the Quick Look
extension has no App Group entitlement, so it always uses the built-in
defaults.

## Clicking Open in MD Preview shows a banner

When Quick Look cannot hand the file to the app, it shows the banner **To edit,
open the file with MD Preview (right-click → Open With)**. Control-click the file
in Finder and choose **Open With › MD Preview**.

## The preview shows a message instead of the document

| Message or symptom | Cause | What to do |
|---|---|---|
| **This file is stored in iCloud and is still downloading. Try again in a moment.** | The file is an iCloud placeholder. MD Preview has started the download. | Wait, then press Space again. |
| **Note:** this document is large and was truncated for preview. | The file is larger than 8 MiB. Quick Look reads only the first 8 MiB. | Open the file in the app to see all of it. |
| The document appears as unformatted plain text after a few seconds | The renderer did not finish within 6 seconds, or failed, so Quick Look showed the raw text. | Open the file in the app. If every file does this, run the Self-Test and check **Bundle integrity** and **Live render (offline)**. |

## Images do not appear

Remote images never load, and local images must be inside the document's folder
or Obsidian vault. See
[Include images and local files](include-images-and-local-files.md).

## Run the command-line self-test

From a source checkout, `scripts/selftest.sh` runs the same registration,
enablement, and conflict checks from Terminal, and renders a sample file with
`qlmanage -p`:

```sh
scripts/selftest.sh
```

To render your own file instead of the generated sample, pass its path:

```sh
scripts/selftest.sh path/to/file.md
```

The local render needs a logged-in desktop session. `qlmanage -p` opens a
preview window; the script closes it after `QLMANAGE_TIMEOUT` seconds (15 by
default). The script exits with `0` when every hard check passes, `1` when a
check fails, and `2` on a usage error. For every option, see the
[scripts reference](../reference/scripts.md).

To render a file through Quick Look by hand:

```sh
qlmanage -p path/to/file.md
```

## Get help

If the problem remains, open an issue as described in
[SUPPORT.md](../../SUPPORT.md) and include the Self-Test diagnostics. Remove
personal paths and document content first.

## Related

- [Install MD Preview and enable Quick Look](install-and-enable-quick-look.md)
- [Scripts reference](../reference/scripts.md)
- [Limits and security controls](../reference/limits-and-security-controls.md)
