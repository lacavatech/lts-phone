#!/usr/bin/env bash
# One-time setup after cloning: Linphone SDK package, then the Xcode project (XcodeGen).
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/fetch-linphone-sdk.sh
command -v xcodegen >/dev/null || { echo "Install XcodeGen first: brew install xcodegen" >&2; exit 1; }
xcodegen generate --quiet
echo "Open LTSPhone.xcodeproj"
