# v0.2 physical test matrix

A checklist for testing a v0.2 release candidate on real devices before it is published. Fill in
**Result** (pass, fail, n/a) and **Notes** (what you saw, times, error text) as you go. Automated
tests in CI cover the protocol and file-system rules; this list covers what only real devices,
networks and operating systems can show.

**Devices**

- **PC:** Windows 11, AMD Ryzen 5 5600G, Wi-Fi and Ethernet.
- **Phone:** vivo V40, Android 16.
- **Old phone or PC with Way2Go 0.1.0** for the compatibility rows (section 10). Keep one 0.1.0
  copy, such as the 0.1.0 portable zip on a second PC or the 0.1.0 APK on another phone.

**Legend**

- **NV** in the ID: never verified on a real device. That is every v0.2 feature, and also the
  phone hotspot with mobile data off, which v0.1 described but never tested.
- PC→phone: the PC sends, the phone receives. Phone→PC: the other way round.
- Sizes: **S** one small file (a photo, under 10 MB); **L** one file of 1 GB or more (a video);
  **F** a folder with many files (at least 1,000 files in a few nested folders, such as a photo
  library or a source code folder).
- Rows without NV test v0.1 features, but run them on the v0.2 build too: the secure channel
  changed under them.
- Unless a row says otherwise: both devices on the home router's Wi-Fi (N1), Windows network
  set to Private, first contact already done and the other device trusted, no PIN, receiving on.

**Networks**

| Id | Network |
| --- | --- |
| N1 | Home router Wi-Fi: PC and phone both on Wi-Fi |
| N2 | Phone hotspot with **mobile data off**: the vivo runs the hotspot, the PC joins it |
| N3 | PC on Ethernet, phone on the router's Wi-Fi (same router) |
| N4 | N1 or N2 with the Windows network set to **Public** instead of Private |
| N5 | Router guest network or client isolation turned on, if the router has it (both devices on it) |

Before starting: note the release tag or commit, how the PC version was installed, and the free
space on both devices.

## 1. Installing

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| I1 NV | Download the portable zip in Edge, unzip, run `way2go.exe` | SmartScreen may warn ("More info", "Run anyway"). Defender raises no detection. On first receive, Windows asks to allow it through the firewall; tick **Private** only | | |
| I2 NV | Signed releases only (no installer before that): run `Way2Go-Setup-x64.exe`, choose **Install for all users** (admin), keep the firewall box ticked | UAC prompt once. Licence page shown. Installs to Program Files. Way2Go starts after setup **not** elevated (Task Manager, Details, "Elevated" column = No) | | |
| I3 NV | After I2: open `wf.msc`, Inbound Rules, rule "Way2Go" | One rule, program `...\way2go.exe`, inbound, allow, profile **Private** only. No `netsh` or PowerShell window appeared during setup | | |
| I4 NV | Uninstall (Settings, Apps) after I2 | App removed, the "Way2Go" firewall rule is gone. `%APPDATA%\Way2Go\Way2Go` may remain (expected) | | |
| I5 NV | Run the installer again, choose **Install for me only** | No UAC prompt. No firewall option offered. Installs under the user's profile. Receiving works after allowing the Windows firewall prompt | | |
| I6 NV | `way2go.exe`, `way2go_bridge.dll` and the installer: right-click, Properties, Details | Product name Way2Go, same version on all three, company, description and copyright filled in | | |
| I7 NV | Upload the installer, the zip and both APKs to VirusTotal (optional) | Note any detections and engine names, for a false-positive report | | |
| I8 NV | Fresh install of `Way2Go-android-arm64.apk` on the vivo (uninstall any old copy first) | Android asks to allow the browser or file manager to install apps. Play Protect may offer to scan: the scan finds nothing. No warning about high-risk permissions | | |
| I9 NV | App info for Way2Go on the vivo, Permissions | Only Camera (asked when the QR scanner opens), Notifications (asked at the first transfer) and Nearby/network access. No SMS, contacts, location, storage or accessibility | | |
| I10 NV | Update the phone from 0.1.0 to 0.2 by installing the 0.2 APK over it | Installs as an update (same signing key), keeps settings, history and identity | | |
| I11 NV | `gh attestation verify <file> --repo TheRealSRZ/Way2Go` and SHA-256 against `SHA256SUMS.txt` for each download | Both pass ([release-safety.md](release-safety.md)) | | |

## 2. Discovery and basic transfer on each network

For each row: open Way2Go on both, check each device appears in the other's list (note how many
seconds), then send S in the given direction.

| Id | Network and direction | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| D1 | N1, PC→phone | Both list each other within about 5 s. File arrives, SHA-256 checked, history entry on both | | |
| D2 | N1, phone→PC | Same as D1 | | |
| D3 NV | N2 (hotspot, mobile data off), PC→phone | Both list each other (multicast, or the automatic scan within about 15 s). File arrives. No mobile data used (data stays off) | | |
| D4 NV | N2, phone→PC | Same as D3. If Windows marked the hotspot Public, see N4 rows first | | |
| D5 NV | N3 (PC on Ethernet, phone on Wi-Fi), PC→phone | Both list each other. File arrives | | |
| D6 NV | N3, phone→PC | Same as D5 | | |
| D7 NV | N4 (Windows network Public), phone→PC | Installed for all users: PC home screen shows "Windows treats this network as Public..." with steps and **Open network settings**. Sending to the PC fails with a clear error, no hang | | |
| D7a NV | N4, portable zip in a new folder, cancel the Windows firewall prompt, phone→PC | PC home screen shows "Windows Firewall is blocking Way2Go..." with steps naming the **Public** box. **Open Windows Security** opens Windows Security | | |
| D7b NV | After D7a: follow the steps on the PC, then phone→PC | Hint disappears within 15 s (or on switching back to Way2Go). The file arrives, with the network still Public | | |
| D8 NV | N4, PC→phone | Sending from the PC still works | | |
| D9 NV | N4, then set the network to Private in Windows Settings | Hint disappears within 15 s (or on switching back to Way2Go). Phone→PC now works | | |
| D10 NV | N5 (client isolation), both directions | Devices likely do not appear. After about 20 s the client isolation hint shows. A send that fails says the device is unreachable. QR pairing does **not** help here (expected) | | |
| D11 NV | N1: turn on the vivo's hotspot while Way2Go is open, connect the PC to it, without restarting either app | Devices find each other on the new network within a few seconds | | |
| D12 NV | Phone with mobile data on and Wi-Fi off, PC elsewhere | Way2Go announces nothing over mobile data (the list stays empty, the "not on a network" hint shows) | | |
| D13 | N1: QR pairing. On the PC choose Pair with a QR code; scan it with the phone | Phone connects to the PC, no code comparison needed (QR pins the identity) | | |
| D14 | N1: type the PC's IP address on the phone | Phone finds the PC | | |

## 3. Sizes and directions

On N1 unless noted. Note the time and average speed.

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| T1 NV | S, PC→phone and phone→PC | Arrives, appears in the save folder with the same name | | |
| T2 NV | L (1 GB+), PC→phone | Arrives intact (compare SHA-256 on both: `Get-FileHash` on the PC, a file manager or `sha256sum` on the phone). Phone screen may turn off during the transfer | | |
| T3 NV | L, phone→PC | Same as T2 | | |
| T4 NV | F (1,000+ files, nested), PC→phone | Folder structure kept, all files present, count matches | | |
| T5 NV | F, phone→PC | Same as T4 | | |
| T6 NV | L on N2 (hotspot, mobile data off), both directions | Arrives intact | | |
| T7 NV | Send the same file twice to the same device | Second copy saved as `name (1).ext`; the first is untouched | | |
| T8 NV | Send L to the phone when it has less free space than the file | Sender sees "not enough space" (or similar) **before** the phone asks to accept. Nothing is written | | |
| T9 NV | PC→phone: a photo and a video | After arriving on the phone, they appear in the Gallery straight away (media scan) | | |

## 4. Verification codes and trusted devices

Start with no trust: on both devices remove each other in Settings, Trusted devices.

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| V1 NV | First contact, PC→phone, S | Both screens show the same 12-character code, and the phone shows no file names yet. Tap **Codes match, send** on the PC: now the phone shows the files. Accept, then tap **Codes match, trust this device** on both | | |
| V2 NV | Cancel, then send again without trusting (repeat V1 twice without trusting) | The code is **different** each time, and always the same on both screens | | |
| V3 NV | After trusting: send again PC→phone | Trusted badge on the device. No code to compare ("Way2Go checks its identity for you") | | |
| V4 NV | Same as V1–V3 phone→PC | Same | | |
| V5 NV | Trusted devices page: rename (nickname), then remove a device | Nickname shown in the list. After removing, the next transfer asks to compare codes again | | |
| V6 NV | Identity change: trust the phone on the PC, then on the phone Settings, Reset identity (or reinstall the app with data cleared) | PC shows "Identity changed" for that device and does not send to it until it is removed and verified again | | |
| V7 NV | **Only accept from trusted devices** on, then send from an untrusted device | Offer declined without asking; the sender sees a clear refusal | | |
| V8 NV | Same setting on, send from a trusted device | Accepted as usual | | |
| V9 NV | First contact, but tap **Cancel** on the sender instead of confirming | The code disappears from the receiver; the receiver never saw a file name | | |
| V10 NV | First contact, but decline on the receiver while the codes are shown | The sender says it was declined within a few seconds | | |
| V11 NV | First contact by QR code | No code to confirm on the sender; the offer appears at once | | |
| V12 NV | First contact, new version to a device still on 0.2.0 | The sender asks to update the other device or scan its QR code. With the QR code the transfer works. 0.2.0 to the new version works as before | | |

## 5. PIN

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| P1 NV | Set a PIN on the phone, send PC→phone with the right PIN | Accept prompt shown after the PIN; file arrives | | |
| P2 NV | Wrong PIN | Clear "wrong PIN" error on the sender, no prompt on the phone | | |
| P3 NV | 5 or more wrong PINs in a row | "Too many wrong PINs. Wait a minute, then try again." Right PIN refused until the lockout ends | | |
| P4 NV | Restart the phone app (and reboot the phone) | PIN still required; the PIN is not shown anywhere in Settings | | |
| P5 NV | Upgrade with a 0.1 PIN: set a PIN in 0.1.0, install 0.2 over it | PIN still works after the upgrade. On the PC: `%APPDATA%\Way2Go\Way2Go\settings.json` no longer contains the PIN | | |
| P6 NV | PIN set on the PC, phone→PC | Same as P1–P3 | | |

## 6. Receive switch

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| R1 NV | Turn **Receive files** off on the phone | Home screen says receiving is off. The phone disappears from the PC's list within about 16 s. A send by IP or QR fails clearly | | |
| R2 NV | With receiving off, send phone→PC | Sending still works | | |
| R3 NV | Turn receiving back on | Phone reappears on the PC; PC→phone works | | |
| R4 NV | Same on the PC (R1–R3) | Same | | |

## 7. Interruptions and resume

Use L so there is time to interrupt. Each row in both directions where it says so.

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| X1 NV | PC→phone: turn the **phone's** Wi-Fi off mid-transfer for 30 s, then on | Sender shows a Reconnecting/Waiting state, then continues from where it stopped (not from 0). File arrives intact (SHA-256) | | |
| X2 NV | Phone→PC: turn the phone's Wi-Fi off for 30 s | Same as X1 | | |
| X3 NV | Turn the **PC's** Wi-Fi off for 30 s (N1), both directions | Same as X1 | | |
| X4 NV | Keep Wi-Fi off for more than 2.5 minutes | Sender gives up with a clear error. Receiver drops the partial file within 10 minutes; no `.way2go-part` left in the save folder | | |
| X5 NV | Phone→PC and PC→phone: lock the phone screen during the transfer, wait 2 minutes | Transfer keeps running. Progress notification visible on the lock screen | | |
| X6 NV | Same with Way2Go sent to the background (home button, open another app) for 5 minutes | Transfer keeps running (foreground service notification). vivo battery manager does not kill it; if it does, note the battery setting | | |
| X7 NV | Phone in the background, PC sends a new offer | Phone shows a notification; tapping it opens Way2Go with the accept prompt and code | | |
| X8 NV | N2: turn the hotspot off for 30 s mid-transfer, then on again | PC reconnects and the transfer resumes, or fails clearly if the hotspot changes address | | |
| X9 NV | Cancel mid-transfer from the sender, then from the receiver | Both sides show cancelled. No `.way2go-part` file left in the save folder | | |
| X10 NV | Force-stop the receiving app mid-transfer, open it again an hour later | `.way2go-part` file left by the crash is deleted on start (after an hour) | | |
| X11 NV | Unplug the PC's Ethernet mid-transfer (N3) for 30 s | Same as X1 | | |

## 8. File system safety

These are covered by automated tests; on devices, check the cases a user can actually set up.

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| F1 NV | On the PC, in the save folder, make a junction: `mklink /J Photos C:\Temp` (cmd, no admin needed). Send a folder named `Photos` phone→PC | Transfer refused with a clear error. Nothing is written to `C:\Temp` | | |
| F2 NV | PC→phone: a file whose name hides its type with a right-to-left override. Make it in PowerShell: `New-Item ("invoice" + [char]0x202E + "gpj.exe")` | Offer refused with a clear error; nothing is written | | |
| F3 NV | Delete the save folder while Way2Go is open, then receive | Folder is recreated and the file arrives | | |

## 9. Android specifics

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| A1 NV | First transfer after a fresh install | Android 16 asks for notification permission. Declining still lets transfers run | | |
| A2 NV | During a transfer | Ongoing progress notification that pops up once, when files start to move; it goes away when the transfer ends | | |
| A3 NV | Settings, Apps, Way2Go, Battery: default (not unrestricted) | X5 and X6 still pass; note if vivo needed "Allow background activity" | | |
| A4 NV | Android Settings, Google, Backup, or a phone-to-phone copy | Way2Go's data is not included (identity stays on this phone) | | |
| A5 NV | Received files location | `Downloads/Way2Go` (or the chosen folder), visible in the Files app | | |

## 10. Compatibility with Way2Go 0.1.0

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| C1 NV | 0.1.0 device and 0.2 device on N1 | They still see each other in the device list | | |
| C2 NV | 0.2 sends to 0.1.0 | Clear error asking to update both devices to 0.2. No hang, nothing sent | | |
| C3 NV | 0.1.0 sends to 0.2 | 0.1.0 shows its "incompatible device" error. No hang. 0.2 shows no prompt | | |

## 11. Storage and privacy

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| S1 NV | History: set "Keep entries for" to 7 days; check older entries | Entries older than 7 days disappear when the History page opens | | |
| S2 NV | Clear history | Asks first, then the list is empty | | |
| S3 NV | Unreadable identity on the PC: close Way2Go, copy `%APPDATA%\Way2Go\Way2Go\flutter_secure_storage.dat` aside, overwrite it with junk bytes, open Way2Go | A page says the identity cannot be used, with **Try again** and **Reset identity**. No new identity is made without asking. Restore the copy afterwards (or reset and re-trust) | | |
| S4 NV | Look inside `settings.json`, `trusted.json`, `history.json` on the PC | No PIN, no secret keys, no file paths or IP addresses in history | | |
| S5 NV | Uninstall on the phone | App data and identity gone; received files stay | | |

## 12. Hardening checks (being added in v0.2)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| H1 NV | While a transfer runs, a second device sends to the same receiver | Second sender gets "busy" quickly; the first transfer is not disturbed | | |
| H2 NV | Receiving while a port scanner or many connections hit the PC from one address (optional, for example `nmap -p 52020` from another PC) | Receiving from other devices keeps working | | |

## 13. Sending from other apps (v0.3)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| Q1 NV | Phone: share one photo from the Gallery to Way2Go, with Way2Go closed | Way2Go opens with "1 item ready to send". Picking the PC sends it with its real name | | |
| Q2 NV | Phone: share several photos and a video while Way2Go is already open on Settings | The running Way2Go comes to the front on its home screen (only one Way2Go in the recent apps) | | |
| Q3 NV | Phone: share a 1 GB+ video | "Getting 1 item ready…" with a moving bar, then ready. **Don't send** during the copy stops it | | |
| Q4 NV | Phone: share a web page or text from the browser | "No files in that share", nothing else happens | | |
| Q5 NV | Phone: after Q1, open Way2Go again from the recent apps | The old share does not come back | | |
| Q6 NV | Phone: after Q1 to Q3, Settings, Apps, Way2Go, Storage | The cache does not keep the shared files once they were sent | | |
| Q7 NV | PC: drag a file, then a folder, then several of both from File Explorer onto Way2Go | "Drop to send with Way2Go" while dragging, then "ready to send". Picking the phone sends them; the originals stay | | |
| Q8 NV | PC: drag text from a browser onto Way2Go | Not accepted | | |
| Q9 NV | PC: drop files while an offer from the phone is on screen | The offer stays; the files wait on the home screen | | |
| Q10 NV | Phone: pick files the old way (device first) | File picker opens as before | | |

## 14. Transfer queue (v0.3)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| U1 NV | While L is sending, send two more files to the same device | They wait on the **Sending** page and go one after the other. The receiver is asked for each | | |
| U2 NV | Untrusted device: queue three transfers, confirm the code for the first | The other two do not ask to compare the code again | | |
| U3 NV | Queue one file each to two devices, the first with Way2Go closed | The first fails, the second still goes out. **Try again** works once Way2Go is open there | | |
| U4 NV | Remove one from the queue, then cancel the running one | The removed one never starts; the next one starts after the cancel | | |
| U5 NV | Phone: queue three files, lock the screen after the first starts | All three arrive (receiver trusted and accepting). The notification says how many wait | | |

## 15. Notification area and notifications (v0.3)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| B1 NV | PC: close the window for the first time | Asks "Keep Way2Go running?". The answer is remembered and shown in Settings | | |
| B2 NV | PC: keep it running, then send from the phone | A notification without file names. Clicking it opens the accept prompt; **Accept** works after half a second | | |
| B3 NV | PC: click the icon next to the clock, then right-click it | The window opens. The menu shows Open and Quit | | |
| B4 NV | PC: hide a maximised window, then open it | It comes back in front, still maximised | | |
| B5 NV | PC: quit from the menu during a transfer | Asks once. **Quit and stop** ends it and the phone shows it was cancelled | | |
| B6 NV | PC: start Way2Go again while it is hidden | The running window comes to the front. No error about the port | | |
| B7 NV | PC: restart File Explorer in Task Manager | The icon comes back | | |
| B8 NV | PC: sign out, or run the installer, while it is hidden | Sign-out is not held up. Setup offers to close Way2Go, and it ends | | |
| B9 NV | PC: uninstall while it is hidden | Asks you to quit Way2Go first; **Retry** then works | | |
| B10 NV | Phone: a transfer ends with the screen off | "Finished transfers" notification. The lock screen does not show the device name. Gone after opening Way2Go | | |

## 16. First-time guide (v0.3)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| G1 NV | New install, first start, phone and PC | The guide opens. After **Skip** or the last page it does not come back | | |
| G2 NV | Update from 0.2.1 | No guide. It opens from Settings, **How Way2Go works** | | |
| G3 NV | An offer arrives, or files are shared, during the guide | The offer opens on top. Shared files close the guide and wait on the home screen | | |
| G4 NV | PC with Windows Firewall blocking Way2Go: the permissions page | Shows the steps and a button to the right settings page | | |

## 17. Update notices (v0.3)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| N1 NV | New install, watch traffic for `api.github.com` for a while | No request | | |
| N2 NV | Turn on **Check for new versions**, then restart Way2Go | One request at most; none again within 24 hours | | |
| N3 NV | **Check now** with the switch off, online | Says it is up to date, or names the new version | | |
| N4 NV | **Check now** on a hotspot without mobile data | Says it could not reach GitHub, within about 10 seconds | | |
| N5 NV | **See what's new** on the phone and the PC, once a newer version is out | The browser opens way2go.fyi/changelog. **Dismiss** hides the card until the next version | | |

## 18. QR scanner on Android (v0.3)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| K1 NV | Allow the camera and scan the code on the PC | The preview is upright and the file picker opens after the scan | | |
| K2 NV | Deny the camera, then **Allow camera**; block it, then **Open settings** | Clear text each time. Pasting the link always works | | |
| K3 NV | Rotate the phone, switch apps, and open the scanner while another app uses the camera | The preview recovers. The camera indicator goes off after leaving the page | | |

## 19. English and Bahasa Melayu (v0.3)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| M1 NV | Choose Bahasa Melayu in Settings | Every screen changes at once and stays Malay after a restart | | |
| M2 NV | PC: then open the menu next to the clock, and receive an offer with the window hidden | Menu and notification are in Malay | | |
| M3 NV | Phone: change Way2Go's language in Android's settings and return | Way2Go follows. Changing it in Way2Go shows up in Android too | | |
| M4 NV | Largest text size on the phone, in Malay | Nothing is cut off | | |

## 20. Updating and stores (v0.3)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| W1 NV | Phone: install the 0.3.0 universal APK over the 0.2.1 arm64 one | Updates in place; trusted devices and settings stay | | |
| W2 NV | PC: `winget install --manifest <folder>` with the release's manifests | Installs without questions or admin rights | | |
| W3 NV | PC: silent install with `/ALLUSERS /FIREWALL=keep` over an install with the rule | The firewall rule is still there | | |

## 21. Mandarin, size and smoothness (v0.3.1)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| R1 NV | Choose 简体中文 in Settings, phone and PC | Every screen changes at once and stays Chinese after a restart. On the PC all characters have the same style and weight | | |
| R2 NV | Phone: choose Chinese for Way2Go in Android's settings and return | Way2Go follows. Android's notification settings for Way2Go are in Chinese | | |
| R3 NV | Phone: install the 0.3.1 arm64 APK over 0.3.0 | Updates in place and starts; settings and trusted devices stay | | |
| R4 NV | PC: quit and uninstall an installed 0.3.0, unzip 0.3.1 and open it | Settings, history and trusted devices are still there. Windows Firewall asks once | | |
| R5 NV | Send a folder with 1,000 or more photos, and scroll the list on the receiving device meanwhile | Scrolling stays smooth and the percentage rises steadily | | |
| R6 NV | Phone: pick a video of 1 GB or more | "Getting files ready…" shows until it starts. After sending, the cache size in Android's app info is small again | | |
| R7 NV | Phone: Developer options, **Show refresh rate**, then scroll in Way2Go | The highest rate of the screen (120 Hz on the vivo V40), unless battery saver is on | | |

## 22. Transfer notifications (v0.3.2)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| N1 NV | PC: send and receive a file of 1 GB or more with Way2Go in front, then with another window in front | A notification with a moving progress bar pops up without a sound. When the transfer ends it goes away, and another one with a sound says how it ended | | |
| N2 NV | PC: close the progress notification during a transfer | It stays away until the next transfer. The one at the end still comes | | |
| N3 NV | PC: click a notification while the window is hidden | Way2Go opens | | |
| N4 NV | PC: turn off **Notifications** in Way2Go's settings during a transfer | The progress goes away, and nothing shows at the end | | |
| N5 NV | Phone: send and receive a large file with Way2Go open, then with another app open | A silent notification with progress pops up when files start to move. Another one with a sound pops up at the end | | |
| N6 NV | Phone: first transfer after a fresh install, a small file. Allow notifications only after it has arrived | The notification about the end shows after allowing | | |
| N7 NV | Phone: turn off Way2Go's notifications in Android, then open Way2Go's settings | **Notifications** says they are off. Tapping it opens Android's page | | |

## 23. Received files and the program's folder (v0.3.3)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| F1 NV | PC: unzip Way2Go into `Downloads\Way2Go` and open it | Settings shows `Documents\Way2Go` as the folder for received files. Choosing `Downloads\Way2Go` is refused | | |
| F2 NV | PC: choose the folder that holds the unzipped Way2Go folder, then send it a folder of the same name as Way2Go's | The transfer fails, and nothing was added next to `way2go.exe`. Other folders arrive | | |
| F3 NV | Send a file whose name is longer than 100 characters | The accept screen shows how the name begins and ends | | |

## 24. Many small files (v0.4.0)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| SF1 NV | Phone to PC and back: a folder of 1,000 photos or notes under 1 MB | Every file arrives once, in the right subfolder; much faster than with 0.3.3 | | |
| SF2 | The same folder with 0.3.3 on one side, in each direction | Works as before, at the old speed | | |
| SF3 NV | Turn Wi-Fi off for 10 seconds halfway | It carries on, and no file is missing or there twice | | |
| SF4 | Cancel halfway, once on each side | Both screens say so, and no `.way2go-part` file is left | | |

## 25. Text and links (v0.4.0)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| TX1 NV | Phone: share a web page from the browser to Way2Go, choose the PC, accept there | The PC shows the site's name in full. **Open link** opens it, and nothing opens before that | | |
| TX2 NV | **Write text** on the PC, send it to the phone | The phone asks first and says only how long the text is. Its notification does not show the text | | |
| TX3 | **Copy** on Android 13 or newer | Android's preview hides the text | | |
| TX4 | Send text to a device with 0.3.3 | The sender is told that the other device needs a newer Way2Go | | |
| TX5 | Leave a received text unread and get another offer | The text is still on the home screen, and gone after Way2Go is closed | | |
| TX6 | Write text, press Back, open **Write text** again | The text is still there | | |

## 26. Sending to a browser (v0.4.0)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| WB1 NV | iPhone, Safari: scan the code, go past the warning, download one file, then all as a ZIP | The app's text matches what Safari shows. Both downloads open | | |
| WB2 NV | Mac or PC: type the address and access code in Safari, Firefox and Edge | The page opens, and files with Malay and Chinese names keep them | | |
| WB3 NV | Android as sender: 1 GB with the screen off | The download finishes | | |
| WB4 NV | Windows as sender on a Public, then a Private network | On Public the app says why the page cannot be opened. On Private it opens | | |
| WB5 | Press Back during a download | Way2Go asks first. After **Stop sharing** the address no longer answers | | |
| WB6 | Turn Wi-Fi off and on during a download | The browser can carry on where it stopped | | |
| WB7 | Leave the page unused for 30 minutes | Way2Go says that sharing has ended | | |

## 27. Android 17's local network permission (v0.4.0)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| LN1 NV | Android 17: install Way2Go new and open it | Android asks once, not on top of another question. After **Allow**, devices appear | | |
| LN2 NV | Choose **Don't allow** | A card on the home screen explains it, and its button asks again. After a second refusal it opens the settings | | |
| LN3 | Take the permission away in the settings while Way2Go is open, then return | The card is there, and gone again once it is allowed | | |
| LN4 | Update from 0.3.3 on Android 17 | Devices still appear, or the card explains what to allow | | |
| LN5 NV | Android 16 or older | No question and no card | | |

## 28. Files that can run code (v0.4.0)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| RF1 NV | From a device that is not trusted: `setup.exe` and a photo | A red warning says that 1 file can run code. The file is marked and first in the list | | |
| RF2 | The same from a trusted device | The warning is calmer, and still there | | |
| RF3 | A file named `invoice.pdf.exe` from a device that is not trusted | Marked as posing as something else, and **Accept** does not stand out | | |
| RF4 | Only photos | No warning | | |

## 29. QR scanner after the library update (v0.4.0)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| QU1 NV | Android: scan a pairing code in good light, in the dark with the torch, and from an angle | It is read as quickly as with 0.3.3, and the picture is upright | | |

## 30. Wide windows on Windows (v0.4.1)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| WW1 NV | Open Way2Go at its first size, maximise it, then make it as narrow as it goes | Three columns, then one like before. Nothing is cut off | | |
| WW2 NV | Compare **Network** on the home page with `ipconfig` | The same networks and addresses. Adapters of WSL or Hyper-V are marked as virtual | | |
| WW3 NV | Switch the network from Private to Public, and wait 15 seconds | **Windows Firewall** changes, and the help appears | | |
| WW4 | Turn Wi-Fi off, then on | It says that there is no network, then shows the address again without a restart | | |
| WW5 | Send several files at once | **Transfers** shows the running one and the ones that wait, then all of them under **Recent** | | |
| WW6 | History: search for a file and for a device, then choose **Received** | Only what matches. The totals stay those of the whole history | | |
| WW7 | Text at 150 % in Windows, in Malay and in Chinese | Fewer columns if there is no room, and no text is cut off | | |

## 31. Several devices at once (v0.5.0)

Needs three devices, such as a PC, a laptop and a phone.

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| SD1 NV | Phone: choose **Several devices**, tick two trusted devices, pick a 1 GB video | Both are asked at once and receive side by side. Both files are intact | | |
| SD2 NV | The same with two devices that are not trusted yet | One code after the other on the same page. Each matches the device it names, and the second appears only after the first was confirmed or skipped | | |
| SD3 NV | One of three declines, one does not answer, one accepts | The one that accepts gets the files right away. The page says what happened to the others, and **Try 2 again** asks both again | | |
| SD4 NV | Phone: send to two devices, then lock the screen | Both transfers finish. One notification while it runs and one at the end | | |
| SD5 NV | Phone: after SD3, look at the storage Way2Go uses, then remove the failed ones | The copy of the files goes only once no device needs it any more | | |
| SD6 NV | Save two devices as a group, restart Way2Go, tap the group | It sends to both after picking the files | | |
| SD7 NV | Close Way2Go on one device of the group, wait until it leaves the list, tap the group | Says who is not nearby, and sends only after **Send to 1 device** | | |
| SD8 NV | One device has 0.4.1, another 0.3.3 | Files arrive on both. Text says that the older one cannot show it | | |
| SD9 NV | Time a 1 GB file to one device, then to two at once on the same Wi-Fi | About twice as long in all, not much more | | |

## 32. Dates, copies, automatic accepting and hiding (v0.6.0)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| DT1 NV | Phone→PC and PC→phone: send old photos and a folder | The date changed is that of the original, and the phone's gallery sorts them by it | | |
| DT2 NV | Phone: share a photo from the gallery, pick one with the file picker, and pick one from a cloud app while offline | The first two keep their date. For the last one, "preparing" closes within about 10 seconds after the picker is done | | |
| MW1 NV | Windows, NTFS: receive a `.docx` and a small `.exe` from a device that is not trusted, then open them | **Properties** shows that the file came from another computer. Word opens Protected View, and Windows warns before the program | | |
| MW2 NV | The same from a trusted device, and with a FAT or exFAT stick as the save folder | Files arrive without the mark, and no error | | |
| SK1 NV | Trusted devices: send **F** twice | The second time takes moments, all files say that they are already there, and there are no `(1)` copies | | |
| SK2 NV | Change one file in the folder, keep its size, send again | Only that file is sent, and it is saved under a new name | | |
| SK3 NV | Android: send a file again that another app put in the save folder | It is not saved twice, or a numbered copy appears if Android does not let Way2Go read it. Nothing is lost | | |
| SK4 NV | Close the sending app by force while it compares a large file, open it, send again | The receiver asks again at once, no "busy" | | |
| AA1 NV | Turn on **Accept files automatically** for the phone, send photos with the PC's window open, minimised and in the notification area | They are saved without a question, and a notification says so | | |
| AA2 NV | Phone receives automatically with Way2Go open, in the background and with the screen locked | Saved, or a notification asks to open Way2Go. Nothing is lost | | |
| AA3 | From that device: send text, an `.apk`, and a file that leaves under 1 GB free | Way2Go asks each time | | |
| AA4 | Remove trust, trust the device again | The switch is off | | |
| HM1 NV | Hide the PC, look at the phone's list, scan from the phone, enter the PC's address on a phone that is not trusted | Gone within 16 seconds, not found, "unreachable" | | |
| HM2 NV | Send to the hidden PC from a trusted phone by address | It works | | |
| HM3 NV | Hidden: open the QR code page and scan it with a device that is not trusted, close the page while files arrive | The transfer finishes. A second one after that does not connect | | |
| HM4 NV | Hidden: restart Way2Go, change Wi-Fi, turn a hotspot on | Still hidden each time | | |
| HM5 NV | Choose **Show this device** | Back in the other list within a few seconds | | |
| CO1 NV | One device with 0.5.0, one with 0.6.0, both directions | Files arrive as before | | |

## 33. Hardening after the review of v0.6.0 (v0.6.1)

| Id | Test | Expected | Result | Notes |
| --- | --- | --- | --- | --- |
| SR1 NV | Windows: unzip over the old version, start `way2go.exe`, send and receive a 1 GB file, drop files on the window | Everything as before. The identity and trusted devices are still there | | |
| SR2 NV | Android 12 or newer: open Way2Go with a floating app (chat bubble, screen filter) on screen | The floating app disappears while Way2Go is in front, and comes back after | | |
| SR3 NV | Android: update from 0.6.0, then share a photo, a folder's worth of photos and a link to Way2Go | Same identity and trusted devices. All shares arrive | | |
| SR4 | Both: when the code appears, tap **Codes match** as fast as possible, then double click **Accept** | The first tap within half a second does nothing. The transfer runs | | |
| SR5 | Settings: turn **Receive files**, **Only accept from trusted devices** and **Keep history** off and on quickly | All three end as last tapped, also after a restart | | |

## Sign-off

| Item | Result | Notes |
| --- | --- | --- |
| Release tag or commit | | |
| Every NV row run at least once | | |
| Rows that failed, with issue links | | |
| Tested by and date | | |
