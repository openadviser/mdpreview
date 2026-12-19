# mdpreview — Homebrew CASK
#
# This installs the notarized, Developer-ID-signed Quick Look preview app
# (MD Preview.app, which embeds the sandboxed PreviewExtension.appex).
#
# UPDATES: updates ship via Homebrew — `brew upgrade --cask mdpreview`.
# In-app Sparkle auto-update is on the roadmap and not wired in, so the cask
# sets `auto_updates false` and Homebrew fully owns version management.
#
# SOURCE OF TRUTH: this in-repo copy is a reference/template. The published cask
# lives in the EXTERNAL tap (`openadviser/homebrew-mdpreview`), which owns the live
# `version`/`sha256`. On each tagged release, `.github/workflows/release.yml` runs
# `brew bump-cask-pr` against that tap to open a version/sha bump PR — it does NOT
# rewrite this file or rely on in-file markers. NOTE: `bump-cask-pr` requires the
# cask to ALREADY EXIST in the tap, so the FIRST release must be bootstrapped by
# creating the cask in the tap by hand (copy this file in); subsequent releases
# are then automated. The `version`/`sha256` below are placeholders for local
# installs from this repo and are not authoritative for the tap.
cask "mdpreview" do
  version "0.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/openadviser/mdpreview/releases/download/v#{version}/mdpreview-#{version}.dmg",
      verified: "github.com/openadviser/mdpreview/"
  name "MD Preview"
  desc "Reliable, themeable Markdown Quick Look previewer"
  homepage "https://github.com/openadviser/mdpreview"

  # Homebrew owns updates (in-app Sparkle auto-update is roadmap), so a
  # plain GitHub-releases livecheck is the right strategy: `brew livecheck` / the
  # release bot reads the latest release tag to detect a new version.
  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates false
  depends_on macos: :ventura # macOS 13+ or newer (the appex uses the modern QLPreviewingController API)

  app "MD Preview.app"

  # Quit a running copy before replacing the bundle so the embedded appex
  # re-registers cleanly on next launch.
  uninstall quit: "com.openadviser.mdpreview"

  # `zap` is what `brew uninstall --zap mdpreview` removes: every bit of state the
  # app and its embedded Quick Look extension can write. This covers the shared
  # App Group container, the sandboxed appex's container, both preference domains
  # (the unsandboxed companion app and the sandboxed appex's appex-local
  # UserDefaults, where `lastUsedMode` is persisted), caches, and
  # saved window state. Entries are alphabetized (a Homebrew style rule); paths
  # that don't exist on a given machine are skipped harmlessly.
  #
  # NOTE: there is no auto-update network state to clean up yet. When in-app Sparkle
  # ships (roadmap), re-add its bookkeeping here (e.g. `~/Library/Caches/
  # com.openadviser.mdpreview.ShipIt` is a Squirrel.Mac artifact, NOT Sparkle;
  # Sparkle uses `~/Library/HTTPStorages/com.openadviser.mdpreview*`).
  zap trash: [
    "~/Library/Caches/com.openadviser.mdpreview",                    # app caches
    "~/Library/Caches/com.openadviser.mdpreview.PreviewExtension",   # appex caches
    "~/Library/Containers/com.openadviser.mdpreview.PreviewExtension", # appex sandbox container
    "~/Library/Group Containers/group.com.openadviser.mdpreview",    # shared settings (app <-> appex)
    "~/Library/Preferences/com.openadviser.mdpreview.plist",                  # app prefs
    "~/Library/Preferences/com.openadviser.mdpreview.PreviewExtension.plist", # appex lastUsedMode
    "~/Library/Saved Application State/com.openadviser.mdpreview.savedState", # window/restore state
  ]

  caveats <<~EOS
    MD Preview installs a Quick Look extension that macOS requires you to enable
    once, by hand. To finish setup:

      1. Launch MD Preview once (open it from /Applications or Spotlight). The
         first launch registers the embedded Quick Look extension with macOS.

      2. Enable the extension:
           macOS 15 or later:
             System Settings > General > Login Items & Extensions > Quick Look
           macOS 13 or 14:
             System Settings > Privacy & Security > Extensions > Quick Look
         and turn ON "MD Preview" (the companion app has an "Open Quick Look
         Settings" button and a built-in Self-Test that walks you through this).

      3. Select a Markdown file in Finder and press Space to preview it.

    If a preview shows plain text, another installed Markdown Quick Look
    extension may have won the file-type association. Run the app's Self-Test
    (it names any competing extensions), or reset Quick Look with:
           qlmanage -r && qlmanage -r cache

    MD Preview can also EDIT Markdown files (open one via File > Open, or
    right-click a file in Finder > Open With > MD Preview) and has a
    File > Export menu (self-contained HTML, PDF, Word/OpenDocument).
    The app registers as an ALTERNATE editor only -- it never becomes your
    default Markdown app; double-clicking .md files keeps opening whatever
    opened them before.

    Updates: run `brew upgrade --cask mdpreview`. In-app auto-update (Sparkle)
    is on the roadmap. After upgrading, launch the app once so macOS
    re-registers the Quick Look extension and the editor role.
  EOS
end
