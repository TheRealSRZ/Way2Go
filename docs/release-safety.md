# Release safety

How Way2Go's downloads are built so that they are what they say they are, why antivirus tools
and SmartScreen may still warn about them, and how to check a download yourself.

## What every release does

Releases are built only by the [release workflow](../.github/workflows/release.yml) on GitHub
Actions, from a version tag, and land in a **draft** release that a maintainer reviews before
publishing.

**Build integrity**

- Every third-party GitHub Action is pinned to a full commit SHA (Dependabot proposes updates),
  so a moved tag cannot change what runs.
- Checkouts keep no Git credentials, the workflow grants no permissions by default, and each job
  gets only what it needs. Only the final job can write the draft release and sign the
  provenance.
- No build caches are used, so a release is built from the tagged source only.
- `SHA256SUMS.txt` lists the SHA-256 of every file, and GitHub's
  [artifact attestations](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations)
  sign build provenance for every file and for `SHA256SUMS.txt`: which repository, workflow and
  commit built it.

**Windows (portable zip, and an installer once releases are signed)**

- Unsigned releases have no installer: Windows warns about an unsigned one, and it can ask for
  administrator rights. What this page says about the installer counts from the first signed release,
  and for 0.3.0 and older.

- Plain compiled programs: no executable packers or compressors such as UPX (antivirus tools often
  flag packed files), no obfuscation, and no scripts. Way2Go runs no PowerShell, batch files or
  other scripts, neither in the app nor in the installer.
- Complete version information on `way2go.exe`, `way2go_bridge.dll` and the installer: product
  name, company, description, copyright and version, the same across all three. The release
  checks the product name and version before anything ships.
- The app folder may hold only `way2go.exe`, the six DLLs on the release workflow's list and Flutter's `data`
  folder. Build leftovers (debug symbols, import libraries, a library only Android needs) are removed, and
  anything else fails the build. The portable
  zip and the installer both ship exactly this folder.
- Way2Go's own files are built with ASLR, DEP and Control Flow Guard. The build checks that, and starts the
  finished app once: it must open its window, listen for devices and load no library from another folder.
- The Visual C++ runtime DLLs are Microsoft's redistributable copies, and the build checks that
  they carry a valid Microsoft signature.
- The installer (Inno Setup) names its publisher, shows the GPL licence, and has a normal
  uninstaller in Settings > Apps. Installing for all users needs administrator rights for Program
  Files and for the optional firewall rule; "Install for me only" needs none.
- The firewall rule is optional (a ticked box the user can untick), allows only `way2go.exe`, only
  inbound, only on **private** networks, and is removed on uninstall. The installer adds it
  through the Windows Firewall API from its own script, not by running `netsh` or PowerShell in
  the background: hidden command-line firewall changes are a pattern malware uses, and
  behaviour-based antivirus watches for them.
  Installs through WinGet add no rule, because nobody sees the box there
  ([distribution.md](distribution.md)).
- Way2Go itself never changes the firewall. It reads the rules that apply to it, through the same
  API, to explain on its home screen why other devices cannot send to the PC, and its button only
  opens Windows' own settings.
- Way2Go does not update itself: it never downloads or runs anything. If the user turns on update
  checks, it reads the newest version number from GitHub and can open the changelog in the browser.
- After setup, Way2Go starts as the signed-in user, never with administrator rights.

**Android (APKs)**

- Signed with Way2Go's own release key using APK Signature Scheme v2 and v3 (v3 allows rotating
  the key later). A tagged release fails if the key is missing or if an APK is signed with a
  debug key.
- The key is not available where the app is built. The build job signs with a throwaway debug key,
  and a separate job, which checks out no code and installs nothing, replaces that signature.
- The Gradle version that builds the app is checked against its published SHA-256.
- The build fails if an APK asks for any permission that is not on the reviewed list: local
  network access and the optional update check (`INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`,
  `CHANGE_WIFI_MULTICAST_STATE`, and `ACCESS_LOCAL_NETWORK`, which Android 17 and newer ask the user
  about), `CAMERA` (QR pairing, asked for when the scanner opens),
  `FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_CONNECTED_DEVICE` with `WAKE_LOCK` (transfers keep
  running with the screen off, only while a transfer is active), `POST_NOTIFICATIONS`
  (progress and incoming files) and `HIDE_OVERLAY_WINDOWS` (keeps other apps from drawing over Way2Go; granted
  without asking). Way2Go asks for none of the permissions Play Protect treats as
  high-risk (SMS, accessibility, notification access).
- The only components other apps can start are the launcher activity. The background-transfer
  service is not exported.
- No backups or device-to-device copies of app data (it holds the device's identity keys).
- It targets the current Android version (API 37, [below](#what-targeting-android-17-means)), and the APK carries no opaque data: Google's
  encrypted dependency report, meant only for Google Play, is turned off.

### What targeting Android 17 means

Android turns on stricter rules for apps that target a newer version. This is each one that could
concern Way2Go, checked in December 2026 against Google's lists for
[Android 17](https://developer.android.com/about/versions/17/behavior-changes-17) and
[Android 16](https://developer.android.com/about/versions/16/behavior-changes-16):

| Change | Way2Go |
| --- | --- |
| Local network permission | Declared, and asked for after the first-start guide ([networking.md](networking.md#android-17-the-local-network-permission)) |
| Native libraries loaded by path must be read-only | Nothing to do. Android unpacks Way2Go's libraries at install time, where the app cannot write (`useLegacyPackaging`), and they are loaded by name. Flutter 3.50 uses Android's own loader on 17 |
| Large screens: orientation, aspect ratio and resizing limits are ignored, with no way out | Way2Go sets none. The layouts are tested from 360 to 1280 wide |
| Background activity launches, now also through `IntentSender` | Notifications hold immutable, explicit intents for Way2Go's own activity, which start only on the user's tap. The app grants no background start mode and opens other apps only from its own screen |
| Foreground service type `connectedDevice` | Still allowed through `CHANGE_WIFI_MULTICAST_STATE` in the manifest. `ACCESS_LOCAL_NETWORK` is not one of the permissions that count |
| Background audio | Way2Go plays none; notification sounds are Android's |
| Certificate Transparency and Encrypted Client Hello by default | They apply to Android's own TLS. Transfers use the TLS in the Rust core, and the optional update check the one in Dart |
| New `MessageQueue`, and `static final` fields that cannot be changed | Way2Go's code uses no reflection on Android's classes |
| Passwords typed on a hardware keyboard are hidden | Flutter draws the PIN field itself. At worst it still shows the last digit for a moment, as before |
| Widgets, SMS codes, contacts, Bluetooth, NPU, content capture, WebView | Not used |
| 16: edge to edge, predictive back | Flutter handles both |
| 16: elegant font height, fixed-rate timers, MediaStore version, health permissions, Mali calls | Not used |

## Why an unsigned build may still be flagged

Until Way2Go is code-signed (see below), Windows treats each new release as a file it has never
seen:

- **SmartScreen** shows "Windows protected your PC" for unsigned downloads until enough people
  have run that exact file. Every new version starts again from zero. Choose **More info**, then
  **Run anyway**.
- **Smart App Control** (Windows 11, off on most PCs) can block unsigned programs that have no
  reputation, with no "Run anyway".
- **Antivirus engines**, including Microsoft Defender, sometimes flag new, rare files by
  machine-learning heuristics. A file transfer app that listens on the network and is new and
  unsigned looks, to a model, like many unwanted programs. These are false positives, but users
  cannot tell that from the warning.

On Android, **Play Protect** asks to scan apps it has not seen, which is normal for an app not
installed from Google Play. Google's developer verification rules for apps installed from
outside Google Play are coming in 2027 worldwide (from September 2026 in Brazil, Indonesia,
Singapore and Thailand).

**The real fix for Windows is code signing.** Signed files show the publisher's name, and
SmartScreen reputation then builds up for the signing certificate and carries over to new
releases, instead of starting from zero each time. Way2Go plans to use the free
[SignPath Foundation](https://signpath.org/) programme for open-source projects, and the release
workflow is ready for it (see [code-signing.md](code-signing.md)). The maintainer has chosen to
set it up once the app is ready for a wider audience. Until then, expect warnings for every
release, and check downloads as below.

## How to check a download

1. Download `SHA256SUMS.txt` from the same release, and compare it with your file:

   - Windows (PowerShell): `Get-FileHash .\Way2Go-windows-x64-portable.zip -Algorithm SHA256`
   - Linux: `sha256sum -c SHA256SUMS.txt --ignore-missing`
   - macOS: `shasum -a 256 Way2Go-windows-x64-portable.zip`

   The hash must match the line for your file exactly.

2. Check that GitHub Actions built the file from this repository, with the
   [GitHub CLI](https://cli.github.com/):

   ```
   gh attestation verify Way2Go-windows-x64-portable.zip --repo TheRealSRZ/Way2Go \
     --signer-workflow TheRealSRZ/Way2Go/.github/workflows/release.yml
   ```

   It prints the workflow, commit and tag that produced the file. Any change to the file makes
   this fail.

3. Android: once Way2Go is installed, Android refuses any update signed with a different key.
   To see an APK's signing certificate, run
   `apksigner verify --print-certs Way2Go-android-arm64.apk` (from the Android SDK) and compare
   it with the certificate printed in the release workflow's public log.

If a check fails, do not install the file, and please
[open an issue](https://github.com/TheRealSRZ/Way2Go/issues).

## Where the secrets belong

As of December 2026 they are still repository secrets, which every workflow run of a branch can read (W2G-45 in the
[threat model](threat-model.md#5-findings-and-their-status)). The workflows work with those, and are ready for a
safer place: two GitHub environments (**Settings > Environments**). A secret in an environment counts before
one of the same name in the repository, so they can be moved one at a time.

| Environment | Deployment branches and tags | Secrets | Used by |
| --- | --- | --- | --- |
| `release` | Tag `v*` | `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` | "Sign and check the APKs" in `release.yml`, for tags only |
| `website` | Branch `main` | `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` | "Publish to way2go.fyi" in `website-deploy.yml` |

GitHub does not show a secret again, so moving one means entering it again from its original. Delete the old
copy under **Settings > Secrets and variables > Actions** only after a run with the new one has worked: for
`website` that is the next website update, for `release` the next version tag. Then update this section and
W2G-45.

## Maintainer checklist for each release

Before publishing the draft release:

1. **Read the workflow log.** The Windows job lists every file in the app folder with its size
   and SHA-256; the Android job lists each APK's permissions and signing scheme. Look for anything
   new or unexpected.
2. **VirusTotal.** Upload `Way2Go-windows-x64-portable.zip`, both APKs and, if there is one, the installer
   to <https://www.virustotal.com/> (or look them up by SHA-256). A few detections by small
   engines are common for new unsigned files; detections by Microsoft, or by several major
   engines, need attention before announcing.
3. **Microsoft.** Submit `way2go.exe` and `way2go_bridge.dll` through the
   Microsoft Security Intelligence portal, <https://www.microsoft.com/wdsi/filesubmission>,
   choosing **Software developer** and **Incorrectly detected as malware/malicious** if Defender
   flags them (or to let Defender know a new release is coming). Do the same for any other
   vendor that flags a file, through its own false-positive form; VirusTotal shows which vendors
   did.
4. **Windows test.** On a clean Windows 11 PC with Defender on, download the zip from
   the draft release through a browser (so it carries the downloaded-from-internet mark), unzip it,
   run it and receive a file. Do the same with the installer if there is one, and uninstall. Note what SmartScreen says.
5. **Android test.** On a phone that has never had Way2Go, with Play Protect on, install the APK
   from the browser. Note whether Play Protect asks to scan it or warns; if it calls the app
   harmful, file a Play Protect appeal (see Google's
   [developer guidance for Play Protect warnings](https://developers.google.com/android/play-protect/warning-dev-guidance)).
   Then send and receive with the screen off to check that background transfers keep running.
6. **Release notes and keys.** Check that the Windows note matches the signing state, and that
   the Android signing certificate in the log is the usual one.
7. **Publish** the draft, and only then announce the release.
8. **WinGet.** Send the new version by hand: [distribution.md](distribution.md).

Once a year, or when Google's developer verification for apps outside Google Play applies to
Way2Go's users, check that the package name `fyi.way2go.app` and its signing key are registered
in the Android Developer Console, so phones keep installing Way2Go without extra steps.
