Way2Go sends files and folders between Windows and Android over your own Wi-Fi or phone hotspot, with post-quantum encryption and no cloud. This is an early release: please [report problems](https://github.com/TheRealSRZ/Way2Go/issues).

> **Update every device.** Way2Go 0.2 and later do not connect to Way2Go 0.1, in either direction, because 0.1's verification code was too weak. A 0.1 device still shows up in the list, but transfers with it stop with a message to update. Sending to a device for the first time needs 0.2.1 or later on both devices, or a scan of the receiving device's QR code. Install this version on both.

### Download

| Device | File |
| --- | --- |
| Windows 10 or 11 (64-bit) | `Way2Go-windows-x64-portable.zip`: unzip it to a folder of your own, then open `way2go.exe` |
| Android 7.0 or newer | `Way2Go-android-universal.apk`, or the smaller `Way2Go-android-arm64.apk` for most current phones |

{{WINDOWS_NOTE}}
- **Android:** allow your browser or file manager to install apps when asked. Transfers keep running in the background, with a notification; allow notifications when asked.
- **Check a download:** compare its SHA-256 with `SHA256SUMS.txt`, or verify where it was built with `gh attestation verify <file> --repo TheRealSRZ/Way2Go`. Step by step, and why antivirus tools may still warn: [release safety](https://github.com/TheRealSRZ/Way2Go/blob/main/docs/release-safety.md).
- **Code signing policy:** how releases are built, signed and approved is at [way2go.fyi/code-signing-policy](https://way2go.fyi/code-signing-policy).
