#!/bin/zsh
# Builds dist/iCTRLUITests-Runner.ipa from vendor/iCTRL and adds it to the runner's own SideStore source, runner.json.
#   tools/runner.sh 1.1.0 "What changed"     then release it under the tag runner-v1.1.0
set -euo pipefail
cd "${0:A:h}/.."
V=${1:?version} NOTES=${2:?what changed} ROOT=$PWD W=$PWD/build/runner
[[ $V =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "The version looks like 1.1.0"; exit 1 }
mkdir -p "$W" dist
rsync -a --delete --exclude /build vendor/iCTRL/ "$W/"
cd "$W"
# Only the runner: iCTRL's own app needs a 215 MB framework and OmniDive does not use it.
perl -0pi -e 's/    dependencies:\n      - target: iCTRL\n//; s/\nschemes:\n.*//s' project.yml
xcodegen generate -q
Scripts/stamp-build.sh
xcodebuild -quiet -project iCTRL.xcodeproj -target iCTRLUITests -configuration Debug -sdk iphoneos ARCHS=arm64 \
  SYMROOT="$W/build/sym" OBJROOT="$W/build/obj" CODE_SIGNING_ALLOWED=NO ICTRL_BUNDLE_PREFIX=com.openminis build
# make goes on to package iCTRL's own app, which is not there: only the runner's file counts.
make -o build ipa UNSIGNED=1 BUILD_DIR=build/sym/Debug-iphoneos > build/make.log 2>&1 || true
[[ -f iCTRLUITests-Runner.ipa ]] || { tail -20 build/make.log; exit 1 }
P=$(mktemp -d); trap 'rm -r "$P"' EXIT
unzip -q iCTRLUITests-Runner.ipa -d "$P"
APP=$P/Payload/iCTRLUITests-Runner.app TEST=$P/Payload/iCTRLUITests-Runner.app/PlugIns/iCTRLUITests.xctest
cp LICENSE NOTICE.md "$APP/"; cp "$ROOT/vendor/VENDORED.md" "$APP/CHANGES.md"
plutil -replace CFBundleShortVersionString -string "$V" "$APP/Info.plist"
plutil -replace CFBundleVersion -string "${V//./}" "$APP/Info.plist"
# The debug table and two error messages name folders of this computer. Same length, so nothing in the file moves.
xcrun strip -S "$TEST/iCTRLUITests" 2>/dev/null
W=$W perl -0777 -pi -e 'my $w = $ENV{W}; my $n = "/runner" . "/" x (length($w) - 7); s/\Q$w\E/$n/g' "$TEST/iCTRLUITests"
for part in "$APP"/Frameworks/*.dylib "$TEST" "$APP"; do codesign --force --timestamp=none --sign - "$part" 2>/dev/null; done
codesign --verify --deep --strict "$APP"
(cd "$P" && zip -qry runner.ipa Payload && unzip -tq runner.ipa)
mv "$P/runner.ipa" "$ROOT/dist/iCTRLUITests-Runner.ipa"
cd "$ROOT" && python3 -I tools/runner_source.py dist/iCTRLUITests-Runner.ipa "$APP" "$NOTES"
echo "Built runner $V"
