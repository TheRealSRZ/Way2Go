# What the Way2Go app stores

Way2Go keeps a small amount of data on the device it runs on. It has no accounts, servers,
analytics, crash reports or ads, and it contacts nothing on the internet unless you turn on
**Check for new versions** or press **Check now**; see [Update checks](#update-checks). This page
lists everything the Flutter app (Windows and Android) stores, where, and how it is protected.

## Where

| Platform | App folder (`<app>` below) | Secure storage |
| --- | --- | --- |
| Android | The app's private files folder, `/data/user/0/fyi.way2go.app/files`. Other apps cannot read it. | `shared_prefs/FlutterSecureStorage.xml` in the app's private data, encrypted (see below). |
| Windows | `%APPDATA%\Way2Go\Way2Go` for the signed-in Windows user. | `flutter_secure_storage.dat` in the same folder, encrypted with DPAPI. |

## What

| What | Where | Contents | Protection |
| --- | --- | --- | --- |
| Identity keys | Secure storage, `way2go.identity.v1` | The device's Ed25519 and ML-DSA-65 secret keys, as one opaque blob. | Secure storage. Never written anywhere else, never logged. |
| Receive PIN | Secure storage, `way2go.receive-pin.v1` | The PIN senders must enter, if one is set. | Secure storage. Never in `settings.json`, never shown on screen after it is set, never logged. |
| Identity record | `<app>/identity.json` | This device's fingerprint (public). | App folder. Lets Way2Go notice that an identity existed but can no longer be read. |
| Settings | `<app>/settings.json` | Device name, folder for received files, whether a PIN is set (not the PIN), theme, language (`system`, `en`, `ms` or `zh`), history on/off and how long to keep it, receiving on/off, "Only accept from trusted devices", "Hide this device", whether the first-time guide was seen, "Check for new versions" (off unless turned on). Used on Windows only: what closing the window does (ask, keep running, quit) and notifications on/off. | App folder. |
| Update checks | `<app>/updates.json` | When Way2Go last asked GitHub for the newest version, the version number it got, and the version whose card you dismissed. Does not exist until the first check. | App folder. |
| Trusted devices | `<app>/trusted.json` | For each device the user verified: its fingerprint (public), the name it last gave, a nickname if the user set one, its kind (phone, tablet, PC), when it was verified, and whether its files are accepted automatically (an entry without that means no). At most 100. | App folder. Verification codes are never stored. |
| Groups | `<app>/groups.json` | For each group the user made: its name, and for each device in it the fingerprint (public), the name it had when it was added and its kind. At most 20 groups of 50 devices. Does not exist until the first group is saved. | App folder. Being in a group does not make a device trusted. |
| History | `<app>/history.json` | For each finished transfer: time, sent or received, the other device's name and kind, the name of the first file or folder and how many others there were ("Trip and 3 more"), number of files, how many of them the receiving device had already, total size and how it ended. For text only that it was text: not what it said, nor how long it was. For someone who downloaded with a browser, one entry with the kind of browser as the name, such as "Safari (iPhone)". At most 200 entries, kept forever, 30 days or 7 days as the user chooses. | App folder. Never file paths, IP addresses or fingerprints. Can be turned off and cleared. |
| Shared files (Android) | The app's private cache, `cache/shared` | Copies of files another app shared to Way2Go, needed because Android gives only short-lived access to the originals. Each copy gets the date of its original, if the other app tells it within a few seconds. | Other apps cannot read it. Deleted when the transfer is over or turned down, or when you stop sharing with a browser; anything left is deleted the next time Way2Go starts. |
| Picked files (Android) | The app's private cache, `cache/file_picker` | Copies of files you picked to send, made by the file picker because Android gives no path to the originals. Each copy gets the date of its original, if Android tells it within a few seconds. | Other apps cannot read it. Deleted when the transfer is sent, cancelled or removed from the list, or when you stop sharing with a browser; anything left is deleted the next time Way2Go starts. Up to 0.3.0 they stayed. |
| Received files | The folder chosen in Settings (default `Downloads/Way2Go`; `Documents/Way2Go` if Way2Go itself was unzipped there) | The files. While a file is arriving it is named `*.way2go-part`; partial files are deleted if the transfer fails or is cancelled. A file that is there already, with the same name and contents, is not saved a second time. A saved file keeps the date of the original. On Windows, files from a device that is not trusted carry the Mark of the Web, which says only that they came from another computer. | Ordinary files, readable like any download. |

Held in memory only, never saved: the list of nearby devices and their IP addresses, verification
codes, the queue of transfers with the paths of files being sent, where each received file was saved, and
text. While you share with a browser, also the code, the page's certificate and key, and the address and
kind of each browser that opened the page. All of that is forgotten when sharing ends.

## Files accepted automatically

For a trusted device, you can turn on **Accept files automatically** on the **Trusted devices** page. It
is off until you do, and off again when you remove the device and trust it anew. Way2Go still asks
about:

- text;
- an offer with a program, a script or a similar file, or with a disguised name. Other kinds of files are
  not checked: an archive, a web page or an old Office file is saved like a photo;
- an offer that does not fit on this device, or would leave less than 1 GiB free;
- an offer that would end what another device is sending, or that comes while another one waits for
  your answer.

A PIN is still asked for, and turning trust or the switch off counts from that moment, also for an offer
that is on its way. It does not stop files that are arriving already; press **Cancel transfer** for that.

No page opens for such files: the home screen shows them until you have looked, and a notification says
when they have arrived, or that the transfer stopped early. Newer Android versions may not let Way2Go protect a transfer that starts while it
is in the background; a notification then asks you to open Way2Go.

## Hiding this device

With **Hide this device** on, Way2Go sends no discovery messages and does not scan the network. It
answers only devices you trust, someone whose offer you are looking at or whose files are arriving, and
anyone while your QR code is on screen. Everyone else gets no answer that says who you are; what is left
to see is that something with your IP address is on the network. Devices that already list this one drop it
within 16 seconds. When you send, the receiver learns this device's name as always.

- The setting is read before Way2Go opens its port, so a hidden device is hidden from the start. Who may
  scan the code is never saved: if Way2Go is closed while the QR code is on screen, only trusted devices
  get an answer next time.
- With **Only accept from trusted devices** on, the QR code lets in nobody else either.
- Someone you do not trust who sent you something can still get an answer for about 3 minutes after that
  transfer ended.
- If hiding fails or cannot be saved, the switch stays off and Way2Go says so. If a later change of who
  gets an answer fails, Way2Go lets in nobody and shows **Try again**.

## When the settings cannot be read

If `settings.json` is there but damaged or not readable, Way2Go cannot know whether this device was
hidden. It then uses its standard settings, hides this device, accepts nothing automatically until you
have opened the settings, and says so on the home screen. The file stays as it is until you change a
setting. A PIN still counts, because it is in secure storage; if that cannot be read either, receiving is
turned off, and the home screen says that too.

## Text and links

- **Text you send**, whether you write it, paste it or share it from another app, is in memory until it
  was sent, you cancel it, or you remove it from the list after it failed.
- **Text you receive** is in memory until you press **Done** or close its card on the home screen. Way2Go
  keeps the last 20, and closing Way2Go forgets them all.
- **The clipboard** gets text only when you press **Copy**. On Android, Way2Go marks it as sensitive, since
  it may be a password: Android 13 and newer then do not show it on screen. On Windows, the clipboard
  history (Windows key + V) may keep it if you turned that on. Way2Go reads the clipboard only when you
  press **Paste**.
- **A link** opens in your browser only when you press **Open link**. From then on the browser treats it
  like any page you visit.

## Language

Way2Go starts in the language of the phone or PC if that is English, Bahasa Melayu or Chinese, and in
English otherwise; Settings can fix one of them. The choice is in `settings.json`. Android 13 and newer
have a language setting for each app as well, so there Android also keeps the choice, and the two are
kept the same: a choice made in Android's settings counts when you return to Way2Go. History entries
hold names and numbers, not sentences, so they follow the language too.

## Notifications

Notifications are handed to Android or Windows, which can keep them in their own list until they are
cleared. They hold the other device's name, the number of files and, for an offer, the total size.
Never file names, folders, addresses or verification codes, and of text only that it is text. On Android the lock screen shows no
device name or numbers. On Windows, whether the lock screen shows notifications is a Windows setting.

Windows shows a notification only if it knows who sends it. So each time it starts, Way2Go writes its
name and the path of its logo to the registry, under
`HKEY_CURRENT_USER\Software\Classes\AppUserModelId\fyi.way2go.app`. This needs no administrator rights,
starts nothing and changes nothing else. If you delete Way2Go, you can delete that key too.

## How secure storage is protected

- **Android:** `flutter_secure_storage` 11 with its standard scheme. Each value is encrypted with
  AES-GCM under a random key; that key is wrapped by an RSA-OAEP (SHA-256) key generated inside
  the Android Keystore, which is hardware-backed on phones with a TEE. The wrapping key cannot be
  exported, so a copy of the app's files is useless without this phone.
  - The plugin's default of wiping all stored values when one cannot be decrypted
    (`resetOnError`) is turned **off**. Way2Go reports the problem instead of quietly making a new
    identity.
  - The plugin's Keystore-AES ("biometric") scheme is not used: on phones with a screen lock it
    asks for a fingerprint or PIN to read, and Way2Go must start and receive without a prompt.
- **Windows:** `flutter_secure_storage_windows` encrypts the whole store with DPAPI for the
  signed-in Windows user (`CryptProtectData`). Other Windows users, and copies of the file on
  another PC, cannot decrypt it. Programs running as the same user can, as with any per-user
  secret on Windows. The legacy Credential Manager mode is off.

## When secure storage cannot be read

This can happen after restoring a backup onto a new phone (the Keystore key is not in backups),
after copying the app folder to another PC, or if the store is damaged. Way2Go then:

- **Identity:** opens a page that says the identity cannot be used, with **Try again** and
  **Reset identity**. It never creates a new identity by itself, because devices that trusted
  this one would then see its identity change. Resetting asks for confirmation first. On Windows
  the storage plugin deletes a store it cannot decrypt, so the identity is gone either way; the
  `identity.json` record is how Way2Go still notices.
- **PIN:** if a PIN was set but cannot be read back, Way2Go turns receiving off and asks the
  user to set a new PIN, rather than receiving without one.

## Upgrading from 0.1

Way2Go 0.1 saved the receive PIN in `settings.json` in plain text. On first start, 0.2 moves it
into secure storage and rewrites `settings.json` without it. If secure storage cannot be written
at that moment, the PIN stays where it was (so receiving stays protected) and the move is tried
again on the next start. The old file content is replaced in place; Way2Go cannot guarantee that
the storage hardware has erased the old bytes, so users who set a PIN in 0.1 and care about this
can change their PIN after upgrading.

## The first-time guide

The guide opens by itself only on a new install, which Way2Go recognises by having just created its
identity while there was no `settings.json`. It then saves `{"v": 2, "guideSeen": false}`, so that
closing Way2Go before the guide is done with does not make the next start look like an update.
Finishing or skipping it sets `guideSeen` to `true`. A `settings.json` without that entry, or an
identity without a `settings.json`, comes from an older version and counts as seen. If the file
cannot be written, the guide still stays closed until Way2Go starts again.

## Trusted devices

A device becomes trusted only when the user compares the 12-character verification code on both
screens during a transfer and taps **Codes match, trust this device**. Codes can differ from one
connection to the next and are never stored. Sends to a trusted device require it to prove the
same fingerprint, so a different device at the same address is refused. If a device uses the name
of a trusted device with a different identity, Way2Go warns and does not send to it; the trusted
entry is only replaced after the user removes it and verifies again.

## What other devices learn

This goes only to devices on the local network (Wi-Fi or hotspot), never to the internet:

- Unless you [hide this device](#hiding-this-device). While receiving is on: this device's name, kind, fingerprint and Ed25519 public key, in
  discovery messages. With receiving off, it still announces its name and fingerprint when
  looking for others, but marks itself as not receiving and accepts no connections.
- When sending: the names, folders and sizes of the files on offer, then the files, over
  post-quantum TLS; or the text; and the PIN, if the receiver asks for one. A receiver Way2Go does not know yet
  gets only this device's name and kind until you have confirmed the verification code.
- When sharing with a browser: whoever has the code sees this device's name and the names, folders
  and sizes of the files, and can download them until you stop. Anyone nearby who connects without
  the code learns that Way2Go is sharing something, and this device's local addresses from the page's
  certificate. The browser stores one cookie, which it normally drops when it is closed and which is useless
  once sharing ends.

## Update checks

Way2Go asks the internet one question, and only when you want it to: which version is the newest?

- **When:** with **Check for new versions** on, when the app opens or comes back to the front, at
  most once every 24 hours, whether or not the last try worked. It is off until you turn it on.
  **Check now** asks once, right away, also while the switch is off. With the switch off and
  **Check now** not pressed, no request is made.
- **What is sent:** one HTTPS request to `api.github.com` for the description of Way2Go's newest
  release. GitHub sees your IP address and that something called "Way2Go" asks. The request does not
  include your version, your device, an identifier or anything about your files.
- **What comes back:** Way2Go reads only the version number, and only if it is three plain numbers.
  Texts and links in the answer are never shown or opened. Redirects are not followed, and an
  answer that is slow (10 seconds) or long (256 KB) is dropped.
- **What happens then:** if there is a newer version, the home screen and Settings say so. **See
  what's new** opens <https://way2go.fyi/changelog> in your browser; that address is fixed in the
  app. Way2Go never downloads or installs an update.

Builds made with `--dart-define=WAY2GO_UPDATE_CHECK=false`, meant for app stores that deliver updates
themselves, do not have this feature and never make the request.

## Logs

Way2Go writes no log files and its own code prints nothing, so no PINs, keys, file paths or
fingerprints reach a console or log. (On Windows, the secure-storage plugin prints its store's path
to the debug console if the store is damaged; release builds have no console to show it.)

## Removing everything

- **Clear history** in Settings or on the History page (asks first).
- **Trusted devices** in Settings: remove any device (asks first).
- **Android:** uninstalling removes the app folder and secure storage. Received files in
  `Downloads/Way2Go` stay until deleted.
- **Windows:** uninstalling may leave `%APPDATA%\Way2Go\Way2Go`; delete that folder to remove the
  identity, PIN, settings, trusted devices and history. Received files stay until deleted.
