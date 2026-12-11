# LiveContainerBackupRestore: full backup and restore for LiveContainer, delivered as a tweak dylib

Status: implemented (v1). Sections 1-3 are the analysis; section 4 describes the shipped design.
Source analysed: LiveContainer/LiveContainer @ 5e25b29 (Dec 5 2026), cloned to `../LiveContainer`.

## 1. Can a tweak dylib do this? Yes

LiveContainer runs every guest app inside its own process (`LiveContainer/LCBootstrap.m`,
`invokeAppMain`). It only changes `HOME`/`CFFIXED_USER_HOME` and swizzles a few APIs. The
process keeps LiveContainer's sandbox, entitlements and keychain groups, so any code loaded
into a guest can read and write everything LiveContainer owns.

How tweaks get loaded (`TweakLoader/TweakLoader.m`):

- Every `.dylib`/`.framework` in the root of `Documents/Tweaks` is a global tweak and is
  loaded into every guest app (names ending in `.disabled` are skipped).
- Files in the tweak folder chosen for an app (`LCTweakFolder`) are loaded only into that app.
- Settings → tap the version text 5 times (developer mode) → "Load Tweaks to LiveContainer
  Itself" (`LCLoadTweaksToSelf`, `LCBootstrap.m:941`) loads the global tweaks into the
  LiveContainer UI process too, with no guest app running.
- In JIT-less mode LiveContainer re-signs tweaks whose signature is invalid before it launches
  an app. The Tweaks tab also has a "Sign" toolbar button (`LCTweaksView.swift:147`).
- TweakLoader returns early when the Tweaks root holds one item or less (`[globalTweaks count] <= 1`).
  The `TweakLoader.dylib` symlink that normally makes the count 2 is only created when a guest app
  launches (`LCBootstrap.m:436`). On a fresh install with no apps the user therefore adds any
  folder next to `LiveContainerBackupRestore.dylib`.

So the current install can get backup/restore by copying one dylib into the Tweaks folder.
Nothing has to be reinstalled.

Runtime values a tweak can use (all set by LiveContainer before tweaks load):

| Need | Source |
|---|---|
| LiveContainer's real home | `getenv("LC_HOME_PATH")` (guest `HOME` points at the guest's container) |
| LiveContainer settings | `+[NSUserDefaults lcUserDefaults]` (category in the main executable) |
| App group root | `+[NSUserDefaults lcAppGroupPath]` / `+[LCSharedUtils appGroupPath]` |
| Team ID | `+[LCSharedUtils teamIdentifier]` |
| Running in a multitask window | `+[NSUserDefaults isLiveProcess]` |
| Running inside the LC UI | `+[NSUserDefaults guestAppInfo] == nil` |

## 2. What "the entire LiveContainer" consists of

| # | Data | Location | Survives deleting LC? |
|---|---|---|---|
| 1 | Private guest app bundles (+ `LCAppInfo.plist`: data UUID, containers, tweak folder, per-app settings) | `$LC_HOME/Documents/Applications/*.app` | No |
| 2 | Private guest data containers (+ `LCContainerInfo.plist`: keychain group number, IDFV spoof) | `$LC_HOME/Documents/Data/Application/<uuid>` | No |
| 3 | Guest app-group data | with SideStore: `<appgroup>/LiveContainer/Data/AppGroup/<group>`; without: `$LC_HOME/Documents/Data/AppGroup/<group>` (`NSFileManager+GuestHooks.m`) | App group only if SideStore stays installed |
| 4 | Tweaks (global + per-app folders) | `$LC_HOME/Documents/Tweaks` | No |
| 5 | Shared apps / data / tweaks ("move to app group") | `<appgroup>/LiveContainer/{Applications,Data,Tweaks}` | Same as 3 |
| 6 | Built-in SideStore data (LC+SideStore build) | `$LC_HOME/Documents/SideStore` | No |
| 7 | LiveContainer settings | `$LC_HOME/Library/Preferences/<LC bundle id>.plist` | No |
| 8 | Guest keychain items (logins, tokens) | access groups `<TEAMID>.com.kdt.livecontainer.shared[.1-127]` (`SecItem.m`) | Yes, but only reachable with the same team ID |

`<appgroup>` is `group.com.SideStore.SideStore.<TEAMID>` (or the AltStore one), so it changes
when the Apple ID (team ID) changes. Guest preferences are already inside item 2
(`Library/Preferences`, redirected by `NSUserDefaults.m`).

## 3. Before building: when no backup is needed

iOS treats installing an IPA with the same bundle ID over an existing app as an update and
keeps its data, even when the installed copy has expired or its certificate was revoked.
SideStore names the app `com.kdt.livecontainer.<TEAMID>`. With the **same Apple ID**,
reinstalling or refreshing LiveContainer **without deleting it first** keeps all apps, data,
tweaks, settings and keychain. Data is lost when the old app is deleted, or when a different
Apple ID is used (new team ID → new bundle ID → a separate, empty app).

The backup below covers the remaining cases: a different Apple ID, accidental deletion, a new
phone, or rollback.

## 4. Design

### 4.1 Delivery

One dylib, `LiveContainerBackupRestore.dylib` (plain clang + iOS SDK, arm64, Objective-C, no third-party
dependencies, iOS 15+). It works in three placements:

| Placement | Use |
|---|---|
| `Documents/Tweaks/LiveContainerBackupRestore.dylib` (global) | Current install: open any guest app, use the gesture |
| Global + "Load Tweaks to LiveContainer Itself" | Restore on a fresh LiveContainer with no apps installed yet |
| A per-app tweak folder | Limit it to one small guest app |

Triggers:
- A three-finger long press (1 s) anywhere opens the LiveContainerBackupRestore panel. iOS uses three-finger
  pinch/swipe/double-tap for text editing, not long press. The recognizer is attached to every
  window, recognizes simultaneously with the app's own gestures and does not cancel touches.
- A floating button (draggable, position saved). It is on by default inside LiveContainer
  itself and off by default inside apps. It lives in its own 56x56 window, so it never affects the
  app's status bar or rotation.
- The panel and its alerts live in a separate overlay window above the app.

### 4.2 Backup file

- Container: Apple Archive (`AppleArchive.framework`, iOS 14+), LZFSE compression, streamed
  straight to the destination. It keeps symlinks, permissions and timestamps. A Mac can open
  it with `aa extract -i x.lcbackup -d out` (with `aea decrypt` first if encrypted).
- Always encrypted: Apple Encrypted Archive, profile
  `AEA_PROFILE__HKDF_SHA256_AESCTR_HMAC__SCRYPT__NONE` with `AEA_CONTEXT_FIELD_PASSWORD`
  (iOS 14.5+), with LZFSE compression inside AEA. Guest data and keychain both contain session
  tokens. AEA only accepts 20-256 byte passwords (measured), so the password material is
  `"LCBackup-v1:" + NFC(password)` and the UI asks for 8+ characters.
- Archive layout (disjoint top-level names, one archive stream):

```
Documents/...          from $LC_HOME/Documents (items 1, 2, 3, 4, 6)
LiveContainer/...      from <appgroup>/LiveContainer (items 3, 5)
LCBackupMeta/manifest.plist
LCBackupMeta/lc-defaults.plist    filtered item 7
LCBackupMeta/keychain.plist       item 8 (only if chosen)
```

- Excluded: `Data/Application/*/tmp` (symlink LC recreates at launch), `Documents/LiveContainerBackupRestore`
  (tool work folder), `LiveContainer/containerLock.plist`, and by default the contents of every
  `.../Library/Caches` outside app bundles (option "Include caches"). The empty folder itself is
  kept. Pruning it in Apple Archive drops the folder too, so its children are excluded instead.
- Entry fields: `TYP,PAT,LNK,DEV,DAT,MOD,MTM`. Owner/group are left out because everything
  belongs to `mobile`.
- Metadata entries are written from memory with `AAArchiveStreamWriteHeader/WriteBlob`, so the
  keychain export never touches the disk unencrypted. On restore they are read in a first pass
  that stops at the first payload entry, and the extractor skips them.
- Manifest: format version, creation date, LC version and bundle ID, source team ID, app
  group ID, device model and iOS version, app list (name, bundle ID, version, data UUIDs),
  byte and file counts per section, whether caches/keychain are included.

### 4.3 Backup flow

1. Refuse inside a multitask window (`isLiveProcess`): that process runs in the LiveProcess
   extension sandbox, not LiveContainer's.
2. Panel shows the size estimate and options (caches, keychain, password).
3. User picks a destination **folder outside LiveContainer** (iCloud Drive, On My iPhone,
   USB drive) with `UIDocumentPickerViewController(forOpeningContentTypes:[.folder])`. The
   security-scoped bookmark is saved so later backups go there directly.
4. Write `LiveContainer-<date>.lcbackup.partial` on a background queue, progress in the
   panel, `idleTimerDisabled = YES`. Rename to `.lcbackup` when complete; delete the partial
   file on failure or cancel.
5. Keychain export calls the real `SecItemCopyMatching`. Inside a guest, LiveContainer
   rebinds `SecItem*` in every image's GOT (litehook, `S_LAZY/NON_LAZY_SYMBOL_POINTERS`
   sections only, also applied to images loaded later). Its `dlsym` hook returns the
   replacement too. LiveContainerBackupRestore therefore calls through `volatile` function pointers stored in
   `__DATA,__data`, which are bound by dyld and not rebound. LiveContainer uses the same pattern
   for its own `orig_SecItem*`, and CI checks the fixup location. The export covers generic/internet
   passwords, certificates and software keys with data and attributes, and only items from
   `*.com.kdt.livecontainer.shared[.N]` groups. Items needing user presence are skipped
   (`kSecUseAuthenticationUISkip`), and Secure Enclave keys cannot be exported. Both are counted.

Guest apps other than the host are not running while LiveContainer is in the foreground
(except multitask windows, which the panel asks the user to close), so their files are
consistent.

### 4.4 Restore flow

Recommended order on a fresh install: install LiveContainer → import the certificate from
SideStore (JIT-less) → add `LiveContainerBackupRestore.dylib` → restore.

1. Pick the `.lcbackup`, enter the password if encrypted, read and show the manifest.
2. Check free space against the manifest size.
3. Extract everything into `Documents/LiveContainerBackupRestore/staging` (same volume as the targets). Nothing
   live is touched yet, so cancel or failure only deletes the staging folder.
4. Swap with `rename()`, which is instant on APFS. Each target (`Documents/Applications`,
   `Documents/Data`, `Documents/Tweaks`, `Documents/SideStore`,
   `<appgroup>/LiveContainer/{Applications,Data,Tweaks}`) moves to
   `Documents/LiveContainerBackupRestore/previous/`, and the staged copy moves into place. Every step is written
   to `Documents/LiveContainerBackupRestore/journal.plist` first. If the process dies mid-swap, the next load of
   the dylib finishes or rolls back from the journal. The folder is visible in the Files app
   for manual recovery.
5. Copy the running `LiveContainerBackupRestore.dylib` (found with `dladdr`) into the restored Tweaks folder so
   the tool stays installed even if the backup did not contain it.
6. Keychain (if present, before the swap): rewrite the team prefix of `agrp` to the current team
   ID, drop computed attributes, and `SecItemAdd`. On `errSecParam` retry with a per-class minimal
   attribute set, then without `sync`. On `errSecDuplicateItem` keep the existing item. With the
   same team ID the items usually still exist, because keychain survives app deletion.
7. Swap (journaled), then settings: keys starting with `LC` plus `darkModeIcon`,
   `dynamicColors`, `BKNoWatchdogs`, written with `[NSUserDefaults lcUserDefaults]` /
   `lcSharedDefaults` and synchronized. Never exported or restored: `LCCertificatePassword`,
   `LCCertificateData`, `LCCertificateTeamId`, `LCCertificateUpdateDate`, `LCAppGroupID`,
   `LCBundleIdChecked`, `LCNeedToAcquireJIT`, `LCDeviceUDID`, `LCLastIOSBuildVersion`,
   `LCLoadTweaksToSelf`, `LCWaitForDebugger`, `LC32BitTranslationLayerLogFile`, `LCOpenSideStore`,
   `LCLaunchExtension*`, `LCBundleID.*`. Non-`LC` keys (`selected`, `error`, ...) are never
   included.
8. Write `last-restore.plist` and `_exit(0)` immediately. No atexit handlers run, so the host app
   cannot write its old state into the restored data. `staging/` and `previous/` are deleted on the
   next load, and the summary is shown then.

After the restore, LiveContainer itself handles:

- **Re-signing.** `checkCodeSignature` uses `F_CHECK_LV`, which fails for code signed by a
  different team, so apps and tweaks are re-signed on their next launch. With the same team
  but a revoked certificate the check may still pass; then use the app's "Force Sign" option.
- **Bundle ID.** For apps using "Use LiveContainer's bundle ID", LiveContainer rewrites
  `CFBundleIdentifier` at launch.
- **External containers.** Containers stored on external storage (`bookmarkData`) have to
  be re-added. LiveContainer reports this at launch.

### 4.5 Host-process safety

When the restore runs inside a guest app, that app's bundle and data are among the folders
being swapped. Extraction (the slow part) does not touch them. The swap takes milliseconds
and the process exits right after it. Running the restore from the LiveContainer UI
placement, or from a small guest app, avoids even that window.

### 4.6 Files

```
LiveContainerBackupRestore/
  Makefile, .github/workflows/build.yml   (clang + iOS SDK, macos-15-intel, release LiveContainerBackupRestore.dylib)
  Sources/LCBTweak.m            constructor, double-load guard
  Sources/LCBEnvironment.m      LC paths, team ID, app group, isLiveProcess via runtime lookups
  Sources/LCBScanner.m          exclusion rules, size scan, installed apps
  Sources/LCBArchive.m          Apple Archive / AEA write, metadata read, extract
  Sources/LCBKeychain.m         export/import through unrebound SecItem pointers
  Sources/LCBDefaults.m         filtered LC settings export/import
  Sources/LCBRestoreEngine.m    swap plan, journal, rollback, keep-own-dylib
  Sources/LCBOperations.m       backup / inspect / restore / recover as whole operations
  Sources/LCBSettings.m         the tool's own settings
  Sources/UI/                   presenter (gesture, button, overlay), panel, progress
  tests/test_core.m, scripts/test-mac.sh
```

Concurrency: UI on the main queue. Archive work runs on a background queue, and Apple Archive
uses its own worker threads. Cancellation is polled from the message callback at most every
4 MB / 0.2 s and before each source tree, and returns -1 to abort. Reads and writes of the backup
file are wrapped in `NSFileCoordinator` (iCloud Drive downloads on demand).

Tests: `scripts/test-mac.sh` builds the Foundation-only core for macOS with ASan/UBSan. It
backs up a fake LiveContainer (private + app-group apps, two containers, caches, symlinks,
SideStore, preferences) and restores it into a different fake install with another team ID.
It then checks every file, mode, symlink and setting, a simulated crash mid-swap with rollback
on the next launch, cancellation, wrong password, non-backup files and hostile archive paths.
Finally it opens the backup with Apple's `aea`/`aa` command-line tools.

### 4.7 Updates

`LCBUpdater` reads `https://github.com/caliboycoder/LiveContainerBackupRestore/releases/latest/download/release-meta.json`
(written by `scripts/release-meta.py` in CI). A release is newer when its `commitTime` is later
than the `LCB_COMMIT_TIME` baked in by the Makefile.

Install steps:
1. Download over HTTPS. Redirects are followed only within github.com / *.githubusercontent.com,
   and the size is capped.
2. Verify size, SHA-256 and that the file is a thin arm64 `MH_DYLIB`.
3. Save it next to the installed dylib as `LiveContainerBackupRestore-update.dylib.disabled`.
   TweakLoader never loads `.disabled` files, but LiveContainer's `signTweaks` does sign them,
   because it strips `.disabled` before checking for `.dylib`.
4. Activate it (`LCBSigning`, `+[LCBUpdater activatePendingUpdateInEnvironment:]`):
   - In the LiveContainer UI process, sign a fresh copy (new inode) with LiveContainer's signer:
     `+[LCUtils signFilesWithURLs:completionHandler:]` (source after Jan 2026), or
     `+[LCUtils signFilesWithZSignWithURLs:completionHandler:]` (3.8.x releases, ZSign). The
     user's 3.8.14 has only the ZSign one. Versions before 6aae2dd's follow-up looked only for the
     first, so they could never sign.
   - Check it with the same kernel test LiveContainer uses (`F_ADDFILESIGS_RETURN` + `F_CHECK_LV`).
   - Only if the kernel accepts it, `rename()` it over the `dladdr` path.
5. Inside a guest app the signer is not loaded, so the file waits. LiveContainer signs it before
   the next app launch. Every load of the old (still valid) dylib retries activation, so
   "code signature invalid" never happens after an update.

A first install cannot be automated by the dylib: iOS refuses to run any of its code until
LiveContainer has signed it (Sign button, or opening any app). Restores sign every unloadable
tweak in the staged Tweaks folders before the swap when the signer is available.

### 4.8 Names

The project was first called LCBackup. Format identifiers keep that name so older backups stay
readable: the manifest format `LCBackup`, the `LCBackupMeta/` folder and the `LCBackup-v1:`
password prefix. Everything else uses LiveContainerBackupRestore. On load the tool renames
`Documents/LCBackup` to `Documents/LiveContainerBackupRestore`, and an installed `LCBackup.dylib`
to `LiveContainerBackupRestore.dylib`. A loaded dylib can be renamed, and its signature stays
valid. Both old names are still excluded from backups, and an old-named dylib inside a restored
Tweaks folder is removed. New backups use the `.livecontainerbackup` extension; restore accepts
any file.

## 5. Risks and limits

- I cannot run it on the phone. Each build is tested by you, starting with a backup without
  keychain on a test container.
- Restore needs free space equal to the uncompressed backup. Backup to "On My iPhone" also
  needs space equal to the compressed size.
- Guest apps run only while LiveContainer is in the foreground, so a multi-GB backup needs
  the screen to stay on in LiveContainerBackupRestore's panel.
- A guest app whose own server ties the login to the device or keychain ACL may still ask
  you to sign in again.
- LiveContainer updates can rename keys or move folders. The manifest records the LC version,
  and restore warns on a mismatch.
