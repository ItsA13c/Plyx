#!/bin/zsh
# Build, sign and install Plyx on the iPhone, from an SSH session.
#   ssh -t -i ~/.ssh/key alec@<mac> ~/Documents/PrismPlay/install-to-iphone.sh
# Re-run weekly: free Personal Team signatures expire after 7 days.
set -euo pipefail
DEVICE="${PLYX_DEVICE:-00008130-00012CAA0C92001C}"
DD="$HOME/Library/Caches/plyx-device-build"
cd "$(dirname "$0")"

echo "==> Unlocking the login keychain for code signing (Mac password)"
security unlock-keychain "$HOME/Library/Keychains/login.keychain-db"

echo "==> Building and signing"
xcodebuild -project Plyx.xcodeproj -scheme Plyx -configuration Debug \
  -destination "id=$DEVICE" -derivedDataPath "$DD" -allowProvisioningUpdates build \
  2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | grep -v "ignoring file" || true
APP="$DD/Build/Products/Debug-iphoneos/Plyx.app"
[[ -d "$APP/_CodeSignature" ]] || { echo "build or signing failed"; exit 1; }

echo "==> Installing (keep the iPhone unlocked)"
xcrun devicectl device install app --device "$DEVICE" "$APP" 2>&1 | grep -E "installed|App installed|error|Error" || true

rm -rf "$DD"
echo "==> Done. Cleared the build cache."
