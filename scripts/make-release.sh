#!/bin/bash
# Builds a universal Explorer.app (Apple silicon + Intel) and zips it for a GitHub release.
# Usage: scripts/make-release.sh 1.0.0   ->  build/MacWinExplorer-1.0.0.zip
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: make-release.sh <version>}"
VERSION="$VERSION" UNIVERSAL=1 NO_INSTALL=1 ./scripts/build-app.sh
ZIP="build/MacWinExplorer-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent build/Explorer.app "$ZIP"
echo "Release archive: $ZIP"
