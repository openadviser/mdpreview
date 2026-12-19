# Uninstall MD Preview

This guide removes MD Preview, its Quick Look extension, and, if you want, its
settings and caches.

The Quick Look extension is inside `MD Preview.app`. Removing the app removes
the extension.

## Uninstall with Homebrew

If you installed with Homebrew, run one of these commands.

To remove the app and keep your settings:

```sh
brew uninstall --cask mdpreview
```

To remove the app and its settings, caches, and saved state:

```sh
brew uninstall --zap --cask mdpreview
```

Homebrew quits MD Preview before it removes the app.

## Uninstall a disk image or local build

1. Quit MD Preview.
2. In Finder, drag `MD Preview.app` from `/Applications` to the Trash.
3. Empty the Trash.

## Remove settings and caches by hand

`brew uninstall --zap` removes these locations. If you removed the app another
way, you can delete them yourself:

```text
~/Library/Caches/com.openadviser.mdpreview
~/Library/Caches/com.openadviser.mdpreview.PreviewExtension
~/Library/Containers/com.openadviser.mdpreview.PreviewExtension
~/Library/Group Containers/group.com.openadviser.mdpreview
~/Library/Preferences/com.openadviser.mdpreview.plist
~/Library/Preferences/com.openadviser.mdpreview.PreviewExtension.plist
~/Library/Saved Application State/com.openadviser.mdpreview.savedState
```

What they hold:

- The **Group Containers** folder holds `settings.json` (your theme, custom
  CSS, and Markdown settings, which the app shares with the Quick Look
  extension) and the file path that **Open in MD Preview** passes from Quick
  Look to the app.
- The **Containers** folder is the Quick Look extension's sandbox. It holds the
  extension's preferences, including the last surface you chose with
  **Rendered** or **Source**.
- The **Preferences** files hold the app's own preferences, such as whether the
  setup sheet has been completed.

Some locations may not exist on your Mac. That is expected.

Removing these locations does not delete or change your Markdown files.

## Clear Quick Look

If Finder still shows an old MD Preview preview after you remove the app,
reset Quick Look:

```sh
qlmanage -r && qlmanage -r cache
```

## Related

- [Install MD Preview and enable Quick Look](install-and-enable-quick-look.md)
- [PRIVACY.md](../../PRIVACY.md)
