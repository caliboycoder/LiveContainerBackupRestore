#!/bin/bash
# Builds the Foundation-only core for macOS and runs tests/test_core.m, then checks that Apple's
# own `aea` and `aa` tools can open a backup (so backups stay readable without LiveContainerBackupRestore).
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=${TMPDIR:-/tmp}/livecontainerbackuprestore-test-build
WORK=${TMPDIR:-/tmp}/livecontainerbackuprestore-tests
mkdir -p "$OUT"

CORE=(Sources/LCBCommon.m Sources/LCBEnvironment.m Sources/LCBSigning.m Sources/LCBScanner.m Sources/LCBArchive.m
      Sources/LCBKeychain.m Sources/LCBDefaults.m Sources/LCBRestoreEngine.m Sources/LCBOperations.m
      Sources/LCBSettings.m)

clang -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Werror -g -fsanitize=address,undefined \
  -DLCB_VERSION='"test"' -DLCB_TESTING -ISources "${CORE[@]}" tests/test_core.m \
  -framework Foundation -framework Security -lAppleArchive -o "$OUT/test_core"

"$OUT/test_core" "$WORK"

# Updater: release-meta.json validation (set LCB_TEST_ONLINE=1 to also install the latest release
# from GitHub into a temporary folder). Built as a very old build so every release is newer.
clang -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Werror -g -fsanitize=address,undefined \
  -DLCB_VERSION='"test"' -DLCB_COMMIT_TIME=1 -ISources Sources/LCBCommon.m Sources/LCBEnvironment.m Sources/LCBSigning.m Sources/LCBUpdater.m \
  tests/test_updater.m -framework Foundation -o "$OUT/test_updater"
"$OUT/test_updater" "$WORK-updater"

# Cross-check with the system tools: password material is "LCBackup-v1:" + password.
aea decrypt -i "$WORK/backup.lcbackup" -o "$WORK/backup.aar" -password-value 'LCBackup-v1:correct horse' >/dev/null
aa list -i "$WORK/backup.aar" > "$WORK/list.txt"
grep -qx 'LCBackupMeta/manifest.plist' "$WORK/list.txt"
grep -qx 'Documents/Applications/Demo.app/Demo' "$WORK/list.txt"
grep -qx 'LiveContainer/Data/Application/S1/Documents/s.txt' "$WORK/list.txt"
grep -qx 'Documents/Data/Application/U1/Library/Caches' "$WORK/list.txt"
if grep -q 'thumb.bin\|containerLock\|Documents/LiveContainerBackupRestore\|Documents/LCBackup\|U1/tmp$' "$WORK/list.txt"; then
  echo "FAIL: excluded entries found in the archive" >&2
  exit 1
fi
aea decrypt -i "$WORK/backup-caches.lcbackup" -o "$WORK/caches.aar" -password-value 'LCBackup-v1:correct horse' >/dev/null
aa list -i "$WORK/caches.aar" | grep -q 'Library/Caches/img/thumb.bin'
echo "aea/aa cross-check OK"
