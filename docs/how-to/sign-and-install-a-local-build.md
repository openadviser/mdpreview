# Sign and install a local build

macOS does not load an unsigned Quick Look extension. This guide uses
`scripts/dev-sign-install.sh` to build, ad-hoc sign, and install MD Preview
from your checkout so that you can test previews in Finder. It needs no Apple
Developer account.

An ad-hoc signed build is for testing on your own Mac only. It is not
notarized and cannot be distributed. To produce a signed release, see
[Release a new version](release-a-new-version.md).

## Before you start

- Complete the setup in [Build MD Preview from source](build-from-source.md):
  Node.js, Xcode, XcodeGen, and `npm ci` in `shared/`.
- The script replaces `/Applications/MD Preview.app`. If you installed MD
  Preview with Homebrew or from the disk image, that copy is overwritten.
  Reinstall it later if you want the released version back.

## Build, sign, and install

From the repository root:

```sh
scripts/dev-sign-install.sh Debug
```

The script:

1. Unregisters and deletes stale copies of the extension so they cannot take
   over Quick Look. It deletes MD Preview build products under `apple/build`
   and `~/Library/Developer/Xcode/DerivedData/mdpreview-*` folders.
2. Builds the renderer with `npm run build`.
3. Generates the Xcode project and builds the app in a temporary folder.
4. Ad-hoc signs the extension and then the app, without the hardened runtime.
5. Verifies the signature and checks that the extension kept its sandbox
   entitlement.
6. Replaces `/Applications/MD Preview.app`, and removes an older
   `/Applications/mdpreview.app` if present.
7. Registers the app with Launch Services and the extension with `pluginkit`.
8. Resets Quick Look with `scripts/dev-reset-quicklook.sh`.
9. Opens the app.

## Turn on the extension

If this is the first install on this Mac, turn on the extension in
**System Settings › General › Login Items & Extensions › Quick Look** on
macOS 15 and later, or **System Settings › Privacy & Security › Extensions ›
Quick Look** on macOS 13 and 14. Then confirm it is registered:

```sh
pluginkit -m | grep -i mdpreview
```

Select a Markdown file in Finder and press Space.

## Know what the local build cannot do

By default the Debug build signs the extension with
`apple/PreviewExtension/PreviewExtension-local.entitlements`. That file has no
App Group and no read access outside the extension's sandbox, because those
capabilities need a paid Apple Developer team. As a result, in Quick Look:

- Images and embeds next to the document do not load. `data:` images still
  work.
- The extension does not read the settings you change in the app. It uses the
  built-in defaults.

Rendering, math, diagrams, and the **Rendered** and **Source** toggle work. In
the app's document windows, local images work.

Because of this, a local build cannot sign off a release. The
[Quick Look QA checklist](../reference/quick-look-qa-checklist.md#build-under-test)
lists the checks it can run.

## Use other entitlement sets

| Command | Extension entitlements |
|---|---|
| `scripts/dev-sign-install.sh Debug` | Local set: sandbox, network client, no App Group, no broad file read |
| `MDPREVIEW_FULL_APPEX_ENTITLEMENTS=1 scripts/dev-sign-install.sh Debug` | Full debug set, with App Group and read-only access to files |
| `scripts/dev-sign-install.sh Release` | Release set, with App Group and read-only access to files |

Ad-hoc signatures carry these entitlements. On macOS 15 and later, App Group
access from an ad-hoc signed build may show a permission prompt.

## Pick up changes after a rebuild

Run `scripts/dev-sign-install.sh Debug` again after each change. If Quick Look
still shows the previous rendering, reset it:

```sh
scripts/dev-reset-quicklook.sh
```

This runs `qlmanage -r`, `qlmanage -r cache`, and stops `quicklookd`, which
macOS restarts on the next preview. You do not need to turn the extension on
again. If the preview is still stale, log out and back in.

Then check the installation:

```sh
scripts/selftest.sh
```

If the self-test reports **Duplicate MD Preview bundles**, other copies of the
app with the same bundle IDs exist, for example in Xcode's DerivedData. Remove
them and run `scripts/dev-sign-install.sh Debug` again.

## Register a build without installing it

To register an extension from a build folder instead of `/Applications`:

```sh
pluginkit -a "/path/to/MD Preview.app/Contents/PlugIns/PreviewExtension.appex"
```

To unregister it:

```sh
pluginkit -r "/path/to/MD Preview.app/Contents/PlugIns/PreviewExtension.appex"
```

## Related

- [Troubleshoot Quick Look](troubleshoot-quick-look.md)
- [Run the tests](run-the-tests.md)
- [Scripts reference](../reference/scripts.md)
- [Limits and security controls](../reference/limits-and-security-controls.md)
