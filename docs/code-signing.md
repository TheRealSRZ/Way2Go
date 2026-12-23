# Windows code signing

Way2Go's Windows releases are to be signed through the free
[SignPath Foundation](https://signpath.org/) program for open-source projects. The public policy is
at <https://way2go.fyi/code-signing-policy> (source: `website/src/pages/code-signing-policy.astro`).

No certificate or private key is ever stored in this repository or in GitHub Actions. The release
workflow sends unsigned files to SignPath and gets signed files back, after a maintainer approves
each request.

## What gets signed

| Artifact configuration | Files signed | Built by |
| --- | --- | --- |
| `app` ([.github/signpath/app.xml](../.github/signpath/app.xml)) | `way2go.exe`, `way2go_bridge.dll` | `flutter build windows` |
| `installer` ([.github/signpath/installer.xml](../.github/signpath/installer.xml)) | `Way2Go-Setup-x64.exe` | Inno Setup, from the signed app |

Both check that each file says product name `Way2Go` and the pubspec version (for example
`0.1.0+1`). `way2go.exe` gets these from `app/windows/runner/Runner.rc`, `way2go_bridge.dll` from
`app/rust/build.rs`, and the installer from `app/windows/installer/way2go.iss`. The release
workflow checks all three before anything is sent to SignPath.

Third-party files (Flutter engine, plugin DLLs, Visual C++ runtime) are not signed by Way2Go.
Android APKs are signed with Way2Go's own release key and do not go through SignPath.

## How a signed release runs

1. Push a `v*` tag. The workflow builds Windows and Android.
2. The Windows job uploads the app folder and sends it to SignPath. **Approve the request in
   SignPath** (you get an email). The job waits up to 4 hours.
3. The job builds the portable zip and the installer from the signed app, then sends the
   installer. **Approve the second request.**
4. The draft release gets the signed files, and its notes say they are signed.

Builds that are not from a tag, and every build until the secret and variable below exist, skip
signing. They also have no installer and no WinGet manifests, only the portable zip: from 0.3.1 an
installer is only published signed. Both come back by themselves with the first signed release; add
the installer to the download table in `.github/release/notes-intro.md`, `README.md` and the button on
the website then.

## One-time setup after SignPath accepts the project

1. Install the SignPath GitHub App on `TheRealSRZ/Way2Go`
   if SignPath asks for it, and connect the repository as the project's trusted build system
   (GitHub.com).
2. In SignPath, check that the project has artifact configurations `app` and `installer` with the
   XML from `.github/signpath/`, and a `release-signing` policy with manual approval.
3. Create an API token for a CI user that may submit to that policy.
4. In GitHub, **Settings > Secrets and variables > Actions**:
   - Secret `SIGNPATH_API_TOKEN`: the API token.
   - Variable `SIGNPATH_ORGANIZATION_ID`: the organization ID from SignPath.
   - Only if SignPath used other names: variables `SIGNPATH_PROJECT_SLUG` (default `Way2Go`),
     `SIGNPATH_SIGNING_POLICY_SLUG` (default `release-signing`),
     `SIGNPATH_APP_CONFIGURATION_SLUG` (default `app`) and
     `SIGNPATH_INSTALLER_CONFIGURATION_SLUG` (default `installer`).
5. Update the status note on the code signing policy page once the first signed release is out.
