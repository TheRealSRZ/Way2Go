# Changelog

All notable changes are documented here. This file is updated from Conventional Commit titles.

## 0.6.1

Version 0.6.1 makes Way2Go safer: it fixes nearly everything a security review of 0.6.0 found. The review
found nothing critical or high, but please update all your devices. Nothing changes in how you use Way2Go, and it works with
devices that have 0.6.0 down to 0.2.1.

**Windows:** quit Way2Go, unzip this version into the folder of the old one, replacing its files, and
open `way2go.exe`. In the same folder, Windows Firewall does not ask again. You can delete `dartjni.dll` there,
which is no longer needed.

### Security

The numbers are those of the
[threat model](https://github.com/TheRealSRZ/Way2Go/blob/main/docs/threat-model.md#5-findings-and-their-status).

- A device on the same network can no longer fill the home screen with "needs another version" notices
  (W2G-32).
- **Codes match** ignores taps in the first half second, as **Accept** does, so a stray tap cannot trust a device.
  A double click on **Accept** no longer cancels the transfer (W2G-33).
- A sender can no longer leave this device "busy" by breaking off after a damaged file (W2G-35), or find out
  before you accept whether a certain file is in the save folder (W2G-36).
- Way2Go never replaces its identity without asking, and settings changed quickly one after the other all count
  (W2G-37).
- Windows: Way2Go loads its libraries only from its own folder and from Windows (W2G-38), and stops if an attack
  makes it jump to unexpected code (Control Flow Guard, W2G-29).
- Android: connections are no longer written to the system log (W2G-39). On Android 12 and newer, other apps cannot
  draw over Way2Go (W2G-40). An app that shares a file and never delivers it no longer holds up others.
- More kinds of files that can run code are pointed out, such as `.ppkg`, `.udl` and `.wcx`.
- Pairing links to addresses on the internet are refused. Nobody waits longer than 3 minutes for an answer.
- Command line: stops if a link names another fingerprint than `--expect` (W2G-43).
- Releases are built with a fixed Rust version and only with packages that match the lockfiles (W2G-34, W2G-41).
- [way2go.fyi](https://way2go.fyi) tells browsers to use only https (W2G-42), and says in
  [`security.txt`](https://way2go.fyi/.well-known/security.txt) how to report problems.

### Fixed

- **Reset identity** works after Android has lost its key, and Windows' secure storage can no longer keep Way2Go
  from starting.
- File names of more than about 240 bytes are shortened instead of failing.
- Windows: sending the same files again right after a broken transfer no longer fails now and then with "Access is
  denied".

### Changed

- The Windows zip no longer holds `dartjni.dll`, which was never used.
- Updated the Android build plugin to 9.5.3, Guava to 33.8.0 and the website's build tools.

## 0.6.0

Version 0.6.0 keeps the dates of your files, skips files that are already there, can accept files from
devices you choose without asking, and can hide a device on public Wi-Fi. It works with devices that have
0.5.0 down to 0.2.1. Keeping dates and skipping files before they are sent need the new version on both
sides.

**Windows:** quit Way2Go, unzip this version into the folder of the old one, replacing its files, and
open `way2go.exe`. In the same folder, Windows Firewall does not ask again.

### Added

- Files keep the date they were last changed, so received photos sort by when they were taken or edited
  and not by when they arrived. On Android this includes files you pick or share from other apps, if that
  app tells the date.
- **Accept files automatically** for a trusted device you choose, under **Settings > Trusted devices**. It is
  off for every device until you turn it on. Way2Go still asks about text, about programs, scripts and similar
  files, and when storage space is getting low, and a PIN still counts.
- **Hide this device**, in Settings, for public Wi-Fi: nearby devices no longer see its name or fingerprint.
  You can still send. Devices you trust can send to you if they know the address, and others while your QR code
  is on screen. Hidden is not undetectable: that some device uses this address can still be seen.
- Command line: `receive --visible-to <fingerprint>` hides from everyone but that device.

### Changed

- A file that is already in the save folder with the same name and content is not saved a second time as
  `photo (1).jpg`, up to 1 GB per file (256 MB from a device you do not trust, whose files can still get a
  second copy if the disk is slow to answer). Between devices that trust each other, such files are not
  even sent. Both sides show them as already there.
- A sender that stopped in the middle can start again at once, without hearing that the other device is busy.

### Security

- Windows: files from devices you do not trust are marked as downloaded, so that SmartScreen and Office's
  Protected View check them when you open them (W2G-28). Drives formatted as FAT or exFAT cannot store the mark.
- Every connection now uses a new throwaway certificate, so a device can no longer be recognised by it.
- If the settings cannot be read, Way2Go starts hidden and accepts nothing automatically until you have
  checked them.

### Fixed

- A device you removed from the trusted ones could come back if its name changed at the same moment.
- Two changes saved at the same moment could get in each other's way.

## 0.5.0

Version 0.5.0 sends the same files or text to several devices at once, and remembers groups of devices you
often send to. Only the sending device needs it: it works with devices that have 0.4.1 down to 0.2.1.

**Windows:** quit Way2Go, unzip this version into the folder of the old one, replacing its files, and
open `way2go.exe`. In the same folder, Windows Firewall does not ask again.

### Added

- Send to several devices at once: choose **Several devices** below the list, tick them, and pick files,
  a folder or text once. Each device still gets its own encrypted transfer and accepts for itself, so one
  that declines, is slow or asks for a PIN does not hold up the others. One page shows how each of them
  is doing, with **Cancel all** and a button to try the failed ones again. Codes of devices you do not
  trust yet come up on that page one after another.
- Groups: save devices you often send to together under a name, such as Family. One tap on the group
  sends to everyone in it. If someone is not nearby, Way2Go shows who before anything is sent. A group
  does not make its devices trusted. Groups are in Settings too.

### Changed

- Transfers to different devices run side by side, up to four at once, instead of all waiting in one
  line. Several transfers to the same device still go one after another.
- Sending to several devices gives one notification at the end instead of one for each device.

## 0.4.1

Version 0.4.1 gives the Windows app a layout that uses the whole window, and shows more about what
Way2Go does. On Android nothing changes. It works with devices that have 0.4.0 down to 0.2.1.

**Windows:** quit Way2Go, unzip this version into the folder of the old one, replacing its files, and
open `way2go.exe`. In the same folder, Windows Firewall does not ask again.

### Changed

- Windows: Way2Go uses the whole window. In a wide window, devices, transfers and facts about this PC
  stand next to each other instead of in one narrow column, and so do the settings, the QR code page
  and the pages for sending and receiving. A narrow window, phones and tablets look as before.
- Windows: the history is a table in a wide window, with a search, a filter for sent and received, and
  totals for each device.

### Added

- Windows: the home page of a wide window shows what is otherwise hidden: the networks and addresses
  of this PC, the port and multicast group, whether Windows Firewall lets others send to it, its
  fingerprint, where received files go, who can send, the encryption, what others on the network can
  see, and what the internet is used for.

## 0.4.0

Version 0.4.0 can send to devices without Way2Go, through their browser, and sends text, links and many
small files. It works with devices that have 0.3.3 down to 0.2.1. Sending text and the faster way to
send small files need the new version on both sides.

**Windows:** quit Way2Go, unzip this version into the folder of the old one, replacing its files, and
open `way2go.exe`. In the same folder, Windows Firewall does not ask again.

### Added

- Send files to someone without Way2Go, such as on an iPhone or a Mac: choose **Send to a browser**, and
  they scan a QR code or type an address and an access code. You see who opened the page and what they
  downloaded. Several files can be downloaded as one ZIP, and a download that breaks off can carry on.
  The connection is encrypted, but this is weaker than sending from app to app, because a browser
  cannot check who it is talking to. The browser shows a warning for that reason, and Way2Go explains
  it. `way2go-cli share` does the same from the command line.
- Send text and links: choose **Write text**, or share text to Way2Go from another Android app. The
  receiver sees it only after tapping **Accept**, and can copy it or open a link after seeing which site
  it leads to. Way2Go never saves the text, and keeps it out of the history and notifications.
- A warning before you accept files that can run code: programs, scripts, Android apps, Office files
  with macros and disk images, and above all files that pose as something else, such as
  `invoice.pdf.exe`.
- Android 17: Way2Go asks for the permission to use the local network, and explains what to do if it is
  missing. Older versions of Android do not ask.

### Changed

- Many small files arrive much faster, because they travel together. In a test with 10 ms of delay on
  the network, 1,000 files of 20 KB took 0.2 seconds instead of 9.
- The camera and QR code libraries on Android are up to date (CameraX 1.7.0 and ZXing 3.6.0).

## 0.3.3

Version 0.3.3 fixes one medium and two low security problems, found in a review of 0.3.2. Please update,
above all on Windows. It works with devices that have 0.3.2, 0.3.1, 0.3.0 or 0.2.1.

**Windows:** quit Way2Go, unzip this version into the folder of the old one, replacing its files, and
open `way2go.exe`. In the same folder, Windows Firewall does not ask again.

### Security

- Windows: received files can no longer end up in the folder Way2Go itself runs from, where Windows
  could load them as part of the program. Before, that was possible if the zip was unpacked into the
  folder for received files, or into a folder inside it, and you accepted a transfer from someone who
  aimed at that. If the two were the same folder, received files now go to `Way2Go` in Documents
  (W2G-25).
- The list of files in a transfer always shows how a file name ends, so a long name can no longer hide
  that a file is a program (W2G-26).
- Way2Go only answers devices nearby. Connections from the internet, which can reach a phone on mobile
  data or a PC without a router, are closed without an answer (W2G-27).

## 0.3.2

Version 0.3.2 fixes the notifications during and after a transfer, on Windows and Android. It works
with devices that have 0.3.1, 0.3.0 or 0.2.1.

**Windows:** quit Way2Go, unzip this version into the folder of the old one, replacing its files, and
open `way2go.exe`. In the same folder, Windows Firewall does not ask again.

### Added

- Windows: a notification with a progress bar shows during a transfer. Turn it off in Settings together
  with the others, under **Notifications**.
- Android: Settings says when notifications are off, and opens Android's page to change that.

### Fixed

- Windows and Android: the notification at the end of a transfer now also shows while Way2Go is open.
  Before, it showed only with another app or window in front.
- Android: the notifications during and after a transfer pop up. Before, they only appeared in the list.
  If you had changed how these two notify you in Android's settings, set that again.
- Android: the first transfer after installing no longer loses its notifications while Android asks
  whether to allow them.
- Windows: notifications carry Way2Go's name and logo. Windows lists Way2Go in Settings, System,
  Notifications.

## 0.3.1

Version 0.3.1 speaks Mandarin, is a much smaller download on Android, and stays smooth during large
transfers. It works with devices that have 0.3.0 or 0.2.1.

**Windows:** there is no installer for now, only the portable zip, because the files are not
code-signed yet. If you installed Way2Go before, quit it, uninstall it in **Settings > Apps**, then unzip
this version and open `way2go.exe`. Your settings, history and trusted devices stay. Windows Firewall
asks once more: allow Way2Go on private networks.

### Added

- Way2Go speaks Mandarin, in simplified Chinese (简体中文). It follows the language of your phone or PC,
  or choose it in Settings under **Language**.
- Android: a message shows that Way2Go is getting large files ready after you pick them.

### Changed

- Android: the download is less than half the size. Android unpacks the app when it installs it, so
  the installed app takes some more space than before.
- Windows: the download is a little smaller.
- Transfers with thousands of files, and very fast ones, no longer make the app stutter. Progress bars
  move smoothly, and speed and time left are easier to read.
- The page of a transfer shows its percentage in large numbers at the top, and lists every file
  instead of the first 200.
- Android: Way2Go asks for the highest refresh rate of the screen, for smoother scrolling.
- Windows: verification codes are shown in letters of one width, so they are easier to compare.

### Removed

- The Windows installer, until releases are code-signed.

### Fixed

- Android: copies of files you picked to send stayed in the app's cache and kept using up storage. They are
  now deleted after the transfer, and those of older versions when Way2Go starts.
- Progress that arrived late could make a cancelled transfer look as if it was still running.

## 0.3.0

Version 0.3.0 makes sending quicker and easier: share or drag files straight to Way2Go, queue several
transfers, keep receiving on Windows with the window closed, and use the app in Bahasa Melayu.

It works with devices that still have 0.2.1. With 0.2.0, the rule from 0.2.1 below still counts.

### Added

- Android: share files to Way2Go from any app. Choose **Share**, then **Way2Go**, then pick a device.
- Windows: drag files and folders from File Explorer onto the Way2Go window, then pick a device.
- Transfer queue: pick more files while something is still sending, and they wait for their turn.
  The new **Sending** page shows every transfer with its progress. A failed one does not hold up the
  rest, and can be tried again on its own or together with the others.
- Trying again uses the address the other device has now, if it changed.
- Windows: Way2Go can keep running in the notification area, next to the clock, when you close its
  window, so the PC can still receive files. It asks the first time; change it in Settings.
- Windows: notifications for incoming files, codes to compare and finished transfers while another
  window is in front. Settings has a switch for them.
- Android: a notification tells you when a transfer has ended while Way2Go is in the background.
- A short guide on first start explains connecting, checking the code, permissions and Windows
  Firewall. Skip it if you like, and find it later in Settings under **How Way2Go works**.
- Way2Go can tell you when a new version is out. This is off until you turn on **Check for new
  versions** in Settings. It then asks GitHub about once a day, which shows GitHub your IP address but
  nothing about your files or devices. **Check now** asks once. Way2Go never downloads or installs
  updates itself.
- Way2Go speaks Bahasa Melayu. It follows the language of your phone or PC, or choose one in Settings
  under **Language**. On Android 13 and newer, Android's own language setting for the app works too.

### Changed

- Starting a second transfer no longer cancels the one that is running.
- Windows: opening Way2Go while it is already running shows the running window.
- Android: QR codes are read by open-source libraries (CameraX and ZXing) instead of Google's ML
  Kit, so the app no longer contains Google's usage reporting.
- Android: a newer APK now always installs over an older one, whichever of the two downloads you pick.
- Windows: the installer accepts `/FIREWALL=keep` for silent installs, which leaves the firewall rules
  as they are.

### Security

- Way2Go treats what other Android apps share as untrusted: it reads only content the other app
  hands over, never its own private files, cleans the names, and sends nothing until you pick a
  device.
- The **Accept** button waits half a second each time Way2Go comes to the front, so a stray click
  cannot accept an offer.

### Fixed

- Settings showed version 0.1.0 under About.
- Long texts and large text are no longer cut off on small phones.

## 0.2.1

Version 0.2.1 fixes the problems found in a security review of 0.2.0, and explains when Windows
Firewall blocks receiving.

**Update both devices.** The first time this version sends to a device, that device needs 0.2.1
too, or its QR code scanned. Devices you already trust keep working with 0.2.0.

### Security

- The first time you send to a device, Way2Go now shows the verification code on both screens and
  waits for you to tap **Codes match, send**. File names, your PIN and the files leave your device
  only after that. Before, only the receiving side was asked. Not needed for trusted devices or
  after scanning a QR code. `way2go-cli send` asks the same question.
- The accept screen always belongs to one offer, and its buttons ignore taps in the first half
  second, so an offer that appears under your finger is not accepted by accident.
- Devices can no longer keep asking: after 5 questions from one address, or 20 in total, that you
  did not accept, further ones are refused for a minute.
- **Only accept from trusted devices** now turns other devices away before their offer is read.
- The warning about a device using a trusted device's name also recognises look-alike letters,
  invisible characters and nicknames.
- The receiver limits how long a request may take and uses much less memory to check large offers.
  Only an offer you accept can replace an interrupted transfer.
- Android releases are signed in a separate step that no build code can reach.

### Changed

- If the files do not fit, the receiver now sees the offer with a note that there is not enough
  space, and the sender is told after the receiver has answered.
- The privacy page and README now say that the Google library which reads QR codes on Android has
  its own usage reporting. Way2Go itself still never contacts the internet.

### Fixed

- Windows: Way2Go now tells you when Windows Firewall is what keeps other devices from sending to
  the PC, and shows the steps to allow it. Before, a phone could see the PC but only got "could not
  reach", most often with the portable version, or on a phone hotspot, which Windows treats as a
  Public network.
- Windows: the "set this network to Private" message no longer shows when Way2Go is already allowed
  on Public networks.

## 0.2.0

Version 0.2 is about security and reliability.

**Update both devices.** Way2Go 0.2 does not connect to Way2Go 0.1, in either direction, because
0.1's verification code was too weak (see Security). A 0.1 device still shows up in the device
list, but sending to it or receiving from it stops with a message to update Way2Go, instead of
hanging. Install 0.2 on every device you use.

### Security

- The verification code is new for every connection. In 0.1 it depended only on the two devices'
  public identities, so an attacker on the same network could prepare a pair of fake identities
  in advance whose codes would match. Now both devices add a fresh random value that the other
  side cannot predict, so matching codes really mean nobody is in between. Details in
  [docs/crypto.md](docs/crypto.md) and [docs/threat-model.md](docs/threat-model.md).
- Trusted devices: compare the code once and tap **Codes match, trust this device**. After that
  Way2Go checks that device's identity for you, shows a trusted badge, and never sends to another
  device at the same address. Rename or remove trusted devices in Settings.
- If a device uses a trusted device's name with a different identity, Way2Go warns you and does
  not send to it.
- New setting **Only accept from trusted devices**: offers from anyone else are declined without
  asking.
- Received files are checked more strictly. Names that disguise their type (such as a hidden
  right-to-left mark that makes `gpj.exe` look like `exe.jpg`), look-alike slashes and dots,
  Windows device and short names, and folders whose names differ only in upper and lower case
  are refused. Way2Go never writes through a link or junction in the save folder and still never
  replaces an existing file.
- The receiver limits how many connections one address can hold, and locks out PIN guessing
  more strongly.
- Discovery is rate limited: floods of fake devices cannot fill the device list or slow the app
  down, replies cannot be used to flood other devices, and a device can no longer hide another
  by announcing its identity first.
- Release builds are harder to tamper with: every build step is pinned to an exact version, each
  release job gets only the permissions it needs, Android APKs may only ask for a reviewed list of
  permissions, and Windows checks that the bundled Microsoft runtime is signed by Microsoft. How
  to check a download: [docs/release-safety.md](docs/release-safety.md).

### Reliability

- Interrupted transfers between two 0.2 devices pick up where they stopped: Wi-Fi roaming, a
  restarted hotspot or a phone pausing the app no longer means starting over. The sender keeps
  trying for about two minutes and shows that it is reconnecting; the receiver keeps the partial
  file for 10 minutes. Every file is still checked with SHA-256 before it is saved.
- The receiver checks for free space before asking you, and the sender sees "not enough space"
  instead of a transfer that fails halfway.
- Partial files are deleted when a transfer is cancelled, and leftovers from a crash are cleaned up
  on the next start.
- A transfer whose connection silently dies now fails after a minute instead of hanging.
- Way2Go follows network changes on its own: turn on a hotspot, switch Wi-Fi or plug in a cable,
  and devices appear within a few seconds, without restarting the app.
- Phone and PC hotspots are found more reliably, and mobile data and VPN connections are no
  longer used for discovery, so searching for devices never costs mobile data.
- The network scan is sized to the network: small hotspot networks are scanned completely, large
  ones are limited, and a scan always ends within seconds.
- The home screen explains when devices may not reach each other: a Windows network set to
  Public, no Wi-Fi or hotspot at all, or a network that keeps devices apart (client isolation).
  See [docs/networking.md](docs/networking.md).
- New **Receive files** switch in Settings: turn receiving off and other devices can neither find
  this one nor send to it. You can still send.
- If this device's identity cannot be read (for example after restoring a backup onto a new
  phone), Way2Go says so and offers **Try again** or **Reset identity**, instead of quietly
  making a new one that trusted devices would no longer recognise.

### Android

- Transfers keep running with the screen off or the app in the background, with a progress
  notification. A transfer offer that arrives in the background shows a notification that opens
  Way2Go, where you check the code and accept.
- Way2Go asks for permission to show notifications when the first transfer starts.
- Received photos, videos and music show up in the gallery and other apps straight away.
- App data, including the device's identity, is no longer included in backups or copied to a new
  phone. The background service cannot be started by other apps, and APKs are signed with APK
  Signature Scheme v2 and v3.

### Windows

- The installer adds its firewall rule through the Windows Firewall API instead of running a
  hidden `netsh` command, which behaviour-based antivirus tools can mistake for malware.
- The installer offers **Install for me only**, which needs no administrator rights (and adds no
  firewall rule). After setup Way2Go always starts as the signed-in user.
- The home screen says when Windows treats the network as Public, which stops other devices from
  sending to the PC, and how to set it to Private.
- Windows releases are ready to be signed through the SignPath Foundation once the project is
  accepted. See the [code signing policy](https://way2go.fyi/code-signing-policy).
- The Windows installer now asks before it adds the firewall rule for private networks.
- `way2go_bridge.dll` and the installer now report the product name and version, like
  `way2go.exe`.

### Privacy

- The receive PIN is kept in the system's secure storage (Android Keystore, Windows DPAPI). A PIN
  saved in plain text by 0.1 is moved there on first start. If a PIN cannot be read back,
  receiving is turned off rather than left open.
- History can keep entries forever, for 30 days or for 7 days.
- A device with receiving turned off marks itself as not receiving and accepts no connections.
- What the app stores, where, and how to delete it: [docs/app-storage.md](docs/app-storage.md).

## 0.1.0

First public release.

- New look: the W-path logo and the deep teal and mint palette in the app, its Android and
  Windows icons (with an Android 13 themed icon) and the website.
- Settings page on Windows and Android: device name, where received files go, an optional
  receive PIN, light or dark theme, and transfer history on or off.
- History page: files and folders sent and received, the other device's name, and whether each
  transfer finished. Only a short summary is kept, on the device, and it can be cleared.
- A device never lists itself and refuses its own address or pairing code.
- PCs with VirtualBox, Hyper-V, VMware, WSL or Docker adapters show their Wi-Fi address in
  pairing codes, and the network scan skips those adapters.

- Discovery: signed UDP hellos over multicast (224.0.0.168:52020) with unicast replies, direct
  probes for typed IP addresses, a subnet scan and `way2go://` pairing links for QR codes.
- Encrypted transfers over the post-quantum channel: accept or decline prompt, parallel uploads,
  SHA-256 check before saving, cancel from either side, optional PIN, safe file names, and never
  overwriting existing files.
- `way2go-cli` for trying discovery and transfers between two PCs.

- Rust core with post-quantum secure channel: TLS 1.3 restricted to X25519MLKEM768, hybrid
  Ed25519 + ML-DSA-65 device identities, TLS-exporter channel binding and verification codes.
- Flutter app skeleton for Android and Windows, connected to the core through flutter_rust_bridge.
- Astro website skeleton, CI for the core, app, Android, Windows and website.
