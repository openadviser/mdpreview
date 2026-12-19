# Installing MD Preview

> **Before the first release:** Neither the DMG nor the Homebrew cask is
> available yet. [Build from source](docs/how-to/build-from-source.md) and follow
> the [local signing guide](docs/how-to/sign-and-install-a-local-build.md) instead.
> After installing the local build, continue with enabling Quick Look below.

MD Preview is a macOS **Quick Look** preview extension for Markdown. Because of how
macOS handles Quick Look extensions, installation is two steps: install the app,
then **enable the extension once** in System Settings. This page covers both, plus
a quick self-test to confirm everything works.

Requirements: **macOS 13 (Ventura) or later**, Apple Silicon or Intel.

For a guided first run, see the
[Getting started tutorial](docs/tutorials/getting-started.md). Task guides for
the same steps are in the documentation:
[Install and enable Quick Look](docs/how-to/install-and-enable-quick-look.md),
[Troubleshoot Quick Look](docs/how-to/troubleshoot-quick-look.md), and
[Uninstall MD Preview](docs/how-to/uninstall.md).

---

## 1. Install

### Option A — Homebrew cask (recommended)

Once the tap and first release are published:

```sh
brew tap openadviser/mdpreview
brew trust --cask openadviser/mdpreview/mdpreview
brew install --cask openadviser/mdpreview/mdpreview
```

The cask installs the **notarized, Developer-ID-signed** `MD Preview.app`, so macOS
can verify it normally through Gatekeeper — you do **not** need to remove
quarantine attributes manually.

> Updates are delivered via Homebrew: run `brew upgrade --cask mdpreview` to get
> the latest notarized build. The cask sets `auto_updates false`, so Homebrew owns
> versioning. (In-app auto-update via Sparkle is on the roadmap.)

### Option B — Download the DMG manually

1. Download `mdpreview-<version>.dmg` from the
   [Releases page](https://github.com/openadviser/mdpreview/releases).
2. Open the DMG and drag **MD Preview** onto **Applications**.
3. Eject the DMG.

Published DMGs are signed with a Developer ID certificate, notarized, and stapled, so they open without Gatekeeper warnings.

---

## 2. Enable the Quick Look extension (one time)

macOS ships every Quick Look extension **disabled** until you turn it on. This is
a system requirement, not an MD Preview quirk.

1. **Launch MD Preview once** (open it from `/Applications` or Spotlight). The first
   launch registers the embedded Quick Look extension with macOS.
2. Open the Quick Look extensions list in System Settings:
   - macOS 15 Sequoia and later: **System Settings → General → Login Items &
     Extensions → Quick Look**.
   - macOS 13 Ventura and 14 Sonoma: **System Settings → Privacy & Security →
     Extensions → Quick Look**.
   - The companion app has an **"Open Quick Look Settings"** button that deep-links
     here on macOS versions that support it.
3. Turn **ON** the switch for **MD Preview**.

That's it. Select any `.md` / `.markdown` file in Finder and press **Space**.

Supported extensions: `.md` `.markdown` `.mdown` `.mkd` `.mdwn` `.mkdn` `.markdn`
`.mdtxt` `.mdtext`.

### The app as a Markdown editor

`MD Preview.app` also registers as an **alternate Editor** for Markdown
files. "Alternate" means it **never steals your default**: double-clicking a `.md`
file keeps opening whatever app opened it before. To edit a file in MD Preview, use
**right-click → Open With → MD Preview** in Finder (or **File → Open** inside the
app). MD Preview appears in the Open With list once the app has been launched at
least once, which registers it with LaunchServices.

---

## 3. Self-test (confirm it works)

The fastest check: pick a Markdown file in Finder and press **Space**. You should
see a rendered preview (headings, code, tables) with a **Preview / Source** toggle
at the top.

### Built-in Self-Test (recommended)

Open **MD Preview** and run **Self-Test**. It checks, and prints a copy-pasteable
diagnostic block for, the things that actually break in the field:

- the extension is **registered** with macOS,
- the extension is **enabled** in System Settings,
- any **competing** Markdown Quick Look extensions (which can win the file
  association nondeterministically — it names them as guidance),
- **bundle integrity** (the embedded web bundle matches the app version),
- a **live offline render** of a sample document (Markdown + math + a Mermaid
  diagram + an image) inside the app's own webview.

### Command-line checks (optional)

```sh
# Is the extension registered? (look for com.openadviser.mdpreview.PreviewExtension)
pluginkit -mAvvv | grep -i mdpreview

# Render a file via the Quick Look CLI (requires a GUI session — see note below):
qlmanage -p /path/to/file.md

# Force Quick Look to reload extensions and clear its cache:
qlmanage -r && qlmanage -r cache
```

> Note: `qlmanage -p` needs a logged-in GUI session (a WindowServer). It will not
> produce a rendered panel over plain SSH or on a headless CI runner.

---

## Troubleshooting

**Preview shows plain text instead of a rendered document.**
Another installed Markdown Quick Look extension probably won the file-type
association (the winner is nondeterministic when several are installed). Run the
app's Self-Test to see which extensions compete, disable the others in
System Settings (**General → Login Items & Extensions → Quick Look** on macOS 15
and later, **Privacy & Security → Extensions → Quick Look** on macOS 13 and 14),
then reset Quick Look:

```sh
qlmanage -r && qlmanage -r cache
```

**MD Preview doesn't appear in the Quick Look extensions list in System Settings.**
Launch `MD Preview.app` at least once so macOS registers the extension, then
re-open System Settings. If it still doesn't appear, run `pluginkit -mAvvv | grep
mdpreview` to confirm registration.

**Nothing happens / blank preview on a very large file.**
Very large or image-heavy documents degrade gracefully with a notice rather than
rendering everything; this is by design (a resource-budget guard).

**Updating.** Run `brew upgrade --cask mdpreview` to update to the latest notarized
build. (In-app auto-update via Sparkle is on the roadmap.) After upgrading,
**relaunch the app once** so macOS re-registers the embedded Quick Look extension
and the alternate-Editor role; until that relaunch, Finder's Open With list and
the extension can lag behind the installed version.

**Uninstalling.**

```sh
brew uninstall --cask mdpreview          # remove the app
brew uninstall --zap --cask mdpreview    # also remove settings, caches, App Group data
```

Or, if you installed the DMG manually, drag `MD Preview.app` from `/Applications`
to the Trash.

---

See [CONTRIBUTING.md](CONTRIBUTING.md) and
[Build MD Preview from source](docs/how-to/build-from-source.md) to build from
source.
