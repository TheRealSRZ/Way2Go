# Sources

The standards, research, documentation, software and other resources used to make Way2Go, in APA 7 style,
with what each one was used for. Links were checked on 25 December 2026, and
those added for 0.4.0 on 26 December 2026 and for 0.6.0 on 28 December 2026.
Those for the security review of 0.6.0 were found through a web search on 30 December 2026.

**What this list covers.** It was put together from this repository, its pull requests and the project's
plan and notes. Pages that were read during development but never written down cannot be recovered, so
they are missing.

- **†** The project's records name the topic or the code uses the feature, but do not say which page was
  read. The link is the official reference for it.
- **◇** This address could not be opened by the automated check, so please open it yourself. It is the
  publisher's own address.

**How links were checked.** Web pages were opened, or read from a saved copy, and their titles
compared. For GitHub, the repository, file or version tag was checked; for crates.io, pub.dev and npm, the
exact version was looked up in the registry. "n.d." means the page shows no date. A date on a documentation
page is its last update, so it can be later than when Way2Go used it.

**Indirect software.** The libraries below bring in others, too many to list here. The complete lists with
exact versions are [Cargo.lock](Cargo.lock), [app/pubspec.lock](app/pubspec.lock) and
[website/package-lock.json](website/package-lock.json).

## 1. Security standards and research

Used to design the encryption, device identity and verification code. The design itself is in [docs/crypto.md](docs/crypto.md) and [docs/threat-model.md](docs/threat-model.md).

- Bluetooth SIG. (n.d.). *Bluetooth core specification* (Version 5.4), Vol. 2, Part H: *Security specification*. Retrieved December 25, 2026, from <https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/Core-54/out/en/br-edr-controller/security-specification.html> †<br>
  **Used for:** Secure Simple Pairing's numeric comparison (section 7.2.1), another example of comparing a code on two screens. The docs do not say which version was read. This page opens, but section 7.2.1 itself could not be re-read.

- Boucher, N., & Anderson, R. (2023). Trojan source: Invisible vulnerabilities. In *32nd USENIX Security Symposium (USENIX Security 23)* (pp. 6507–6524). USENIX Association. <https://www.usenix.org/conference/usenixsecurity23/presentation/boucher> †<br>
  **Used for:** Removing hidden text-direction characters from device and file names. The code cites this attack by its number, CVE-2021-42574; the authors' site, <https://trojansource.codes/>, links the two.

- Crockford, D. (2019, March 4). *Base 32*. <https://www.crockford.com/base32.html><br>
  **Used for:** The letters and numbers in the verification code. It leaves out I, L, O and U, so codes are easy to read aloud.

- GitHub. (2026, December 10). *css-what: Deeply nested selectors overflow the parser call stack (GHSA-2xp8-p559-r942)*. GitHub Advisory Database. <https://github.com/advisories/GHSA-2xp8-p559-r942> ◇<br>
  **Used for:** The same `css-what` update (PR 17).

- GitHub. (2026, December 2). *css-what accepts and re-emits raw CSS structural delimiters in selectors (GHSA-4x64-245j-54h4)*. GitHub Advisory Database. <https://github.com/advisories/GHSA-4x64-245j-54h4><br>
  **Used for:** Updating the website's `css-what` package to 8.1.0 (PR 17).

- GitHub. (2026, December 3). *css-what: Serializing deeply nested selector ASTs exhausts the call stack (GHSA-9j36-46c5-8qff)*. GitHub Advisory Database. <https://github.com/advisories/GHSA-9j36-46c5-8qff><br>
  **Used for:** The same `css-what` update (PR 17).

- Grover, L. K. (1996). *A fast quantum mechanical algorithm for database search* (arXiv:quant-ph/9605043). arXiv. <https://arxiv.org/abs/quant-ph/9605043> †<br>
  **Used for:** The reason only 256-bit encryption keys are allowed. The docs name the algorithm without citing the paper.

- Josefsson, S., & Liusvaara, I. (2017, January). *Edwards-curve digital signature algorithm (EdDSA)* (RFC 8032). RFC Editor. <https://www.rfc-editor.org/rfc/rfc8032><br>
  **Used for:** Ed25519, the classical half of each device's identity, and the signature on discovery messages.

- Kwiatkowski, K., Kampanakis, P., Westerbaan, B. E., & Stebila, D. (2026, August). *Post-quantum traditional (PQ/T) hybrid key agreement mechanisms for TLS 1.3* (RFC 10024). RFC Editor. <https://www.rfc-editor.org/rfc/rfc10024><br>
  **Used for:** X25519MLKEM768, the only key exchange Way2Go allows. It protects recorded traffic from future quantum computers.

- National Institute of Standards and Technology. (2015). *Secure hash standard (SHS)* (FIPS 180-4). <https://doi.org/10.6028/NIST.FIPS.180-4><br>
  **Used for:** SHA-256, for file checks, device fingerprints and the verification code.

- National Institute of Standards and Technology. (2024). *Module-lattice-based digital signature standard* (FIPS 204). <https://doi.org/10.6028/NIST.FIPS.204><br>
  **Used for:** ML-DSA-65, the post-quantum half of each device's identity, and its 32-byte seed format.

- National Institute of Standards and Technology. (2024). *Module-lattice-based key-encapsulation mechanism standard* (FIPS 203). <https://doi.org/10.6028/NIST.FIPS.203><br>
  **Used for:** ML-KEM-768, the post-quantum half of the key exchange.

- Pasini, S., & Vaudenay, S. (2006). SAS-based authenticated key agreement. In M. Yung, Y. Dodis, A. Kiayias, & T. Malkin (Eds.), *Public key cryptography – PKC 2006* (Lecture Notes in Computer Science, Vol. 3958, pp. 395–409). Springer. <https://www.iacr.org/archive/pkc2006/39580401/39580401.pdf><br>
  **Used for:** The security bound behind the 60-bit code: about a 2^-60 chance per attempt.

- Rescorla, E. (2018, August). *The Transport Layer Security (TLS) protocol version 1.3* (RFC 8446). RFC Editor. <https://www.rfc-editor.org/rfc/rfc8446><br>
  **Used for:** The secure connection for every transfer, and the exporter value both devices sign to rule out someone in the middle. In July 2026 it was replaced by RFC 9846 (<https://www.rfc-editor.org/rfc/rfc9846>); Way2Go's docs still cite RFC 8446.

- RustSec. (2026, February 5). *RUSTSEC-2026-0009: Denial of service via stack exhaustion*. <https://rustsec.org/advisories/RUSTSEC-2026-0009.html><br>
  **Used for:** Updating the `time` library to a fixed version (PR 14).

- Unicode Consortium. (n.d.). *Unicode normalization forms (Unicode Standard Annex #15)*. Retrieved December 25, 2026, from <https://www.unicode.org/reports/tr15/> † ◇<br>
  **Used for:** Treating differently encoded versions of the same file name as one name (NFKC).

- Unicode Consortium. (n.d.). *Unicode security mechanisms (Unicode Technical Standard #39)*. Retrieved December 25, 2026, from <https://www.unicode.org/reports/tr39/> † ◇<br>
  **Used for:** Its list of look-alike characters, used to warn when an unknown device copies a trusted device's name.

- van Oorschot, P. C., & Wiener, M. J. (1999). Parallel collision search with cryptanalytic applications. *Journal of Cryptology*, *12*, 1–28. <https://doi.org/10.1007/PL00003816><br>
  **Used for:** Showing that the v0.1 code could be attacked cheaply, which is why v0.2 replaced it (finding W2G-01).

- Vaudenay, S. (2005). Secure communications over insecure channels based on short authenticated strings. In V. Shoup (Ed.), *Advances in cryptology – CRYPTO 2005* (Lecture Notes in Computer Science, Vol. 3621, pp. 309–326). Springer. <https://doi.org/10.1007/11535218_19><br>
  **Used for:** The basis of the v0.2 verification code: why both devices need fresh random values, and why one must commit first.

- Whited, S. (2022, July). *Channel bindings for TLS 1.3* (RFC 9266). RFC Editor. <https://www.rfc-editor.org/rfc/rfc9266><br>
  **Used for:** The model for tying a device's identity to one TLS connection.

- Zimmermann, P., Johnston, A. (Ed.), & Callas, J. (2011, April). *ZRTP: Media path key agreement for unicast secure RTP* (RFC 6189). RFC Editor. <https://www.rfc-editor.org/rfc/rfc6189><br>
  **Used for:** An example of committing to a value before revealing it, which the v0.2 verification code also does.

- Foudil, E., & Shafranovich, Y. (2022, April). *A file format to aid in security vulnerability disclosure* (RFC 9116). RFC Editor. <https://www.rfc-editor.org/rfc/rfc9116><br>
  **Used for:** The website's [`security.txt`](https://way2go.fyi/.well-known/security.txt).

- GitLab. (n.d.). *CVE-2026-102554* (Guava). GitLab Advisory Database. Retrieved December 30, 2026, from <https://advisories.gitlab.com/maven/com.google.guava/guava/CVE-2026-102554/><br>
  **Used for:** Raising Guava, which CameraX brings into the Android app, to 33.8.0. Way2Go does not use the affected code.

- Hodges, J., Jackson, C., & Barth, A. (2012, November). *HTTP Strict Transport Security (HSTS)* (RFC 6797). RFC Editor. <https://www.rfc-editor.org/rfc/rfc6797> †<br>
  **Used for:** Telling browsers to use only https for the website.

## 2. Networking

Used for finding devices and moving files. See [docs/networking.md](docs/networking.md) and [docs/protocol.md](docs/protocol.md).

- Carpenter, B., Cheshire, S., & Hinden, R. (2013, February). *Representing IPv6 zone identifiers in address literals and uniform resource identifiers* (RFC 6874). RFC Editor. <https://www.rfc-editor.org/rfc/rfc6874><br>
  **Used for:** The IPv6 study, which decided to stay with IPv4. It was replaced by RFC 9844 (<https://www.rfc-editor.org/rfc/rfc9844>) in August 2025.

- Costello, A. (2003, March). *Punycode: A bootstring encoding of Unicode for internationalized domain names in applications (IDNA)* (RFC 3492). RFC Editor. <https://www.rfc-editor.org/rfc/rfc3492><br>
  **Used for:** Showing the real name of a site in a received link, so that look-alike letters are visible. Its examples are in the tests.

- Fielding, R. (Ed.), Nottingham, M. (Ed.), & Reschke, J. (Ed.). (2022, June). *HTTP semantics* (RFC 9110). RFC Editor. <https://www.rfc-editor.org/rfc/rfc9110><br>
  **Used for:** Downloads in a browser that carry on where they stopped (range requests).

- LocalSend. (n.d.). *LocalSend protocol* [Computer software]. GitHub. Retrieved December 25, 2026, from <https://github.com/localsend/protocol><br>
  **Used for:** Studying a proven design for local file sharing before planning Way2Go. Way2Go has its own protocol, port and code, and does not connect to LocalSend.

- Mozilla. (2026, September 28). *Sec-Fetch-Dest header*. MDN Web Docs. <https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Sec-Fetch-Dest><br>
  **Used for:** Refusing the link of a browser share when another website opens it in a frame.

- PKWARE. (2026, November 6). *APPNOTE.TXT: .ZIP file format specification* (Version 6.3.11). <https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT><br>
  **Used for:** Writing the ZIP for downloading everything at once. The code was written after version 6.3.10.

- Reschke, J. (2011, June). *Use of the Content-Disposition header field in the Hypertext Transfer Protocol (HTTP)* (RFC 6266). RFC Editor. <https://www.rfc-editor.org/rfc/rfc6266><br>
  **Used for:** The file names of downloads in a browser.

- Reschke, J. (2017, September). *Indicating character encoding and language for HTTP header field parameters* (RFC 8187). RFC Editor. <https://www.rfc-editor.org/rfc/rfc8187><br>
  **Used for:** File names with Malay, Chinese and other letters in browser downloads.

- Retana, A., White, R., Fuller, V., & McPherson, D. (2000, December). *Using 31-bit prefixes on IPv4 point-to-point links* (RFC 3021). RFC Editor. <https://www.rfc-editor.org/rfc/rfc3021><br>
  **Used for:** Scanning the right address on very small (/31) networks.

## 3. Android documentation

- Android Developers. (2026, December 11). *Version your app*. Google. <https://developer.android.com/studio/publish/versioning><br>
  **Used for:** Version codes. The app template links to this page.

- Android Developers. (2026, December 15). *Back up user data with Auto Backup*. Google. <https://developer.android.com/identity/data/autobackup> †<br>
  **Used for:** Keeping identity keys, settings and history out of backups.

- Android Developers. (2026, December 15). *Sign your app*. Google. <https://developer.android.com/studio/publish/app-signing> †<br>
  **Used for:** Signing the APKs with Way2Go's own key.

- Android Developers. (2026, December 17). *WifiManager.MulticastLock*. Google. <https://developer.android.com/reference/android/net/wifi/WifiManager.MulticastLock> †<br>
  **Used for:** Receiving discovery messages on phones, which Android otherwise drops.

- Android Developers. (2026, December 17). *CancellationSignal*. Google. <https://developer.android.com/reference/android/os/CancellationSignal> †<br>
  **Used for:** Giving up on another app that does not answer when asked for the date of a file.

- Android Developers. (2026, December 17). *DocumentsContract.Document*. Google. <https://developer.android.com/reference/android/provider/DocumentsContract.Document> †<br>
  **Used for:** The date of files that are picked or shared from other apps.

- Android Developers. (2026, December 17). *MediaStore.MediaColumns*. Google. <https://developer.android.com/reference/android/provider/MediaStore.MediaColumns> †<br>
  **Used for:** The same dates for photos and videos from the gallery.

- Android Developers. (2026, December 21). *CameraX overview*. Google. <https://developer.android.com/media/camera/camerax> †<br>
  **Used for:** The QR code scanner's camera.

- Android Developers. (2026, December 21). *Enable app optimization with R8*. Google. <https://developer.android.com/topic/performance/app-optimization/enable-app-optimization> †<br>
  **Used for:** Smaller release builds.

- Android Developers. (2026, December 23). *Android Keystore system*. Google. <https://developer.android.com/privacy-and-security/keystore> †<br>
  **Used for:** Protecting the device's identity keys and PIN.

- Android Developers. (2026, December 23). *Per-app language preferences*. Google. <https://developer.android.com/guide/topics/resources/app-languages> †<br>
  **Used for:** The language setting for English, Bahasa Melayu and Mandarin.

- Android Developers. (2026, December 24). *Behavior changes: Apps targeting Android 17 or higher*. Google. <https://developer.android.com/about/versions/17/behavior-changes-17> †<br>
  **Used for:** What changes for Way2Go when it targets Android 17 (API level 37), which it does from 0.4.0.

- Android Developers. (2026, December 24). *Create and manage notification channels*. Google. <https://developer.android.com/develop/ui/compose/notifications/channels> †<br>
  **Used for:** The 0.3.2 fix that makes transfer notifications pop up.

- Android Developers. (2026, December 24). *Foreground service timeouts*. Google. <https://developer.android.com/develop/background-work/services/fgs/timeout> †<br>
  **Used for:** The planned choice between background methods, because `dataSync` services have a daily time limit.

- Android Developers. (2026, December 24). *Foreground service types*. Google. <https://developer.android.com/develop/background-work/services/fgs/service-types> †<br>
  **Used for:** Keeping transfers running with the screen off (`connectedDevice` type).

- Android Developers. (2026, December 24). *Receive data from other apps*. Google. <https://developer.android.com/develop/ui/compose/sharing/receive> †<br>
  **Used for:** "Share to Way2Go" from other apps.

- Android Developers. (2026, December 4). *Local network permission*. Google. <https://developer.android.com/privacy-and-security/local-network-permission> †<br>
  **Used for:** Android 17's `ACCESS_LOCAL_NETWORK` permission: asking for it, and explaining what is missing without it.

- Android Developers. (2026, December 9). *Copy and paste*. Google. <https://developer.android.com/develop/ui/compose/touch-input/copy-and-paste><br>
  **Used for:** Marking copied text as sensitive, so that Android does not show it.

- Android Developers. (2026, March 5). *AAPT2*. Google. <https://developer.android.com/tools/aapt2> †<br>
  **Used for:** Checking each APK's permissions and version code before release.

- Android Developers. (2026, March 5). *apksigner*. Google. <https://developer.android.com/tools/apksigner> †<br>
  **Used for:** Signing the APKs and checking the signatures in the release workflow.

- Android Developers. (2026, November 9). *Android 17 features and changes list*. Google. <https://developer.android.com/about/versions/17/summary><br>
  **Used for:** Checking what else changes for Way2Go when it targets API level 37.

- Android Developers. (n.d.). *Android developer verification*. Google. Retrieved December 25, 2026, from <https://developer.android.com/developer-verification><br>
  **Used for:** Planning for Google's coming rules on apps from outside Google Play.

- Google for Developers. (2026, December 14). *Barcode scanning*. ML Kit. <https://developers.google.com/ml-kit/vision/barcode-scanning> †<br>
  **Used for:** Google's ML Kit, which read QR codes up to 0.2.1. Way2Go 0.3.0 replaced it with ZXing.

- Google for Developers. (2026, December 14). *Developer guidance for Google Play Protect warnings*. <https://developers.google.com/android/play-protect/warning-dev-guidance><br>
  **Used for:** The release checklist, in case Play Protect warns about an APK.

- Google. (n.d.). *Tapjacking*. Android Developers. Retrieved December 30, 2026, from <https://developer.android.com/privacy-and-security/risks/tapjacking><br>
  **Used for:** Keeping other apps from drawing over Way2Go on Android 12 and newer (`setHideOverlayWindows`).

## 4. Windows documentation

- Microsoft. (2019, August 23). *About the Network List Manager API*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/win32/nla/about-the-network-list-manager-api> †<br>
  **Used for:** Telling whether a network is set to Public or Private.

- Microsoft. (2020, October 13). *Information about the Unsafe File List*. Microsoft Learn. <https://learn.microsoft.com/en-us/troubleshoot/developer/browsers/security-privacy/information-about-the-unsafe-file-list><br>
  **Used for:** The list of file types that can run code.

- Microsoft. (2022, July 27). *INetFwPolicy2 interface (netfw.h)*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/win32/api/netfw/nn-netfw-inetfwpolicy2> †<br>
  **Used for:** Reading Windows Firewall rules to explain why a PC cannot receive. Way2Go never changes them.

- Microsoft. (2023, February 9). *Dynamic-link library search order*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/win32/dlls/dynamic-link-library-search-order><br>
  **Used for:** Why received files must stay out of the folder Way2Go runs from: Windows looks there before its own system folder.

- Microsoft. (2024, August 28). *Naming files, paths, and namespaces*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/win32/fileio/naming-a-file> †<br>
  **Used for:** Refusing file names that Windows reserves or cannot store.

- Microsoft. (2024, February 22). *RegisterDragDrop function (ole2.h)*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/win32/api/ole2/nf-ole2-registerdragdrop> †<br>
  **Used for:** Dropping files onto the Way2Go window.

- Microsoft. (2024, May 29). *Shell_NotifyIconW function (shellapi.h)*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/win32/api/shellapi/nf-shellapi-shell_notifyiconw> †<br>
  **Used for:** The icon in the notification area.

- Microsoft. (2025, February 10). *[MS-FSCC]: Zone.Identifier stream name*. Microsoft Learn. <https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-fscc/6e3f7352-d11c-4d76-8c39-2516a9df36e8><br>
  **Used for:** The mark that tells Windows a file came from somewhere else, for files from devices that are not trusted.

- Microsoft. (2025, February 5). *Identify and interrupt downloads of potentially dangerous files*. Microsoft Learn. <https://learn.microsoft.com/en-us/deployedge/microsoft-edge-security-downloads-interruptions><br>
  **Used for:** The same list, compared with what Edge warns about.

- Microsoft. (2025, May 21). *ShellExecuteW function (shellapi.h)*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/win32/api/shellapi/nf-shellapi-shellexecutew><br>
  **Used for:** Opening a received link in the browser after its address was checked.

- Microsoft. (2026, April 21). *App notification progress bar and data binding*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/apps/design/shell/tiles-and-notifications/toast-progress-bar> †<br>
  **Used for:** The Windows transfer notification with a progress bar.

- Microsoft. (2026, July 17). *Macros from the internet are blocked by default in Office*. Microsoft Learn. <https://learn.microsoft.com/en-us/microsoft-365-apps/security/internet-macros-blocked><br>
  **Used for:** Which Office files can hold macros, for the warning before accepting.

- Microsoft. (2026, June 9). *Anti-malware protection for email in Microsoft 365*. Microsoft Learn. <https://learn.microsoft.com/en-us/defender-office-365/anti-malware-protection-about><br>
  **Used for:** The same list, compared with what Defender blocks in email.

- Microsoft. (2026, March 9). *DWMWINDOWATTRIBUTE (dwmapi.h)*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute><br>
  **Used for:** The dark title bar. The Flutter window code links to this page.

- Microsoft. (2026, March 9). *Latest supported Visual C++ Redistributable downloads*. Microsoft Learn. <https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist> †<br>
  **Used for:** The three Microsoft runtime files shipped next to the app.

- Microsoft. (2026, May 15). *CryptProtectData function (dpapi.h)*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata> †<br>
  **Used for:** How identity keys and the PIN are encrypted on Windows, through `flutter_secure_storage`.

- Microsoft. (2026, May 6). *SmartScreen reputation for Windows app developers*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/smartscreen-reputation> †<br>
  **Used for:** Explaining why Windows warns about unsigned downloads.

- Microsoft. (2026, November 26). *Blocked attachments in Outlook*. Microsoft Support. <https://support.microsoft.com/en-us/outlook/blocked-attachments-in-outlook><br>
  **Used for:** The same list, compared with what Outlook blocks.

- Microsoft. (2026, October 6). *Smart App Control*. Microsoft Learn. <https://learn.microsoft.com/en-us/windows/apps/develop/smart-app-control/overview> †<br>
  **Used for:** The same explanation in the release safety guide.

- Microsoft. (n.d.). *Submit a file for malware analysis*. Microsoft Security Intelligence. Retrieved December 25, 2026, from <https://www.microsoft.com/wdsi/filesubmission><br>
  **Used for:** The release checklist, for reporting false alarms by Defender.

- Microsoft. (n.d.). */guard (Enable Control Flow Guard)*. Microsoft Learn. Retrieved December 30, 2026, from <https://learn.microsoft.com/cpp/build/reference/guard-enable-control-flow-guard><br>
  **Used for:** Building Way2Go's own Windows files with Control Flow Guard.

- Microsoft. (n.d.). *SetDefaultDllDirectories function (libloaderapi.h)*. Microsoft Learn. Retrieved December 30, 2026, from <https://learn.microsoft.com/windows/win32/api/libloaderapi/nf-libloaderapi-setdefaultdlldirectories><br>
  **Used for:** Loading libraries only from Way2Go's own folder and from Windows.

- Microsoft. (n.d.). *Smart App Control has blocked an app with a dangerous file extension*. Microsoft Support. Retrieved December 30, 2026, from <https://support.microsoft.com/en-us/topic/smart-app-control-has-blocked-an-app-with-a-dangerous-file-extension-60343058-66f2-4548-b978-e484e13abe89><br>
  **Used for:** The list of files that can run code (`core/src/transfer/risk.rs`).

- Microsoft Security Response Center. (2020, August). *Control Flow Guard for Clang/LLVM and Rust*. <https://msrc.microsoft.com/blog/2020/08/control-flow-guard-for-clang-llvm-and-rust><br>
  **Used for:** The same protection in the Rust library.

## 5. Rust libraries (core, bridge and command-line tool)

Every library Way2Go names directly in a `Cargo.toml`, at the version in `Cargo.lock`. The author is the publisher shown on crates.io, or the project where it names no person.

- Allen, S. (2026, March 11). *tempfile* (Version 3.27.0) [Computer software]. crates.io. <https://crates.io/crates/tempfile/3.27.0><br>
  **Used for:** Temporary folders in tests.

- Amazon Web Services. (2026, December 12). *aws-lc-rs* (Version 1.20.0) [Computer software]. crates.io. <https://crates.io/crates/aws-lc-rs/1.20.0><br>
  **Used for:** All cryptography: key exchange, signatures, encryption, SHA-256 and random numbers.

- Birr-Pixton, J. (2026, December 11). *rustls* (Version 0.23.49) [Computer software]. crates.io. <https://crates.io/crates/rustls/0.23.49><br>
  **Used for:** TLS 1.3 connections.

- Endo, T. (2026, August 11). *futures-util* (Version 0.3.34) [Computer software]. crates.io. <https://crates.io/crates/futures-util/0.3.34><br>
  **Used for:** Helpers for asynchronous code.

- fzyzcjy. (2026, August 23). *flutter_rust_bridge* (Version 2.13.0) [Computer software]. crates.io. <https://crates.io/crates/flutter_rust_bridge/2.13.0><br>
  **Used for:** Connecting the Rust core to the Flutter app. The Dart package of the same name and version is used too: <https://pub.dev/packages/flutter_rust_bridge/versions/2.13.0>.

- Goregaokar, M. (2026, October 16). *unicode-normalization* (Version 0.1.26) [Computer software]. crates.io. <https://crates.io/crates/unicode-normalization/0.1.26><br>
  **Used for:** Catching look-alike and differently encoded names.

- Kerr, K. (2026, November 30). *windows* (Version 0.101.0) [Computer software]. crates.io. <https://crates.io/crates/windows/0.101.0><br>
  **Used for:** Microsoft's Rust bindings, for reading firewall rules and network types.

- Liu, A. (2026, December 2). *fs4* (Version 1.1.1) [Computer software]. crates.io. <https://crates.io/crates/fs4/1.1.1><br>
  **Used for:** Checking free disk space before accepting files.

- McArthur, S. (2026, August 12). *http-body-util* (Version 0.1.5) [Computer software]. crates.io. <https://crates.io/crates/http-body-util/0.1.5><br>
  **Used for:** Reading and writing HTTP bodies.

- McArthur, S. (2026, December 7). *hyper* (Version 1.13.1) [Computer software]. crates.io. <https://crates.io/crates/hyper/1.13.1><br>
  **Used for:** The HTTP server and client that move files.

- McArthur, S. (2026, December 9). *hyper-util* (Version 0.1.22) [Computer software]. crates.io. <https://crates.io/crates/hyper-util/0.1.22><br>
  **Used for:** Connecting hyper to Tokio.

- McCarney, D. (2026, December 7). *rcgen* (Version 0.14.12) [Computer software]. crates.io. <https://crates.io/crates/rcgen/0.14.12><br>
  **Used for:** Making the throwaway certificate for each session.

- messense. (2026, December 7). *if-addrs* (Version 0.16.0) [Computer software]. crates.io. <https://crates.io/crates/if-addrs/0.16.0><br>
  **Used for:** Listing the device's network connections.

- Ochtman, D. (2026, September 28). *tokio-rustls* (Version 0.26.6) [Computer software]. crates.io. <https://crates.io/crates/tokio-rustls/0.26.6><br>
  **Used for:** Using rustls with Tokio.

- Page, E. (2026, November 24). *clap* (Version 4.6.10) [Computer software]. crates.io. <https://crates.io/crates/clap/4.6.10><br>
  **Used for:** The command-line tool's options.

- Reis, S. (2026, November 24). *crc32fast* (Version 1.5.6) [Computer software]. crates.io. <https://crates.io/crates/crc32fast/1.5.6><br>
  **Used for:** The checksums in the ZIP for browsers.

- Richner, B. (2026, October 12). *winresource* (Version 0.1.34) [Computer software]. crates.io. <https://crates.io/crates/winresource/0.1.34><br>
  **Used for:** Version information inside the Windows library.

- Rust Project. (2026, December 11). *socket2* (Version 0.6.7) [Computer software]. crates.io. <https://crates.io/crates/socket2/0.6.7><br>
  **Used for:** The multicast sockets for discovery.

- RustCrypto. (2026, November 17). *zeroize* (Version 1.9.2) [Computer software]. crates.io. <https://crates.io/crates/zeroize/1.9.2><br>
  **Used for:** Wiping secret keys from memory.

- Ryhl, A. (2026, December 27). *tokio* (Version 1.55.1) [Computer software]. crates.io. <https://crates.io/crates/tokio/1.55.1><br>
  **Used for:** Running many network tasks at once.

- Ryhl, A. (2026, November 17). *bytes* (Version 1.12.2) [Computer software]. crates.io. <https://crates.io/crates/bytes/1.12.2><br>
  **Used for:** Handling file data in memory.

- Ryhl, A. (2026, October 9). *tokio-util* (Version 0.7.20) [Computer software]. crates.io. <https://crates.io/crates/tokio-util/0.7.20><br>
  **Used for:** Cancelling and streaming transfers.

- Tolnay, D. (2026, December 7). *serde_json* (Version 1.0.157) [Computer software]. crates.io. <https://crates.io/crates/serde_json/1.0.157><br>
  **Used for:** The JSON format of messages.

- Tolnay, D. (2026, December 8). *serde* (Version 1.0.230) [Computer software]. crates.io. <https://crates.io/crates/serde/1.0.230><br>
  **Used for:** Turning messages into data structures and back.

- Tolnay, D. (2026, November 23). *anyhow* (Version 1.0.105) [Computer software]. crates.io. <https://crates.io/crates/anyhow/1.0.105><br>
  **Used for:** Error handling in the bridge and command-line tool.

- Tolnay, D. (2026, December 28). *thiserror* (Version 2.0.27) [Computer software]. crates.io. <https://crates.io/crates/thiserror/2.0.27><br>
  **Used for:** Error types in the core.

## 6. App framework and libraries (Flutter, Dart and Android)

The author of a Dart package is its verified publisher on pub.dev.

- Android Developers. (2026, December 16). *CameraX release notes*. Google. <https://developer.android.com/jetpack/androidx/releases/camera><br>
  **Used for:** The camera library in the QR scanner (version 1.7.0).

- Android Developers. (2026, December 24). *Android Gradle plugin 9.5.0 (October 2026)*. Google. <https://developer.android.com/build/releases/agp-9-5-0-release-notes><br>
  **Used for:** Building the Android app. 9.5.3, a small update of the same version, since the review of 0.6.0.

- Android Developers. (2026, March 6). *Get started with the NDK*. Google. <https://developer.android.com/ndk/guides><br>
  **Used for:** Compiling the Rust core for Android.

- dart.dev. (2026, June 25). *intl* (Version 0.20.3) [Computer software]. pub.dev. <https://pub.dev/packages/intl/versions/0.20.3><br>
  **Used for:** Numbers, dates and translated texts.

- dash-overflow.net. (2025, July 2). *freezed_annotation* (Version 3.1.0) [Computer software]. pub.dev. <https://pub.dev/packages/freezed_annotation/versions/3.1.0><br>
  **Used for:** Data types generated for the bridge.

- dash-overflow.net. (2026, November 6). *flutter_riverpod* (Version 3.5.0) [Computer software]. pub.dev. <https://pub.dev/packages/flutter_riverpod/versions/3.5.0><br>
  **Used for:** Keeping track of devices, transfers and settings in the app.

- dash-overflow.net. (2026, October 17). *freezed* (Version 4.0.3) [Computer software]. pub.dev. <https://pub.dev/packages/freezed/versions/4.0.3><br>
  **Used for:** Generating those data types.

- Flutter. (2026, December 21). *Flutter* (Version 3.50.4) [Computer software]. Google. <https://github.com/flutter/flutter/tree/3.50.4><br>
  **Used for:** The app for Windows and Android, including Material design and translations. It includes Dart 3.14.4.

- Flutter. (2026, November 23). *Flutter release notes*. <https://docs.flutter.dev/release/release-notes><br>
  **Used for:** Choosing the Flutter version when planning.

- Flutter. (n.d.). *Install and set up Flutter*. Retrieved December 25, 2026, from <https://docs.flutter.dev/get-started><br>
  **Used for:** The build instructions in the README.

- flutter.dev. (2024, January 4). *plugin_platform_interface* (Version 2.1.8) [Computer software]. pub.dev. <https://pub.dev/packages/plugin_platform_interface/versions/2.1.8><br>
  **Used for:** Part of the Rust build plugin's template.

- flutter.dev. (2025, May 27). *flutter_lints* (Version 6.0.0) [Computer software]. pub.dev. <https://pub.dev/packages/flutter_lints/versions/6.0.0><br>
  **Used for:** Checking the Dart code.

- flutter.dev. (2026, December 14). *material_ui* (Version 1.14.0) [Computer software]. pub.dev. <https://pub.dev/packages/material_ui/versions/1.14.0><br>
  **Used for:** The app's Material design buttons, lists and screens.

- flutter.dev. (2026, December 17). *path_provider* (Version 2.1.7) [Computer software]. pub.dev. <https://pub.dev/packages/path_provider/versions/2.1.7><br>
  **Used for:** Finding the app's folders.

- fzyzcjy. (n.d.). *flutter_rust_bridge_codegen create/integrate command*. flutter_rust_bridge. Retrieved December 25, 2026, from <https://cjycode.com/flutter_rust_bridge/manual/integrate/builtin><br>
  **Used for:** Building the Rust library together with the app.

- Gradle. (2026, December 10). *Gradle* (Version 9.9.4) [Computer software]. GitHub. <https://github.com/gradle/gradle/tree/v9.9.4><br>
  **Used for:** Building the Android app.

- Gradle. (n.d.). *Gradle distribution and wrapper checksums*. Retrieved December 25, 2026, from <https://gradle.org/release-checksums/><br>
  **Used for:** Checking the Gradle download. The page's checksum for 9.9.4 matches the one in this repository.

- JetBrains. (2026, December 2). *Kotlin* (Version 2.5.0) [Computer software]. GitHub. <https://github.com/JetBrains/kotlin/tree/v2.5.0><br>
  **Used for:** The Android-only parts of the app.

- Knopp, M. (2022). *Cargokit* [Computer software]. GitHub. <https://github.com/irondash/cargokit><br>
  **Used for:** The build scripts in `app/rust_builder/cargokit`, copied under its licence.

- steenbakker.dev. (2026, December 11). *mobile_scanner* (Version 7.5.1) [Computer software]. pub.dev. <https://pub.dev/packages/mobile_scanner/versions/7.5.1><br>
  **Used for:** No longer used. It scanned QR codes until 0.3.0 replaced it with CameraX and ZXing.

- steenbakker.dev. (2026, September 16). *flutter_secure_storage* (Version 11.2.0) [Computer software]. pub.dev. <https://pub.dev/packages/flutter_secure_storage/versions/11.2.0><br>
  **Used for:** Storing identity keys and the PIN.

- theyakka.com. (2023, May 14). *qr_flutter* (Version 4.1.0) [Computer software]. pub.dev. <https://pub.dev/packages/qr_flutter/versions/4.1.0><br>
  **Used for:** Drawing the QR codes for pairing and for browsers.

- tools.dart.dev. (2026, December 16). *build_runner* (Version 2.17.2) [Computer software]. pub.dev. <https://pub.dev/packages/build_runner/versions/2.17.2><br>
  **Used for:** Running the code generator.

- victorcarreras.dev. (2026, December 13). *android_file_picker* (Version 2.4.1) [Computer software]. pub.dev. <https://pub.dev/packages/android_file_picker/versions/2.4.1><br>
  **Used for:** The Android half of `file_picker`, used directly since 0.6.0 to find the original of a picked file and keep its date.

- victorcarreras.dev. (2026, December 13). *file_picker* (Version 13.6.3) [Computer software]. pub.dev. <https://pub.dev/packages/file_picker/versions/13.6.3><br>
  **Used for:** Choosing files and folders.

- ZXing Project. (2026, December 19). *ZXing* (Version 3.6.0) [Computer software]. GitHub. <https://github.com/zxing/zxing/tree/zxing-3.6.0><br>
  **Used for:** Reading QR codes on the phone, without Google services.

- Google. (n.d.). *Guava* (Version 33.8.0) [Computer software]. GitHub. <https://github.com/google/guava/tree/v33.8.0><br>
  **Used for:** Part of CameraX. Named directly only to have a version without a known vulnerability.

## 7. Website

For [way2go.fyi](https://way2go.fyi).

- Böhm, F. (2026, December 2). *css-what* (Version 8.1.0) [Computer software]. npm. <https://www.npmjs.com/package/css-what/v/8.1.0><br>
  **Used for:** A security override for a package Astro uses.

- Böhm, F. (2026, March 22). *css-select* (Version 7.0.0) [Computer software]. npm. <https://www.npmjs.com/package/css-select/v/7.0.0><br>
  **Used for:** A security override for a package Astro uses.

- Cloudflare. (2026, December 21). *wrangler* (Version 4.176.1) [Computer software]. npm. <https://www.npmjs.com/package/wrangler/v/4.176.1><br>
  **Used for:** Publishing the website.

- Cloudflare. (2026, November 30). *Migrate from Pages to Workers*. Cloudflare Docs. <https://developers.cloudflare.com/workers/static-assets/migrate-from-pages/><br>
  **Used for:** Choosing Cloudflare Workers instead of Pages.

- Cloudflare. (2026, November 30). *Static assets*. Cloudflare Docs. <https://developers.cloudflare.com/workers/static-assets/> †<br>
  **Used for:** Hosting the website as files on Cloudflare Workers.

- DefinitelyTyped. (2026, October 30). *@types/three* (Version 0.187.0) [Computer software]. npm. <https://www.npmjs.com/package/@types/three/v/0.187.0><br>
  **Used for:** Type information for three.js.

- GitHub. (2026, April 27). *GitHub general privacy statement*. GitHub Docs. <https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement><br>
  **Used for:** The privacy page's section on update checks.

- Microsoft. (2026, April 16). *typescript* (Version 6.0.3) [Computer software]. npm. <https://www.npmjs.com/package/typescript/v/6.0.3><br>
  **Used for:** The language of the website's scripts.

- mrdoob. (2026, October 30). *three* (Version 0.187.0) [Computer software]. npm. <https://www.npmjs.com/package/three/v/0.187.0><br>
  **Used for:** The 3D phone on the home page.

- withastro. (2026, December 15). *astro* (Version 7.5.2) [Computer software]. npm. <https://www.npmjs.com/package/astro/v/7.5.2><br>
  **Used for:** Building the website.

- withastro. (2026, October 21). *@astrojs/check* (Version 0.9.12) [Computer software]. npm. <https://www.npmjs.com/package/@astrojs/check/v/0.9.12><br>
  **Used for:** Checking the website's code.

## 8. Fonts, icons and licences

- Apache Software Foundation. (2004, January). *Apache License, version 2.0*. <https://www.apache.org/licenses/LICENSE-2.0><br>
  **Used for:** The licence of the Material icons, CameraX and ZXing, shown in the app.

- catamphetamine. (2026, July 1). *country-flag-icons* (Version 1.6.20) [Computer software]. npm. <https://www.npmjs.com/package/country-flag-icons/v/1.6.20><br>
  **Used for:** The nine flags in the website's language menu (MIT licence, kept next to them in `website/public/flags`).

- Conventional Commits. (n.d.). *Conventional Commits 1.0.0*. Retrieved December 25, 2026, from <https://www.conventionalcommits.org/en/v1.0.0/><br>
  **Used for:** How commits and pull requests are named.

- Free Software Foundation. (2007, June 29). *GNU General Public License, version 3*. <https://www.gnu.org/licenses/gpl-3.0.html><br>
  **Used for:** Way2Go's own licence.

- Google. (n.d.). *Material design icons* [Computer software]. GitHub. Retrieved December 25, 2026, from <https://github.com/google/material-design-icons><br>
  **Used for:** Icons in the app and on the website's 3D phone.

- Organization for Ethical Source. (n.d.). *Contributor Covenant code of conduct, version 2.1*. Retrieved December 25, 2026, from <https://www.contributor-covenant.org/version/2/1/code_of_conduct/><br>
  **Used for:** Way2Go's [code of conduct](CODE_OF_CONDUCT.md).

- SIL International. (2007, February 26). *SIL Open Font License, version 1.1*. <https://openfontlicense.org><br>
  **Used for:** The licence of Montserrat.

- Ulanovsky, J. (2024). *Montserrat* [Typeface]. GitHub. <https://github.com/JulietaUla/Montserrat><br>
  **Used for:** The Way2Go wordmark, and text on the website.

## 9. Building, testing and releasing

- Anthropic. (n.d.). *Claude Code*. Retrieved December 25, 2026, from <https://claude.com/product/claude-code><br>
  **Used for:** The AI assistant that wrote much of Way2Go's code and documentation, as the commits say.

- curl. (n.d.). *curl*. Retrieved December 26, 2026, from <https://curl.se/><br>
  **Used for:** Testing the page for browsers: downloads in parts, headers and wrong codes.

- Embark Studios. (2026, November 27). *EmbarkStudios/cargo-deny-action* (Version 2.1.5) [Computer software]. GitHub. <https://github.com/EmbarkStudios/cargo-deny-action/tree/v2.1.5><br>
  **Used for:** Running cargo-deny.

- Embark Studios. (n.d.). *cargo-deny*. Retrieved December 25, 2026, from <https://embarkstudios.github.io/cargo-deny/><br>
  **Used for:** Checking Rust libraries for known problems and licences.

- fontTools. (n.d.). *fontTools* [Computer software]. GitHub. Retrieved December 25, 2026, from <https://github.com/fonttools/fonttools><br>
  **Used for:** Cutting Montserrat down to the letters in the wordmark.

- GitHub. (2026, August 6). *actions/attest-build-provenance* (Version 4.2.2) [Computer software]. GitHub. <https://github.com/actions/attest-build-provenance/tree/v4.2.2><br>
  **Used for:** Proof of where each download was built.

- GitHub. (2026, December 1). *actions/setup-node* (Version 7.2.0) [Computer software]. GitHub. <https://github.com/actions/setup-node/tree/v7.2.0><br>
  **Used for:** Installing Node.js for the website.

- GitHub. (2026, July 17). *actions/checkout* (Version 7.0.1) [Computer software]. GitHub. <https://github.com/actions/checkout/tree/v7.0.1><br>
  **Used for:** Getting the code in every automated job.

- GitHub. (2026, November 13). *actions/setup-java* (Version 6.3.0) [Computer software]. GitHub. <https://github.com/actions/setup-java/tree/v6.3.0><br>
  **Used for:** Installing Java 17 for Android builds.

- GitHub. (2026, October 7). *actions/download-artifact* (Version 8.0.2) [Computer software]. GitHub. <https://github.com/actions/download-artifact/tree/v8.0.2><br>
  **Used for:** Passing build results between release jobs.

- GitHub. (2026, October 7). *actions/upload-artifact* (Version 7.0.2) [Computer software]. GitHub. <https://github.com/actions/upload-artifact/tree/v7.0.2><br>
  **Used for:** Keeping build results.

- GitHub. (n.d.). *Deployments and environments*. GitHub Docs. Retrieved December 30, 2026, from <https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments><br>
  **Used for:** Preparing the workflows for signing and website secrets that only version tags and `main` can use.

- GitHub. (n.d.). *GitHub CLI*. Retrieved December 25, 2026, from <https://cli.github.com/><br>
  **Used for:** Checking where a download was built.

- GitHub. (n.d.). *REST API endpoints for releases*. GitHub Docs. Retrieved December 25, 2026, from <https://docs.github.com/en/rest/releases/releases> †<br>
  **Used for:** The optional check for new versions.

- GitHub. (n.d.). *Using artifact attestations*. GitHub Docs. Retrieved December 25, 2026, from <https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations><br>
  **Used for:** The build proof on each release.

- Gitleaks. (n.d.). *Gitleaks* (Version 8.28.0) [Computer software]. GitHub. Retrieved December 25, 2026, from <https://github.com/gitleaks/gitleaks/tree/v8.28.0><br>
  **Used for:** Searching the history for secrets before the repository became public.

- Gradle. (2026, December 11). *gradle/actions* (Version 6.5.0) [Computer software]. GitHub. <https://github.com/gradle/actions/tree/v6.5.0><br>
  **Used for:** Setting up Gradle.

- ImageMagick Studio. (n.d.). *ImageMagick*. Retrieved December 25, 2026, from <https://imagemagick.org/><br>
  **Used for:** Making the Windows icon file.

- Info-ZIP. (n.d.). *UnZip*. Retrieved December 26, 2026, from <https://infozip.sourceforge.net/UnZip.html><br>
  **Used for:** Checking that the ZIP for browsers opens in another program.

- Kitware. (n.d.). *CMake*. Retrieved December 25, 2026, from <https://cmake.org/><br>
  **Used for:** Building AWS-LC and the Windows app.

- Microsoft. (n.d.). *Playwright*. Retrieved December 25, 2026, from <https://playwright.dev/><br>
  **Used for:** Drawing the app icons from the SVG files, website screenshots, and trying the page for browsers in Chromium.

- MinGW-w64. (n.d.). *MinGW-w64*. Retrieved December 25, 2026, from <https://www.mingw-w64.org/><br>
  **Used for:** Checking the Windows code from Linux.

- npm. (2026, November 13). *`npm audit signatures` intermittently fails with EMISSINGSIGNATUREKEY* (Issue #10300). GitHub. <https://github.com/npm/cli/issues/10300><br>
  **Used for:** Why the website check failed on and off.

- npm. (2026, November 18). *npm* (Version 11.21.3) [Computer software]. npm. <https://www.npmjs.com/package/npm/v/11.21.3><br>
  **Used for:** Checking the signatures of the website's packages.

- Python Software Foundation. (n.d.). *zipfile: Work with ZIP archives*. Retrieved December 26, 2026, from <https://docs.python.org/3/library/zipfile.html><br>
  **Used for:** The same check with a second program.

- Robolectric. (n.d.). *Robolectric*. Retrieved December 25, 2026, from <https://robolectric.org/><br>
  **Used for:** Its Android library files, used to check the Kotlin code without the Android SDK.

- Russell, J., & Laan, M. (n.d.). *Inno Setup* [Computer software]. Retrieved December 25, 2026, from <https://jrsoftware.org/isinfo.php><br>
  **Used for:** The Windows installer, up to 0.3.0 and again once releases are signed.

- Rust Project. (n.d.). *Rust programming language*. Retrieved December 25, 2026, from <https://www.rust-lang.org/><br>
  **Used for:** The language of the core.

- OSV. (n.d.). *OSV vulnerability database*. Retrieved December 25, 2026, from <https://osv.dev/> ◇<br>
  **Used for:** Checking the Dart and Android libraries of version 0.3.2 for known vulnerabilities, from the database's published copy.

- RustSec. (n.d.). *RustSec advisory database*. Retrieved December 25, 2026, from <https://rustsec.org/><br>
  **Used for:** The list of known problems that cargo-deny and cargo-audit check against.

- SignPath. (2026, December 17). *SignPath/github-action-submit-signing-request* (Version 3.3) [Computer software]. GitHub. <https://github.com/SignPath/github-action-submit-signing-request/tree/v3.3><br>
  **Used for:** Code signing. Prepared, not switched on yet.

- SignPath Foundation. (n.d.). *Code of conduct*. Retrieved December 25, 2026, from <https://signpath.org/terms><br>
  **Used for:** What SignPath asks of a project, and Way2Go's [code signing policy](https://way2go.fyi/code-signing-policy).

- SignPath Foundation. (n.d.). *SignPath Foundation*. Retrieved December 25, 2026, from <https://signpath.org/><br>
  **Used for:** Free code signing for open-source projects, planned for later releases.

- subosito. (2026, December 13). *subosito/flutter-action* (Version 2.24.0) [Computer software]. GitHub. <https://github.com/subosito/flutter-action/tree/v2.24.0><br>
  **Used for:** Installing Flutter.

- Swatinem. (2026, October 20). *Swatinem/rust-cache* (Version 2.9.3) [Computer software]. GitHub. <https://github.com/Swatinem/rust-cache/tree/v2.9.3><br>
  **Used for:** Faster Rust checks.

- Tolnay, D. (n.d.). *dtolnay/rust-toolchain* [Computer software]. GitHub. Retrieved December 25, 2026, from <https://github.com/dtolnay/rust-toolchain><br>
  **Used for:** Installing Rust.

- VirusTotal. (n.d.). *VirusTotal documentation hub*. Retrieved December 25, 2026, from <https://docs.virustotal.com/><br>
  **Used for:** The release checklist's virus scan at <https://www.virustotal.com/> ◇.

- WineHQ. (n.d.). *Wine*. Retrieved December 25, 2026, from <https://www.winehq.org/><br>
  **Used for:** Trying silent installs of the Windows installer.

## 10. App stores

Read on 22 December 2026 for [docs/distribution.md](docs/distribution.md), which prepares Way2Go for WinGet and F-Droid.

- F-Droid. (n.d.). *All about descriptions, graphics, and screenshots*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/All_About_Descriptions_Graphics_and_Screenshots.md><br>
  **Used for:** The store texts and pictures in `fastlane/`.

- F-Droid. (n.d.). *Anti-features*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/Anti-Features.md><br>
  **Used for:** Checking that no warning label applies.

- F-Droid. (n.d.). *Aria build recipe*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroiddata/-/blob/master/metadata/com.poppingmoon.aria.yml><br>
  **Used for:** An example that builds Flutter with Rust.

- F-Droid. (n.d.). *Build metadata reference*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/Build_Metadata_Reference.md><br>
  **Used for:** Writing the build recipe.

- F-Droid. (n.d.). *Contributing to fdroiddata*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroiddata/-/blob/master/CONTRIBUTING.md><br>
  **Used for:** How to send in a new app.

- F-Droid. (n.d.). *Default merge request template*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroiddata/-/blob/master/.gitlab/merge_request_templates/Default.md><br>
  **Used for:** The form to fill in.

- F-Droid. (n.d.). *FAQ: App developers*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/FAQ_-_App_Developers.md><br>
  **Used for:** Signing and update questions.

- F-Droid. (n.d.). *fdroidserver*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroidserver><br>
  **Used for:** Checking the recipe with `fdroid lint` and its source scanner.

- F-Droid. (n.d.). *Flutter build template*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroiddata/-/blob/master/templates/build-flutter.yml><br>
  **Used for:** The starting point for the recipe.

- F-Droid. (n.d.). *Google requiring developer identification for all apps (Issue #599)*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/admin/-/issues/599><br>
  **Used for:** The effect of Google's developer registration on F-Droid apps.

- F-Droid. (n.d.). *Inclusion policy*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/Inclusion_Policy.md><br>
  **Used for:** Whether Way2Go may be listed, and when.

- F-Droid. (n.d.). *LocalSend build recipe*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroiddata/-/blob/master/metadata/org.localsend.localsend_app.yml><br>
  **Used for:** An example that builds Flutter with Rust.

- F-Droid. (n.d.). *New app: Airplane Scheduler (Merge request !52107)*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroiddata/-/merge_requests/52107><br>
  **Used for:** An accepted app that said its code was written with AI.

- F-Droid. (n.d.). *Night Drop build recipe*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroiddata/-/blob/master/metadata/app.nightdrop.yml><br>
  **Used for:** An example that builds Flutter with Rust.

- F-Droid. (n.d.). *Reproducible builds*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/Reproducible_Builds.md><br>
  **Used for:** Recommending Way2Go's own signing key.

- F-Droid. (n.d.). *Submitting to F-Droid quick start guide*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/Submitting_to_F-Droid_Quick_Start_Guide.md><br>
  **Used for:** The F-Droid steps.

- F-Droid. (n.d.). *Tag apps that use AI or LLMs with an anti-feature (Issue #641)*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/admin/-/issues/641><br>
  **Used for:** F-Droid's discussion about AI-written apps.

- F-Droid. (n.d.). *Wormhole build recipe*. GitLab. Retrieved December 25, 2026, from <https://gitlab.com/fdroid/fdroiddata/-/blob/master/metadata/eu.heili.wormhole.yml><br>
  **Used for:** An example that builds Flutter with Rust.

- IzzyOnDroid. (n.d.). *App inclusion policy*. Retrieved December 25, 2026, from <https://izzyondroid.org/docs/general/AppInclusionPolicy/><br>
  **Used for:** Deciding not to submit there, because it refuses apps written with AI.

- LocalSend. (n.d.). *LocalSend 1.19.1 manifest*. GitHub. Retrieved December 25, 2026, from <https://github.com/microsoft/winget-pkgs/tree/master/manifests/l/LocalSend/LocalSend/1.19.1><br>
  **Used for:** An example from a similar Flutter app.

- Microsoft. (2022, November 28). *Windows Package Manager repository policies*. GitHub. <https://github.com/MicrosoftDocs/windows-dev-docs/blob/docs/hub/package-manager/package/windows-package-manager-policies.md><br>
  **Used for:** Microsoft's rules for packages.

- Microsoft. (2024, November 21). *Submit your manifest to the repository*. GitHub. <https://github.com/MicrosoftDocs/windows-dev-docs/blob/docs/hub/package-manager/package/repository.md><br>
  **Used for:** The WinGet steps.

- Microsoft. (n.d.). *Authoring manifests*. GitHub. Retrieved December 25, 2026, from <https://github.com/microsoft/winget-pkgs/blob/master/doc/Authoring.md><br>
  **Used for:** Writing the WinGet files.

- Microsoft. (n.d.). *FAQ*. GitHub. Retrieved December 25, 2026, from <https://github.com/microsoft/winget-pkgs/blob/master/doc/FAQ.md><br>
  **Used for:** How long a submission takes.

- Microsoft. (n.d.). *First contribution checklist*. GitHub. Retrieved December 25, 2026, from <https://github.com/microsoft/winget-pkgs/blob/master/doc/FirstContribution.md><br>
  **Used for:** The steps for sending them in.

- Microsoft. (n.d.). *Installer manifest 1.28.0*. GitHub. Retrieved December 25, 2026, from <https://github.com/microsoft/winget-pkgs/blob/master/doc/manifest/schema/1.28.0/installer.md><br>
  **Used for:** The fields of the installer file.

- Microsoft. (n.d.). *Repository policies*. GitHub. Retrieved December 25, 2026, from <https://github.com/microsoft/winget-pkgs/blob/master/doc/Policies.md><br>
  **Used for:** WinGet's rules.

- Microsoft. (n.d.). *Validation failure guide*. GitHub. Retrieved December 25, 2026, from <https://github.com/microsoft/winget-pkgs/blob/master/doc/ValidationFailureGuide.md><br>
  **Used for:** What a failed check means.

- Microsoft. (n.d.). *Validation*. GitHub. Retrieved December 25, 2026, from <https://github.com/microsoft/winget-pkgs/blob/master/doc/Validation.md><br>
  **Used for:** What WinGet checks automatically.

- Microsoft. (n.d.). *WinGet manifest schemas 1.28.0*. GitHub. Retrieved December 25, 2026, from <https://github.com/microsoft/winget-cli/tree/master/schemas/JSON/manifests/v1.28.0><br>
  **Used for:** Checking the WinGet files.

- Microsoft. (n.d.). *WinGetCreate*. GitHub. Retrieved December 25, 2026, from <https://github.com/microsoft/winget-create><br>
  **Used for:** A tool the guide suggests for sending the files.

## 11. What people miss in similar apps

Read on 28 December 2026 to choose what 0.6.0 improves.

- LocalSend. (n.d.). *Issue 650* (dates of received files) and *Issue 1729* (dates of photos shared from the gallery). GitHub. Retrieved December 28, 2026, from <https://github.com/localsend/localsend/issues/650> and <https://github.com/localsend/localsend/issues/1729><br>
  **Used for:** Keeping the date of each file.

- LocalSend. (n.d.). *Issue 443* (large transfers that start over) and *Issue 2478* (files with the same name). GitHub. Retrieved December 28, 2026, from <https://github.com/localsend/localsend/issues/443> and <https://github.com/localsend/localsend/issues/2478><br>
  **Used for:** Skipping files that are already there.

- LocalSend. (n.d.). *Pull request 1305* (accepting from favourites only). GitHub. Retrieved December 28, 2026, from <https://github.com/localsend/localsend/pull/1305><br>
  **Used for:** Why accepting automatically needs a proven identity, which Way2Go's trusted devices have.

- Tenable. (n.d.). *CVE-2025-54792*. Retrieved December 28, 2026, from <https://www.tenable.com/cve/CVE-2025-54792><br>
  **Used for:** Checking that a known attack on a similar app, posing as another device, does not work here.

## Keeping this list up to date

When you add a library, or rely on a new standard, article or documentation page, add it here in the same
pull request with a sentence on what it was used for. Version numbers are those of the code for Way2Go 0.6.0.
