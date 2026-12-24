#!/bin/zsh
# Builds dist/OmniDive.ipa and adds the version to the SideStore source, apps.json.
#   tools/release.sh 1.0.1 "What changed" [--publish]
# --publish also commits, pushes to the omnidive remote and makes the GitHub release.
set -euo pipefail
cd "${0:A:h}/.."
REPO=dragonemprorx90/omnidive PREFIX=io.github.dragonemprorx90
V=${1:?version} NOTES=${2:?what changed} PUBLISH=${3:-}
[[ $V =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "The version looks like 1.0.1"; exit 1 }
B=$(( $(sed -nE 's/.*CURRENT_PROJECT_VERSION: "([0-9]+)".*/\1/p' project.yml) + 1 ))
sed -i '' -E "s/(MARKETING_VERSION: )\"[^\"]*\"/\1\"$V\"/; s/(CURRENT_PROJECT_VERSION: )\"[^\"]*\"/\1\"$B\"/" project.yml
xcodegen generate -q
xcodebuild -quiet -project Stardive.xcodeproj -target Stardive -configuration Release -sdk iphoneos \
  SYMROOT="$PWD/build" OBJROOT="$PWD/build/obj" CODE_SIGNING_ALLOWED=NO STARDIVE_BUNDLE_PREFIX=$PREFIX build
P=$(mktemp -d); trap 'rm -r "$P"' EXIT
mkdir -p "$P/Payload" dist
cp -R build/Release-iphoneos/Stardive.app "$P/Payload/"
cp LICENSE NOTICE docs/WebRTC-LICENSE.txt "$P/Payload/Stardive.app/"
# The debug table names folders of this computer.
xcrun strip -S "$P/Payload/Stardive.app/Stardive" "$P"/Payload/Stardive.app/PlugIns/*.appex/StardiveWidgets
(cd "$P" && zip -qry OmniDive.ipa Payload && unzip -tq OmniDive.ipa)
mv "$P/OmniDive.ipa" dist/OmniDive.ipa
python3 -I tools/source.py dist/OmniDive.ipa "$P/Payload/Stardive.app" "$REPO" "$NOTES"
[[ $PUBLISH == --publish ]] || { echo "Built only. Add --publish to release."; exit 0 }
git add -A && git commit -qm "OmniDive $V" -m "Co-Authored-By: claude-flow <ruv@ruv.net>"
git tag "v$V"
# The file goes up before the source names it, so SideStore never sees a dead link.
git push omnidive "v$V"
gh release create "v$V" dist/OmniDive.ipa -R $REPO --verify-tag --title "OmniDive $V" --notes "$NOTES"
git push omnidive HEAD:main
