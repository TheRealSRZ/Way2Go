; Way2Go installer for Windows 10 and 11 (x64), built with Inno Setup 6 by the release workflow:
;   iscc /DAppVersion=0.1.0 /DSourceDir=<release folder> /DOutputDir=<dist> way2go.iss

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\build\installer"
#endif

[Setup]
; Never change AppId: Windows uses it to recognise upgrades of the same app.
AppId={{3E4A89A5-F837-4627-9D1C-2D99224C95D4}
AppName=Way2Go
AppVersion={#AppVersion}
AppVerName=Way2Go {#AppVersion}
AppPublisher=The Way2Go contributors
AppPublisherURL=https://way2go.fyi
AppSupportURL=https://github.com/TheRealSRZ/Way2Go/issues
AppUpdatesURL=https://way2go.fyi
DefaultDirName={autopf}\Way2Go
DefaultGroupName=Way2Go
DisableProgramGroupPage=yes
LicenseFile=..\..\..\LICENSE
OutputDir={#OutputDir}
OutputBaseFilename=Way2Go-Setup-x64
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\way2go.exe
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
; Administrator rights, for Program Files and the firewall rule.
PrivilegesRequired=admin
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Way2Go"; Filename: "{app}\way2go.exe"
Name: "{autodesktop}\Way2Go"; Filename: "{app}\way2go.exe"; Tasks: desktopicon

[Run]
; Let Way2Go receive on private networks (home Wi-Fi, phone hotspots) only, never on public ones.
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Way2Go"""; Flags: runhidden
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""Way2Go"" dir=in action=allow program=""{app}\way2go.exe"" enable=yes profile=private"; Flags: runhidden
Filename: "{app}\way2go.exe"; Description: "{cm:LaunchProgram,Way2Go}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Way2Go"""; Flags: runhidden; RunOnceId: "RemoveFirewallRule"
