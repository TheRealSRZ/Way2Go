; Way2Go installer for Windows 10 and 11 (x64), built with Inno Setup 6 by the release workflow:
;   iscc /DAppVersion=0.1.0 /DFullVersion=0.1.0+1 /DNumericVersion=0.1.0.1 /DSourceDir=<release folder> /DOutputDir=<dist> way2go.iss
; FullVersion and NumericVersion come from the pubspec version, so the installer reports the same
; product name and version as way2go.exe. Code signing checks them.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef FullVersion
  #define FullVersion AppVersion
#endif
#ifndef NumericVersion
  #define NumericVersion AppVersion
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
AppCopyright=Copyright (C) 2026 The Way2Go contributors. GPL-3.0-or-later.
AppComments=Send files between your devices over your own Wi-Fi or hotspot.
; Complete version information, so the file says plainly what it is and who made it.
VersionInfoProductName=Way2Go
VersionInfoCompany=Way2Go
VersionInfoDescription=Way2Go Setup
VersionInfoCopyright=Copyright (C) 2026 The Way2Go contributors. GPL-3.0-or-later.
VersionInfoOriginalFileName=Way2Go-Setup-x64.exe
VersionInfoProductTextVersion={#FullVersion}
VersionInfoTextVersion={#FullVersion}
VersionInfoVersion={#NumericVersion}
DefaultDirName={autopf}\Way2Go
DefaultGroupName=Way2Go
DisableProgramGroupPage=yes
LicenseFile=..\..\..\LICENSE
OutputDir={#OutputDir}
OutputBaseFilename=Way2Go-Setup-x64
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayName=Way2Go
UninstallDisplayIcon={app}\way2go.exe
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
; Installing for all users (Program Files, and the optional firewall rule) needs administrator
; rights. The first page also offers "Install for me only", which needs none: Way2Go then goes
; in the user's own Programs folder, and the firewall task is not offered, so Windows asks the
; first time Way2Go receives. /ALLUSERS and /CURRENTUSER pick one on the command line.
PrivilegesRequired=admin
PrivilegesRequiredOverridesAllowed=dialog commandline
; Plain LZMA2 compression, Inno Setup's standard. No executable packers (such as UPX) anywhere:
; antivirus tools often flag packed files.
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
; Setup closes a running Way2Go through the Windows Restart Manager, also when it is only in the
; notification area. There is no AppMutex here on purpose: with it, Setup would stop at the start
; and tell the user to close Way2Go by hand, before it gets to offer this. The uninstaller has no
; such help, so InitializeUninstall below looks for the mutex instead.
CloseApplications=yes

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "firewall"; Description: "Let devices on private networks (home Wi-Fi, phone hotspots) send files to this PC. This adds a Windows Firewall rule for Way2Go, which uninstalling removes."; GroupDescription: "Windows Firewall:"; Check: IsAdminInstallMode

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Way2Go"; Filename: "{app}\way2go.exe"
Name: "{autodesktop}\Way2Go"; Filename: "{app}\way2go.exe"; Tasks: desktopicon

[Run]
; Way2Go itself never needs administrator rights, so it starts as the signed-in user.
Filename: "{app}\way2go.exe"; Description: "{cm:LaunchProgram,Way2Go}"; Flags: nowait postinstall skipifsilent runasoriginaluser

[Code]
// The firewall rule is added and removed through the Windows Firewall API (the same one the
// Windows Security app uses) rather than by running netsh or PowerShell: no hidden console
// programs, and every setting of the rule is visible here.
//
// The rule lets Way2Go, and only Way2Go, receive on private networks (home Wi-Fi, phone
// hotspots), never on public ones. Any older rule of the same name is removed first, whether
// or not the user ticks the task, so unticking it on an upgrade takes the rule away.
//
// /FIREWALL=keep leaves the firewall alone: nothing is added and nothing removed. WinGet installs
// with it (packaging/winget), because nobody sees the task there. A new install then has no rule
// and Windows asks the first time Way2Go receives, and an upgrade keeps the rule the user chose.

const
  FirewallRuleName = 'Way2Go';
  NET_FW_RULE_DIR_IN = 1;
  NET_FW_ACTION_ALLOW = 1;
  NET_FW_PROFILE2_PRIVATE = 2;
  // Bounds the loop below; there is normally one rule, or none.
  MaxRulesToRemove = 20;

procedure RemoveFirewallRule();
var
  Policy, Rule: Variant;
  I: Integer;
begin
  try
    Policy := CreateOleObject('HNetCfg.FwPolicy2');
  except
    Log('Windows Firewall API not available: ' + GetExceptionMessage);
    Exit;
  end;
  // Rules.Remove takes out one rule with the name per call, and fails quietly when none is
  // left, so look the rule up first and stop when it is gone.
  for I := 1 to MaxRulesToRemove do
  begin
    try
      Rule := Policy.Rules.Item(FirewallRuleName);
    except
      Exit;
    end;
    Policy.Rules.Remove(FirewallRuleName);
  end;
end;

procedure AddFirewallRule();
var
  Policy, Rule: Variant;
begin
  try
    Policy := CreateOleObject('HNetCfg.FwPolicy2');
    Rule := CreateOleObject('HNetCfg.FWRule');
    Rule.Name := FirewallRuleName;
    Rule.Description := 'Lets devices on private networks send files to Way2Go. Added by the Way2Go installer; uninstalling Way2Go removes it.';
    Rule.ApplicationName := ExpandConstant('{app}\way2go.exe');
    Rule.Direction := NET_FW_RULE_DIR_IN;
    Rule.Action := NET_FW_ACTION_ALLOW;
    Rule.Profiles := NET_FW_PROFILE2_PRIVATE;
    Rule.Enabled := True;
    Policy.Rules.Add(Rule);
  except
    // Not fatal: Windows asks the first time Way2Go receives instead.
    Log('Could not add the firewall rule: ' + GetExceptionMessage);
  end;
end;

function LeaveFirewallAlone(): Boolean;
begin
  Result := CompareText(ExpandConstant('{param:FIREWALL|}'), 'keep') = 0;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and IsAdminInstallMode then
  begin
    if LeaveFirewallAlone() then
    begin
      Log('Leaving the Windows Firewall rules as they are, because of /FIREWALL=keep.');
      Exit;
    end;
    RemoveFirewallRule();
    if WizardIsTaskSelected('firewall') then
      AddFirewallRule();
  end;
end;

// Way2Go can be running with only an icon next to the clock, and Windows cannot delete the files of
// a running program. The name is the one in runner\single_instance.cpp.
function InitializeUninstall(): Boolean;
begin
  Result := True;
  while Result and CheckForMutexes('Local\fyi.way2go.app.running') do
    Result := SuppressibleMsgBox('Way2Go is still running. Right-click its icon in the notification area, next to the clock, and choose Quit Way2Go. Then choose Retry.',
      mbError, MB_RETRYCANCEL, IDCANCEL) = IDRETRY;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if (CurUninstallStep = usUninstall) and IsAdminInstallMode then
    RemoveFirewallRule();
end;
