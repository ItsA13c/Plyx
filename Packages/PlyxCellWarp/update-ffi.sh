#!/usr/bin/env bash
# Rebuild CellWarpFFI.xcframework from the CellWarp repo and copy it here.
#   ./update-ffi.sh [path-to-CellWarp-checkout]   (default ~/Documents/CellWarp)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${1:-$HOME/Documents/CellWarp}"
export PATH="/opt/homebrew/opt/rustup/bin:/opt/homebrew/bin:$PATH"
"$REPO/scripts/build_ios_xcframework.sh" "$REPO/dist"
mkdir -p "$HERE/Frameworks"
rsync -a --delete "$REPO/dist/CellWarpFFI.xcframework/" "$HERE/Frameworks/CellWarpFFI.xcframework/"
echo "Updated $HERE/Frameworks/CellWarpFFI.xcframework"
