#!/usr/bin/env bash
#
# dev-reset-quicklook.sh — flush Quick Look so a freshly rebuilt mdpreview appex is
# picked up immediately during development.
#
# macOS caches Quick Look previews/thumbnails aggressively and keeps a long-lived
# `quicklookd` agent alive, so after you rebuild + re-embed the web bundle (or re-sign
# the appex) Finder/Spacebar can keep showing the OLD render. This resets all three:
#
#     qlmanage -r          # reload Quick Look generators/extensions
#     qlmanage -r cache    # purge the rendered preview/thumbnail cache
#     killall -KILL quicklookd   # force the QL agent to relaunch on next preview
#
# This is a DEVELOPER convenience only — end users never need it. It does NOT register,
# enable, sign, or install the extension; it only clears caches and the running agent.
#
# After running this, verify the new build is live with:
#     scripts/selftest.sh
#
# Notes / caveats:
#   * `qlmanage -r` and `-r cache` print a deprecation-flavored warning on some macOS
#     versions but still work; the output is informational.
#   * Quick Look enablement is keyed to the appex bundle id and survives this reset and
#     app updates, so you do NOT have to re-enable the extension afterward.
#   * If a preview still looks stale, log out/in (or reboot) — quicklookd state can be
#     pinned per-login-session.
#   * To (re)register a locally built appex without installing to /Applications:
#         pluginkit -a "/path/to/MD Preview.app/Contents/PlugIns/PreviewExtension.appex"

set -euo pipefail

echo "dev-reset-quicklook: reloading Quick Look generators (qlmanage -r) ..."
qlmanage -r || true

echo "dev-reset-quicklook: purging Quick Look preview/thumbnail cache (qlmanage -r cache) ..."
qlmanage -r cache || true

echo "dev-reset-quicklook: killing quicklookd (it relaunches on the next preview) ..."
killall -KILL quicklookd 2>/dev/null || true

echo "dev-reset-quicklook: done. Verify with: scripts/selftest.sh"
