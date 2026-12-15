#!/usr/bin/env bash
# Builds a signed app bundle for Google Play, after publishing the matching source (AGPL).
# Usage: scripts/release.sh           raise versionCode, commit, publish source, build build/release/lts-phone-<name>-<code>.aab
#        scripts/release.sh --local   build a signed bundle of the current versionCode only (no bump, no publish)
#        scripts/release.sh --retry   publish the source of the current versionCode and build it (no bump)
# The upload key is ~/.android-keys/lts-phone-upload.jks; its password is in the login Keychain
# (service lts-phone-upload-key) and is passed to Gradle only through the environment.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); cd "$here"
mode=${1:-upload}
store=$HOME/.android-keys/lts-phone-upload.jks
[[ -f $store ]] || { echo "Upload key not found at $store." >&2; exit 1; }

if [[ $mode == upload ]]; then
  [[ -z $(git status --porcelain) ]] || { echo "Commit your changes first." >&2; exit 1; }
  code=$(( $(sed -n 's/^ *versionCode = \([0-9]*\)/\1/p' app/build.gradle.kts) + 1 ))
  sed -i '' "s/^\( *versionCode = \)[0-9]*/\1$code/" app/build.gradle.kts
  git commit -qam "Android build $code" && git push -q
  scripts/publish-source.sh   # the source of every build is public before the build is
elif [[ $mode == --retry ]]; then
  [[ -z $(git status --porcelain) ]] || { echo "Commit your changes first." >&2; exit 1; }
  scripts/publish-source.sh
fi
version=$(sed -n 's/^ *versionName = "\(.*\)"/\1/p' app/build.gradle.kts)
code=$(sed -n 's/^ *versionCode = \([0-9]*\)/\1/p' app/build.gradle.kts)

LTS_UPLOAD_STORE=$store LTS_UPLOAD_PASSWORD=$(security find-generic-password -s lts-phone-upload-key -a upload -w) \
  ./gradlew -q clean testDebugUnitTest lintRelease bundleRelease
out=build/release/lts-phone-$version-$code.aab; mkdir -p build/release
cp app/build/outputs/bundle/release/app-release.aab "$out"
cp app/build/outputs/mapping/release/mapping.txt "build/release/mapping-$version-$code.txt"
jarsigner -verify "$out" >/dev/null && echo "Signed bundle: $out" || { echo "The bundle is not signed." >&2; exit 1; }
