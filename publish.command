#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then echo "Run this on your Mac."; exit 1; fi
if ! command -v gh >/dev/null 2>&1; then
  echo "Install GitHub CLI from https://cli.github.com/ (or run brew install gh if you have Homebrew)."
  exit 1
fi
# A GitHub account must be authorized on this computer, never inside the source.
if ! gh auth status --hostname github.com >/dev/null 2>&1; then
  gh auth login --hostname github.com --git-protocol https --web
fi
gh auth setup-git --hostname github.com
OWNER="$(gh api user --jq .login)"
OWNER_ID="$(gh api user --jq .id)"
REPO="$OWNER/order-up"
if [[ -d .git ]] || gh repo view "$REPO" >/dev/null 2>&1; then
  echo "A local Git repository or $REPO already exists. Stopping so no existing repository is overwritten."
  exit 1
fi
echo
echo "This publishes the app source, original artwork, README, and a downloadable preview to:"
echo "https://github.com/$REPO"
echo "Your local tasks and calendar data are not included."
echo
echo "Choose the license you want to grant publicly:"
echo "  1) MIT code; original artwork reserved (allow use in Order Up itself)"
echo "  2) MIT code and artwork"
echo "  3) No open-source license for now (source visible; no additional reuse permission)"
printf "Choose 1, 2, or 3 (or press Return to cancel): "
read -r CHOICE
case "$CHOICE" in 1|2|3) ;; *) echo "Canceled."; exit 0;; esac
printf "Copyright holder name (press Return to use your GitHub username %s): " "$OWNER"
read -r HOLDER
HOLDER="${HOLDER:-$OWNER}"
if [[ "$CHOICE" == 1 || "$CHOICE" == 2 ]]; then
  # Substitute a literal string, avoiding accidental shell/sed interpretation.
  awk -v holder="$HOLDER" '{if ($0=="Copyright (c) 2026 COPYRIGHT_HOLDER") print "Copyright (c) 2026 " holder; else print}' scripts/MIT-template.txt > LICENSE
else
  rm -f LICENSE
fi
case "$CHOICE" in
  1)
    cat > LICENSE-NOTICE.md <<NOTICE
# Licensing

The source code and documentation are released under the [MIT License](LICENSE).
This license excludes the artwork in Assets, including the app icon. The artwork is reserved to Order Up. You may use the artwork as provided in Order Up, but separate reuse or redistribution of the artwork is not authorized.

Copyright (c) 2026 $HOLDER.
NOTICE
    ;;
  2)
    cat > LICENSE-NOTICE.md <<NOTICE
# Licensing

The source code, documentation and artwork are released under the [MIT License](LICENSE).

Copyright (c) 2026 $HOLDER.
NOTICE
    ;;
  3)
    cat > LICENSE-NOTICE.md <<NOTICE
# Licensing

Copyright (c) 2026 $HOLDER.

The source is publicly visible. No open-source license has been granted. You may download and run Order Up for personal use. No additional permission to modify, redistribute or reuse this source or artwork is granted.
NOTICE
    ;;
esac
printf "Publish publicly under the selected terms? Type PUBLISH to continue: "
read -r CONFIRM
if [[ "$CONFIRM" != PUBLISH ]]; then echo "Canceled; nothing was uploaded."; exit 0; fi
echo "Building the universal preview first; no repository will be created if the build fails."
bash package.command
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)"
git init -b main
# A repository-local identity avoids publishing your private email address.
git config user.name "$OWNER"
git config user.email "${OWNER_ID}+${OWNER}@users.noreply.github.com"
# Explicit allowlist of public files, never git add . on a user's existing folder.
git add -- .gitignore .github/workflows/build.yml README.md LICENSE-NOTICE.md \
  Info.plist build.command package.command publish.command scripts/MIT-template.txt \
  docs/USER-GUIDE.md docs/RELEASE-NOTES.md docs/PUBLISHING.md Sources/main.swift \
  Assets/AppIcon.icns Assets/printer.png Assets/spike.png Assets/kitchen.png Assets/tomato-rotary.png
if [[ -f LICENSE ]]; then git add -- LICENSE; fi
git commit -m "Initial public preview of Order Up"
gh repo create "$REPO" --public --source=. --remote=origin --push \
  --description "A tactile restaurant-themed productivity desk for macOS."
gh release create "v$VERSION" \
  "dist/OrderUp-${VERSION}-macOS.dmg" "dist/OrderUp-${VERSION}-macOS.dmg.sha256" \
  --target "$(git rev-parse HEAD)" --prerelease --title "Order Up $VERSION (Preview)" \
  --notes-file docs/RELEASE-NOTES.md --repo "$REPO"
echo
echo "Repository: https://github.com/$REPO"
echo "Share this download page: https://github.com/$REPO/releases/tag/v$VERSION"
echo "Preview builds are unnotarized and may be blocked by Gatekeeper."
