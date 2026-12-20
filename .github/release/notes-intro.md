Way2Go sends files and folders between Windows and Android over your own Wi-Fi or phone hotspot, with post-quantum encryption and no cloud. This is an early release: please [report problems](https://github.com/TheRealSRZ/Way2Go/issues).

### Download

| Device | File |
| --- | --- |
| Windows 10 or 11 (64-bit) | `Way2Go-Setup-x64.exe` (installer) or `Way2Go-windows-x64-portable.zip` |
| Android 7.0 or newer | `Way2Go-android-universal.apk`, or the smaller `Way2Go-android-arm64.apk` for most current phones |

- **Windows:** the installer is not code-signed yet, so Windows may say "Windows protected your PC". Choose **More info**, then **Run anyway**. The installer lets Way2Go receive on private networks only.
- **Android:** allow your browser or file manager to install apps when asked. Keep Way2Go open while a transfer runs.
- **Check a download:** compare its SHA-256 with `SHA256SUMS.txt`, or verify where it was built with `gh attestation verify <file> --repo TheRealSRZ/Way2Go`.

