# WinGet and F-Droid

How Way2Go gets into two app stores: **WinGet**, the package manager built into Windows, and
**F-Droid**, the store for open-source Android apps. Everything that can be prepared is in this
repository. Nothing is submitted automatically: the maintainer sends both by hand.

The rules below were read on 22 December 2026 from the pages listed under [Sources](#sources). They
change, so open the linked page again if a reviewer says something different.

| | WinGet | F-Droid |
| --- | --- | --- |
| When | Paused until releases are signed, see [below](#winget) | From about **20 June 2027** (see [below](#when-to-submit)) |
| Where | Pull request on GitHub, with your GitHub account | Merge request on GitLab, with a free GitLab account |
| What you send | 4 small text files, made by the release workflow | 1 text file, the "recipe" |
| Who builds | Nobody: WinGet downloads the installer from GitHub | F-Droid, from the source code |
| How long | No promised time. Automatic checks first, then a volunteer looks at it. After the merge, about an hour | No promised time. Of 40 new apps accepted in December 2026, half took under a month, the longest 7 months. After the merge, 1 to 2 days or more |
| Next versions | A new pull request each time | Found automatically from the version tag |

## WinGet

**Paused.** From 0.3.1 there is no Windows installer until it can be [signed](code-signing.md), and
these manifests install through it. The release workflow makes them again with the first signed
release. Do not submit 0.3.0 in the meantime: `winget` would offer an installer that later versions
do not have.

After this, people can type `winget install Way2Go.Way2Go`, and `winget upgrade` updates it.

### What is prepared

- [`packaging/winget`](../packaging/winget): the four manifests as templates. `{{VERSION}}`,
  `{{RELEASE_DATE}}` and `{{INSTALLER_SHA256}}` mark what changes with every release.
- [`packaging/winget/fill.sh`](../packaging/winget/fill.sh) fills them in from `SHA256SUMS.txt`. The
  release workflow runs it and keeps the result for 90 days as the **winget-manifests** artifact.

### What a WinGet install does

| | `winget install Way2Go.Way2Go` | with `--scope machine` |
| --- | --- | --- |
| Installs for | Only you, in your own Programs folder | Everyone, in Program Files |
| Administrator rights | Not needed | Windows asks |
| Firewall rule | None | None added; an existing one stays |

A silent install shows no pages, so nobody would see the box "Let devices on private networks send
files to this PC". Adding the rule anyway would change a security setting without asking, and WinGet's
reviewers look for apps that change settings unexpectedly. The manifest therefore passes
`/FIREWALL=keep`, which [the installer](../app/windows/installer/way2go.iss) understands from 0.3.0:
it adds no rule and removes none. Windows asks the first time Way2Go receives, Way2Go's home screen
shows the steps if something is blocked, and someone who ticked the box in the normal installer
keeps the rule when WinGet upgrades Way2Go.

Administrators who want the rule on many PCs can ask for it:
`winget install Way2Go.Way2Go --scope machine --override "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /ALLUSERS"`

`winget upgrade` also finds a Way2Go that was installed with the normal installer, and updates it in
the same place. It does not know about the portable zip.

### Submit it

Do this only after the draft release is **published**: the checks download the installer.

1. On GitHub, open **Actions > Release**, choose the run of the new tag, scroll down to **Artifacts**
   and download **winget-manifests**. Unzip it. Inside is a folder called `manifests`.
2. In VS Code, open `manifests/w/Way2Go/Way2Go/0.3.0/Way2Go.Way2Go.installer.yaml`. `ReleaseDate` is
   the day of the build: change it if you published on another day. Leave the hash alone.
3. Check it. Open **Terminal** as administrator once for the first line, then a normal one:

   ```powershell
   winget settings --enable LocalManifestFiles
   winget validate --manifest manifests\w\Way2Go\Way2Go\0.3.0
   winget install --manifest manifests\w\Way2Go\Way2Go\0.3.0
   ```

   Way2Go should install without questions and start from the Start menu. If you can, also try the
   last line with `--scope machine`, and uninstall in between. Turn the setting off afterwards with
   `winget settings --disable LocalManifestFiles`.
4. Open <https://github.com/microsoft/winget-pkgs/pulls> and search for "Way2Go", in case somebody else
   has already sent it.
5. Open <https://github.com/microsoft/winget-pkgs>, choose **Fork**, then **Create fork**.
6. In your fork, choose **Add file > Upload files** and drag the whole `manifests` folder onto the page.
   The list must show four files that start with `manifests/w/Way2Go/Way2Go/0.3.0/`, and nothing else.
7. Choose **Create a new branch**, then **Propose changes**. Use the title
   `New package: Way2Go.Way2Go version 0.3.0` and tick the boxes in the form that are true.
8. A bot asks you to accept Microsoft's contributor agreement (CLA). Read it and follow its
   instructions in a comment. Only you can do that, and only once.
9. Watch the pull request. If the label **Needs-Author-Feedback** appears, answer within 10 days, or a
   bot closes it.

The tool [wingetcreate](https://github.com/microsoft/winget-create) can replace steps 5 to 7:
`wingetcreate submit --prtitle "New package: Way2Go.Way2Go version 0.3.0" <the 0.3.0 folder>`. It asks
you to sign in to GitHub.

### What can go wrong

- **Antivirus.** WinGet scans the installer with several engines, installs it on a test PC and scans it
  again with Defender. A package that is flagged is refused, even if it is a false alarm. The installer
  is **not code signed**, which is allowed, but new unsigned files are flagged more often. Do the
  VirusTotal and Microsoft steps in [release-safety.md](release-safety.md) before submitting. If it is
  flagged anyway, send the file to <https://www.microsoft.com/wdsi/filesubmission> with a link to the
  pull request, and ask in the pull request to run the checks again once it is cleared.
- **Hash mismatch.** Never replace a file in a published release. Make a new version instead.
- **Questions you may get:** Is this the official download? (Yes: way2go.fyi links to the same GitHub
  releases.) Does it need the Visual C++ runtime? (No: `msvcp140.dll`, `vcruntime140.dll` and
  `vcruntime140_1.dll` are installed next to the app, and nothing else is needed.)

### Later versions

Repeat the steps with the new artifact and the title `Update: Way2Go.Way2Go to 0.3.1`. Your fork stays;
choose **Sync fork** first. One pull request holds one version. This could be automated, but it needs
a GitHub token that can write to your repositories, stored in this repository. For a few releases a
year, doing it by hand is safer.

## F-Droid

### When to submit

F-Droid wants an app to have been **developed in public for at least 6 months**. Way2Go's first commit
is from 20 December 2026, so that is 20 June 2027 if the repository was public from the start. There is
an exception for apps that "have some users" already, and you would have to show that. Asking early
mostly costs you and the volunteers time.

The wait is useful: it is enough to settle the signature question below, which cannot be changed later.

### Whose signature

Android installs an update only if it is signed with the same key as the installed app. F-Droid offers
two ways:

| | F-Droid's key | Way2Go's own key ("reproducible build") |
| --- | --- | --- |
| How it works | F-Droid builds and signs the app itself | F-Droid builds the app, compares it with our APK, and publishes **ours** if they are identical |
| Moving between GitHub and F-Droid | Uninstall first. The device then gets a new identity, and trusted devices, settings and history are gone | Just install over it |
| Work for us | None | Some now. Each release must match exactly, or F-Droid skips it |
| Changing later | Not possible without every F-Droid user reinstalling | |

**Recommended: Way2Go's own key.** F-Droid recommends it too. There is one more reason: Google is starting
to require that apps on ordinary Android phones come from registered developers, by app name and
signing key. One name with two keys is a problem there; F-Droid's team describes it in the issue listed
below. With one key everywhere, Way2Go registers once.

What has to happen in this repository first, in a later version:

1. The release workflow also builds APKs with `--split-per-abi --dart-define=WAY2GO_UPDATE_CHECK=false`,
   signs them like the others and publishes them, for example as `Way2Go-android-fdroid-arm64-v8a.apk`.
   They are separate files because F-Droid's build has no update check.
2. The workflow uses a fixed Rust version, the same as the recipe, instead of the newest one.
3. The APKs are signed with `apksigner` from build-tools 34. F-Droid's documentation says that signatures
   made by version 35 and later cannot be compared.
4. The recipe gets a `binary:` line for each build, and `AllowedAPKSigningKeys` (the value is in its
   comments, read from the published 0.2.1 APKs).
5. F-Droid's test pipeline compares the files. If only `baseline.prof` differs, F-Droid's page on
   reproducible builds has the fix. The recipe already builds in the same folder as GitHub Actions,
   because folder names end up inside the app.

### What is prepared

- [`packaging/fdroid/fyi.way2go.app.yml`](../packaging/fdroid/fyi.way2go.app.yml): the recipe. It builds
  one APK for each processor type from the source, with F-Droid's key for now. F-Droid's own checker
  (`fdroid lint`) finds nothing to complain about, but it has **not been test-built**.
- [`fastlane/metadata/android`](../fastlane/metadata/android): title, short and long description, "what's
  new", icon and screenshots, in English, and the texts in Malay and Chinese. F-Droid reads them from the release tag. The
  F-Droid app shows a new app under **Latest** only if it has all of this.
- The screenshots are the app's real screens with example devices and files, rendered on a computer.
  Replace them with ones from a real phone when the design changes: `1.png` to `4.png` in
  `en-US/images/phoneScreenshots`. Show nothing private in them.

### How Way2Go meets the rules

| Rule | Way2Go |
| --- | --- |
| Free licence, public source | GPL-3.0-or-later; Rust and Android libraries are under free licences too |
| No proprietary libraries | None from 0.3.0. Versions up to 0.2.1 contained Google's ML Kit, so they can never be on F-Droid. The scanner is now CameraX and ZXing, both Apache-2.0. CI looks for Play services, ML Kit and Firebase code in every build |
| No ready-made binaries in the source | None. F-Droid's scanner finds nothing in this repository. The Gradle wrapper's `.jar` is not in it. Cargokit can download ready-made Rust libraries, but only if a crate sets that up, and ours does not |
| Everything built from source | The Rust core and its AWS-LC cryptography are compiled during the build, with no ready-made parts on Android. Flutter's engine and libraries from Google's and Maven's repositories come ready-made, which F-Droid allows |
| Internet during the build | Used for Dart, Rust and Gradle packages, as in other Flutter and Rust recipes. Versions are fixed by `pubspec.lock` and `Cargo.lock` |
| No self-update | Way2Go never downloads or installs anything. The optional update check is left out of the F-Droid build (`WAY2GO_UPDATE_CHECK=false`) |
| Anti-features (F-Droid's warning labels) | None expected: no ads, tracking or paid services, and no server at all |
| Android version | 7.0 (API 24) or newer; it targets API 37 (Android 17) |
| Tags | `v0.3.0` and so on, which the recipe looks for |

### Version codes

Android and F-Droid order versions by a number, the version code. From 0.3.0 it is
**3000 + 10 x build number + a digit**, where the build number is the one after `+` in
`app/pubspec.yaml`:

| APK | Digit | For 0.6.0+11 |
| --- | --- | --- |
| armeabi-v7a | 1 | 3111 |
| arm64-v8a | 2 | 3112 |
| x86_64 | 3 | 3113 |
| universal | 4 | 3114 |

This also fixes a trap on GitHub. In 0.2.1 the arm64 APK had code 2003 and the universal one 3, so
moving from arm64 to a newer universal APK would have failed with "App not installed". Raise the build
number with every release, and never change the sum. The release workflow checks both.

### Submit it

1. Make a free account on <https://gitlab.com>. If GitLab asks for a phone number or credit card to run
   the checks, do not enter one: F-Droid says to leave a note in the merge request instead.
2. Open <https://gitlab.com/fdroid/fdroiddata> and choose **Fork**. Keep the fork **public**.
3. In the fork, create a branch called `fyi.way2go.app`.
4. In the folder `metadata`, choose **+ > New file** and name it `fyi.way2go.app.yml`. Paste the recipe,
   delete all comments, and follow the two steps at its top. Use the newest release, not 0.3.0. The
   commit hash is on GitHub under **Tags**; copy all 40 characters.
5. Commit, then open **Build > Pipelines**. F-Droid's computers now build the app. If a step is red,
   open it and read the end of the log.
6. When it is green, open a merge request to `fdroid/fdroiddata`, titled `New app: Way2Go`. Fill in the
   form. It asks what the app does, how it differs from similar apps (LocalSend is on F-Droid:
   mention post-quantum encryption, trusted devices with verification codes, and resuming), and
   whether you use reproducible builds.
7. Volunteers answer in the merge request. Reply there, usually with a small change to the recipe or
   to this repository.

**Be open about AI.** Much of Way2Go is written with an AI assistant, and the commits say so. F-Droid's
inclusion policy does not forbid that, and at least one app that said "most of the code is AI-generated"
was accepted in 2026, but its team is still discussing rules. Say it in the merge request, and say what
you tested yourself. The other well-known store of this kind, IzzyOnDroid, refuses such apps, so do not
submit Way2Go there.

### Later versions

Nothing to submit. F-Droid looks for new tags every day, copies the recipe for the new version and
builds it in its next round, so F-Droid users get a release some days after GitHub. Before each tag:

1. Raise the build number in `app/pubspec.yaml`.
2. Add "what's new" texts of at most 500 characters: `changelogs/<version code>.txt` for the digits 1, 2
   and 3, in `en-US`, `ms-MY` and `zh-CN` (three copies of the same text). The release workflow stops if one is
   missing.
3. If the Rust version changed, change it in the recipe on GitLab too. The Flutter version is read from
   `release.yml`.

If F-Droid finds a problem, it opens an issue or skips the version; its build log shows why.

## What to tell users about signatures

Until F-Droid publishes APKs with Way2Go's own signature, use this text on the website and in release
notes:

> Get Way2Go for Android from one place and stay with it. The APKs on GitHub and the app on F-Droid are
> signed with different keys, so Android will not update one with the other. To switch, uninstall Way2Go
> first. Your received files stay, but your other devices have to verify this phone again.

With Way2Go's own signature, this is enough: "The GitHub and F-Droid versions have the same signature,
so you can switch at any time."

For Windows: "`winget install Way2Go.Way2Go` installs the same file as the download on GitHub, and checks
its SHA-256. It is not code signed yet, so Windows may still warn."

## Checked and not checked

Checked here: the filled-in manifests against Microsoft's 1.28.0 schemas; the released 0.2.1 installer
and a test build of the changed one, silently, for one user and for all users, including upgrade and
uninstall, under Wine; the recipe with `fdroid lint`, F-Droid's schema and its source scanner; and the
recipe's preparation steps up to `flutter pub get`.

Not checked: `winget validate` and `winget install` on real Windows, the firewall behaviour (Wine has no
Windows Firewall), any Android build (there was no Android SDK), and whether F-Droid can reproduce our
APKs. The library list was read from build files, not from a finished Android build.

## Sources

WinGet:

- [Authoring manifests](https://github.com/microsoft/winget-pkgs/blob/master/doc/Authoring.md),
  [first contribution checklist](https://github.com/microsoft/winget-pkgs/blob/master/doc/FirstContribution.md),
  [validation](https://github.com/microsoft/winget-pkgs/blob/master/doc/Validation.md),
  [what the failure labels mean](https://github.com/microsoft/winget-pkgs/blob/master/doc/ValidationFailureGuide.md),
  [repository policies](https://github.com/microsoft/winget-pkgs/blob/master/doc/Policies.md) and
  [FAQ](https://github.com/microsoft/winget-pkgs/blob/master/doc/FAQ.md)
- [Installer manifest 1.28](https://github.com/microsoft/winget-pkgs/blob/master/doc/manifest/schema/1.28.0/installer.md) and
  [the schemas](https://github.com/microsoft/winget-cli/tree/master/schemas/JSON/manifests/v1.28.0)
- [Submitting](https://github.com/MicrosoftDocs/windows-dev-docs/blob/docs/hub/package-manager/package/repository.md) and
  [Microsoft's package policies](https://github.com/MicrosoftDocs/windows-dev-docs/blob/docs/hub/package-manager/package/windows-package-manager-policies.md)
- [LocalSend's manifest](https://github.com/microsoft/winget-pkgs/tree/master/manifests/l/LocalSend/LocalSend/1.19.1),
  a Flutter app with the same kind of installer

F-Droid (the source of the pages on f-droid.org/docs):

- [Inclusion policy](https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/Inclusion_Policy.md),
  [quick start guide](https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/Submitting_to_F-Droid_Quick_Start_Guide.md),
  [anti-features](https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/Anti-Features.md),
  [build metadata reference](https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/Build_Metadata_Reference.md),
  [reproducible builds](https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/Reproducible_Builds.md),
  [descriptions and screenshots](https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/All_About_Descriptions_Graphics_and_Screenshots.md) and
  [FAQ for developers](https://gitlab.com/fdroid/fdroid-website/-/blob/master/_docs/FAQ_-_App_Developers.md)
- [Contributing](https://gitlab.com/fdroid/fdroiddata/-/blob/master/CONTRIBUTING.md), the
  [merge request form](https://gitlab.com/fdroid/fdroiddata/-/blob/master/.gitlab/merge_request_templates/Default.md) and the
  [Flutter template](https://gitlab.com/fdroid/fdroiddata/-/blob/master/templates/build-flutter.yml)
- Recipes of Flutter apps that also build Rust:
  [LocalSend](https://gitlab.com/fdroid/fdroiddata/-/blob/master/metadata/org.localsend.localsend_app.yml),
  [Night Drop](https://gitlab.com/fdroid/fdroiddata/-/blob/master/metadata/app.nightdrop.yml),
  [Wormhole](https://gitlab.com/fdroid/fdroiddata/-/blob/master/metadata/eu.heili.wormhole.yml) and
  [Aria](https://gitlab.com/fdroid/fdroiddata/-/blob/master/metadata/com.poppingmoon.aria.yml)
- [Google's developer registration, F-Droid's discussion](https://gitlab.com/fdroid/admin/-/issues/599), the
  [discussion on AI](https://gitlab.com/fdroid/admin/-/issues/641), an
  [accepted app that disclosed AI-written code](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/52107) and
  [IzzyOnDroid's policy](https://izzyondroid.org/docs/general/AppInclusionPolicy/)
