# LiveContainer Backup & Restore (LCBackup)

Full backup and restore for [LiveContainer](https://github.com/LiveContainer/LiveContainer), as a single tweak dylib (`LCBackup.dylib`).

If your certificate gets revoked or a SideStore refresh is missed, LiveContainer stops opening, and a reinstall used to mean setting up every app again. With LCBackup you keep a backup file in iCloud Drive. After reinstalling LiveContainer you restore it, and all apps, their data, logins, tweaks and settings come back.

No new IPA is needed. You copy `LCBackup.dylib` into LiveContainer's **Tweaks** tab, and your current install with all its apps stays as it is.

## Features

- **One file for everything.** The backup contains every app in LiveContainer (private and app-group apps), all their data containers, app-group data, the Tweaks folder (global and per-app folders), the built-in SideStore data and LiveContainer's settings.
- **Logins included.** Keychain items of all guest apps are included, so apps stay signed in after a restore. They are moved to the new Apple ID's keychain if that changed.
- **Encrypted.** Every backup is protected with your password (Apple Encrypted Archive: scrypt, AES-256-CTR with HMAC-SHA256, LZFSE compression).
- **Small by default.** Caches are left out by default (see [Caches](#caches)).
- **Safe restore.**
  - The backup is unpacked completely before anything is replaced.
  - The swap takes milliseconds and is logged in a journal. If it gets interrupted, the next launch undoes it.
  - The certificate of the new install is never overwritten.
- **Works across Apple IDs.** Apps and tweaks are re-signed by LiveContainer the first time you open them.
- **Opens three ways.**
  - Three-finger long press (1 second) anywhere.
  - A floating button inside LiveContainer.
  - A floating button inside apps (optional).
- **One-tap updates.** The panel checks GitHub for a newer release and installs it. The download is verified against the release's SHA-256 before it replaces the installed dylib.
- **Readable without LCBackup.** A Mac can open a backup with Apple's `aea` and `aa` tools (see [Opening a backup on a Mac](#opening-a-backup-on-a-mac)).

## Before you need it: the cheapest fix

iOS keeps an app's data when you install the same app over it, even when the installed copy has expired. SideStore names LiveContainer `com.kdt.livecontainer.<TEAM ID>`, so with the same Apple ID the reinstall has the same name. If LiveContainer stops opening, first try installing LiveContainer+SideStore again with iLoader using the **same Apple ID**, **without deleting the old app first**. Everything should still be there.

You need the backup when the old app was deleted, when you sign with a different Apple ID, or when you move to another iPhone.

## Install (current LiveContainer, nothing reinstalled)

1. Download `LCBackup.dylib` from [Releases](https://github.com/caliboycoder/LiveContainer-Backup-Restore/releases/latest) to the Files app. Keep a copy in iCloud Drive next to your backups; you need it for restoring.
2. In LiveContainer, open the **Tweaks** tab (top level, not inside a folder), tap **+** → **Import Tweak**, and choose `LCBackup.dylib`. Files at the top level of Tweaks are global tweaks and load into every app.
3. Tap the **Sign** button (signature icon, top right of the Tweaks tab) and wait until it finishes. Importing changes the file (LiveContainer adds an rpath), so the downloaded signature is no longer valid. iOS only loads the dylib after LiveContainer has signed it with your certificate. Opening any app in LiveContainer also signs it, because LiveContainer signs global tweaks before it launches an app.

Now open any app in LiveContainer the normal way (not in a multitask window) and do a three-finger long press for 1 second. The LCBackup panel opens.

### Recommended: run LCBackup inside LiveContainer itself

First make sure the dylib is signed (step 3 above). With this option LiveContainer loads the dylib at startup, before it would sign anything. In LiveContainer go to **Settings**, scroll to the bottom, and tap the version text 5 times to show the developer options. Turn on **Load Tweaks to LiveContainer Itself**, then close LiveContainer from the app switcher and open it again. A floating LCBackup button appears in LiveContainer's own screen.

Backups and restores are cleanest from there, because no app is running while its data is copied or replaced. It is also the only way to restore on a fresh install that has no apps yet.

## Updating LCBackup

Open the panel and scroll to **Updates**. LCBackup checks GitHub when you open the panel (at most every 12 hours), and **Check for Updates** checks right away. If a newer version exists, tap **Install Update**.

- **Inside LiveContainer itself:** the update is signed with LiveContainer's certificate right away. Close LiveContainer in the app switcher and open it again.
- **Inside an app:** the new file becomes active the next time you open an app from LiveContainer, which signs it first. If LiveContainer itself then shows "Failed to load tweaks", tap **Sign** in the Tweaks tab and reopen LiveContainer.

The first version (December 11, 2026) has no updater, so replace it once by hand: delete the old `LCBackup.dylib` in the Tweaks tab, import the new one, tap **Sign**, and restart LiveContainer.

## Make a backup

1. Open LCBackup (floating button or three-finger long press).
2. Tap **Save to** and choose a folder **outside** LiveContainer, for example iCloud Drive → LCBackup. LiveContainer's own folder is deleted together with LiveContainer, so LCBackup refuses it.
3. Tap **Back Up Now**, then choose a password (at least 8 characters).
4. Keep LiveContainer open with the screen on until it finishes. iOS pauses LiveContainer in the background.

The file is named `LiveContainer-YYYY-MM-DD-HHMM.lcbackup`. Make a new backup after installing or setting up apps you care about.

**Keep the password.** Without it the backup cannot be opened, and nobody can recover it.

## Restore on a fresh LiveContainer

1. Install LiveContainer+SideStore with iLoader as usual. In LiveContainer Settings, set up JIT-less mode / import the certificate from SideStore, as you would for a new install.
2. Tweaks tab:
   - **+** → **Import Tweak** → `LCBackup.dylib`.
   - **+** → **New folder**, any name (for example `keep`). LiveContainer skips the Tweaks folder when it holds only one item, so the folder is required.
   - Tap **Sign**.
3. Settings → tap the version text 5 times → turn on **Load Tweaks to LiveContainer Itself**.
4. Close LiveContainer in the app switcher and open it again. The floating LCBackup button appears.
5. Tap it → **Restore from Backup…**, pick the `.lcbackup` file, and enter the password.
6. Check the summary and tap **Restore**. Choose **Restore Including SideStore Data** only if you want the old built-in SideStore state back. Normally the fresh SideStore setup is the one you want to keep.
7. LiveContainer closes by itself when done. Open it again. LCBackup shows a summary, and all apps are back.
8. Open the Tweaks tab and tap **Sign** once. Restored tweaks were signed with the old certificate. Apps re-sign their own tweaks when launched, but LiveContainer itself loads global tweaks without signing them first.

If the backup came from another Apple ID, each app and tweak is re-signed the first time you open it. If an app still does not open, long-press it, open its settings and tap **Force Sign**.

You can turn **Load Tweaks to LiveContainer Itself** off again afterwards.

## Restoring on another iPhone

This works, for example backing up on an iPhone 15 Pro and restoring on an iPhone 13. App bundles inside LiveContainer are ordinary decrypted arm64 apps and do not depend on the iPhone model.

- **Signing:** apps inside LiveContainer are not refreshed by SideStore one by one. Only LiveContainer (and SideStore) need the 7-day refresh. LiveContainer signs its apps with its own certificate and re-signs an app automatically when its signature does not fit the current certificate. On the new phone, each app is therefore re-signed the first time you open it, which takes a few seconds per app. You don't need to do anything, and the old phone's signatures don't matter. If an app still does not open, use **Force Sign** in its settings.
- **Each phone refreshes itself:** each phone has its own LiveContainer and SideStore, and each has to be refreshed every 7 days.
- **Same Apple ID on two phones:** this works, but a free Apple ID has limits on certificates and registered devices. When SideStore or iLoader sets up the second phone, it can create a new certificate and revoke the old one, and the first phone then needs a refresh before its apps open again. A separate Apple ID per phone avoids that, and LCBackup moves the logins to the other Apple ID's keychain automatically.
- **iOS version:** the other iPhone must run an iOS version that every app supports (each app's minimum iOS).
- **Logins:** most logins move over. Some apps tie a session to the device (Secure Enclave keys, device checks, a different identifier for vendor) and ask you to sign in again on the new phone.
- **Sharing with other people:** a backup with **Include logins** contains your accounts and session tokens, and your app data. Never give it to someone else. For a backup you want to share, turn **Include logins** off. Only share apps you are allowed to share.

## What is in a backup

| Included | Location in LiveContainer |
|---|---|
| App bundles and their per-app LiveContainer settings | `Documents/Applications/*.app` |
| App data (all containers of every app) | `Documents/Data/Application/<id>` |
| App-group data of guest apps | app group `LiveContainer/Data/AppGroup` or `Documents/Data/AppGroup` |
| Apps and data moved to the app group | app group `LiveContainer/Applications`, `LiveContainer/Data` |
| Tweaks (global and per-app folders) | `Documents/Tweaks`, app group `LiveContainer/Tweaks` |
| Built-in SideStore data | `Documents/SideStore` |
| Other files you put in LiveContainer's Documents | `Documents/…` |
| LiveContainer settings (`LC…` keys) | LiveContainer preferences, app-group preferences |
| Logins (keychain) of guest apps | access groups `<TEAM ID>.com.kdt.livecontainer.shared[.N]` |

| Never included | Why |
|---|---|
| Certificate, certificate password, signing state | The new install has its own valid certificate |
| Per-launch state (selected app, launch requests, locks) | Meaningless after a restore |
| Each app's `tmp` link | LiveContainer recreates it on every launch |
| `Documents/LCBackup` (LCBackup's own folder) | Settings, log and work files of this tool |
| Caches (unless you turn them on) | See below |

### Caches

Caches are temporary files apps create and re-create by themselves: thumbnails, image and video previews, downloaded web content, feed pages. iOS itself deletes them when storage runs low, and apps handle that. Caches are often the largest part of an app's data. In Google Photos, for example, thumbnails alone can take several GB.

LCBackup leaves them out by default. Backups are smaller and faster, and you lose nothing: after a restore, apps fill the cache folders again while you use them. The panel shows how much is left out. Turn on **Include caches** only if an app you use keeps something important in its cache folder (rare), or if you want an exact copy.

## Security

- The whole backup is encrypted with your password. File names, app list, data, settings and logins are all inside the encrypted part. Nothing about the content is readable without the password.
- Logins are read and written in memory only and stored only inside the encrypted archive.
- The password is never stored by LCBackup. iOS password managers can save it if you let them.
- A wrong password is detected before anything is unpacked.
- On restore, only entries under `Documents/` and `LiveContainer/` are accepted. Anything else in an archive is skipped, and a path with `..` stops the restore before anything is changed.
- Items protected by Face ID / passcode, and Secure Enclave keys, cannot be exported by any app. The backup summary shows how many were skipped. Apps that used them ask you to sign in again.

## Limits

- Guest apps run only while LiveContainer is in the foreground, so keep the screen on during large backups and restores.
- A restore needs free space for the whole unpacked backup, plus about 256 MB.
- Backup and restore do not work inside a multitask window, because that process does not have LiveContainer's files.
- When LCBackup runs inside an app (not LiveContainer itself), that app's own data is copied while it is running, and a restore replaces it while it is open. LCBackup closes LiveContainer right after the swap. LiveContainer itself is still the safer place.
- If you used containers on external storage (bookmarked folders), add them again after a restore.

## Troubleshooting

- **"Failed to load tweaks … LCBackup.dylib … code signature invalid".** LiveContainer has not signed the dylib yet. Open the Tweaks tab and tap **Sign** (signature icon, top right). If that icon is missing, LiveContainer has no certificate yet; import it in Settings first. Alternatively, open any app in LiveContainer once. Then close LiveContainer in the app switcher and open it again. After you replace the dylib with a new version, sign again.
- **Three-finger press does nothing.** Check that `LCBackup.dylib` is at the top level of the Tweaks tab, is not disabled, and was signed (Sign button). Open the app normally, not in a multitask window.
- **No floating button in LiveContainer after a fresh install.** The Tweaks tab needs a second item (create a folder). Check that "Load Tweaks to LiveContainer Itself" is on and that the dylib is signed, then fully close and reopen LiveContainer.
- **"Only one app's logins were readable from here."** Make the backup from LiveContainer itself instead (see above).
- **An app crashes or asks to reinstall after a restore.** Long-press it → settings → **Force Sign**.
- **Update says "No release with update information was found".** Only releases from version 2 on carry `release-meta.json`. Install the latest release by hand once.
- **Log.** The panel has **Share log**. The log is also in Files → On My iPhone → LiveContainer → LCBackup → `log.txt`.

## Opening a backup on a Mac

```sh
aea decrypt -i LiveContainer-2026-12-11-2130.lcbackup -o backup.aar -password-value 'LCBackup-v1:YOUR PASSWORD'
aa extract -i backup.aar -d backup
```

LCBackup prefixes the password with `LCBackup-v1:` internally, because Apple Encrypted Archive requires at least 20 bytes. `LCBackupMeta/` holds `manifest.plist`, `settings.plist` and `keychain.plist`.

## Building

```sh
make                                   # needs Xcode (xcrun --sdk iphoneos)
make SDK=/path/to/iPhoneOS.sdk         # or an explicit SDK
make test                              # macOS tests of the backup/restore core
```

GitHub Actions builds every push. Every push to `main` (except docs-only changes) publishes a release with `LCBackup.dylib` and `release-meta.json`, which the in-app updater reads. Design notes and the LiveContainer internals it relies on are in [docs/DESIGN.md](docs/DESIGN.md).

## License

MIT. LCBackup contains no LiveContainer code. It uses LiveContainer's runtime interfaces (environment variables, Objective-C class methods and folder layout), which are described in docs/DESIGN.md.
