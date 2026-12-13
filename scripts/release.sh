#!/usr/bin/env bash
# Builds and uploads both apps to App Store Connect (TestFlight), after publishing the matching source.
# Usage: scripts/release.sh            bump the build number, publish source, archive, upload
#        scripts/release.sh --local    archive and export signed builds to build/export only (no bump, no upload)
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); cd "$here"
mode=${1:-upload}
team=$(sed -n 's/^ *DEVELOPMENT_TEAM: *//p' project.yml | head -1)

if [[ $mode != --local ]]; then
  [[ -z $(git status --porcelain) ]] || { echo "Commit your changes first." >&2; exit 1; }
  build=$(( $(sed -n 's/^ *CURRENT_PROJECT_VERSION: *"\(.*\)"/\1/p' project.yml) + 1 ))
  sed -i '' "s/^\( *CURRENT_PROJECT_VERSION: *\)\".*\"/\1\"$build\"/" project.yml
  git commit -qam "Build $build" && git push -q
  scripts/publish-source.sh   # AGPL: the source of every build is public before the build is
fi
scripts/make-ringtones.sh >/dev/null
xcodegen generate -q

destination=$([[ $mode == --local ]] && echo export || echo upload)
options=build/ExportOptions.plist; mkdir -p build
cat > "$options" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$destination</string>
  <key>teamID</key><string>$team</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST

for platform in iOS macOS; do
  archive=build/archives/LTSPhone-$platform.xcarchive
  rm -rf "$archive"
  xcodebuild -quiet -project LTSPhone.xcodeproj -scheme "LTSPhone-$platform" -configuration Release \
    -destination "generic/platform=$platform" -archivePath "$archive" -allowProvisioningUpdates archive
  xcodebuild -quiet -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
    -exportPath "build/export/$platform" -allowProvisioningUpdates
  echo "$platform: $([[ $destination == upload ]] && echo uploaded || echo "exported to build/export/$platform")"
done
