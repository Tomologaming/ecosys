#define AppName "Ecosys"
#ifndef AppVersion
#define AppVersion "0.1.0"
#endif
#define AppPublisher "Ecosys Open Source"
#define AppUrl "https://github.com/Tomologaming/ecosys"
#define AppExeName "Ecosys.Windows.exe"
#define AppId "{{B7E2D4A8-8C1B-4D0D-9B3C-ECOSYS000001}"
#define SafeArchiveName "Ecosys-Windows-{#AppVersion}.zip"
#define SafeAssetUrl "https://github.com/Tomologaming/ecosys/releases/latest/download/{#SafeArchiveName}"
#define SafeChecksumUrl "https://github.com/Tomologaming/ecosys/releases/latest/download/{#SafeArchiveName}.sha256"

[Setup]
; Same AppId as earlier releases so existing installations upgrade instead of duplicating.
AppId={#AppId}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppUrl}
AppSupportURL={#AppUrl}/issues
AppUpdatesURL={#AppUrl}/releases
VersionInfoDescription=Ecosys secure device connectivity
VersionInfoProductName=Ecosys
DefaultDirName={localappdata}\Programs\Ecosys
DefaultGroupName=Ecosys
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=Output
OutputBaseFilename=Ecosys-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
WizardImageFile=assets\\wizard-sidebar.bmp
WizardSmallImageFile=assets\\wizard-small.bmp
WizardImageStretch=no
WizardResizable=no
ArchitecturesInstallIn64BitMode=x64compatible
SetupIconFile=..\windows\Ecosys.Windows\Assets\ecosys.ico
SetupArchitecture=x64
ArchitecturesAllowed=x64compatible
UninstallDisplayName={#AppName} {#AppVersion}
UninstallDisplayIcon={app}\{#AppExeName}
CloseApplications=yes
RestartApplications=no
MinVersion=10.0.17763
; The online installer unpacks the versioned release ZIP at runtime.
ArchiveExtraction=full

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "de"; MessagesFile: "compiler:Languages\German.isl"

[CustomMessages]
en.LaunchEcosys=Launch Ecosys
de.LaunchEcosys=Ecosys starten
en.DownloadDescription=The latest Ecosys version will be downloaded securely.
de.DownloadDescription=Die aktuelle Ecosys-Version wird sicher heruntergeladen.
en.ChecksumReadError=The download checksum could not be read.
de.ChecksumReadError=Die Prüfsumme konnte nicht gelesen werden.
en.ChecksumFormatError=The checksum has an invalid format.
de.ChecksumFormatError=Die Prüfsumme hat ein ungültiges Format.
en.ArchiveMissingApp=The archive does not contain the Ecosys application.
de.ArchiveMissingApp=Das Archiv enthält die Ecosys-Anwendung nicht.
en.DownloadFailed=Ecosys could not be downloaded or installed.
de.DownloadFailed=Ecosys konnte nicht heruntergeladen oder installiert werden.
en.DownloadRetry=Check your internet connection and try again.
de.DownloadRetry=Bitte prüfe deine Internetverbindung und versuche es erneut.
en.WelcomeLine1=Welcome to [name] Setup
de.WelcomeLine1=Willkommen beim [name]-Setup
en.WelcomeLine2=Install Ecosys to connect your devices directly and securely.
de.WelcomeLine2=Installiere Ecosys, um deine Geräte direkt und sicher zu verbinden.

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
#ifdef OfflineMode
Source: "..\build\windows-publish\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion
#endif

[Icons]
Name: "{group}\Ecosys"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\Ecosys"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchEcosys}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
; The online installer writes the payload with Pascal code, so Inno Setup does not
; track those files. Remove the whole application directory on uninstall.
Type: filesandordirs; Name: "{app}"

[Messages]
en.WelcomeLabel1={cm:WelcomeLine1}
en.WelcomeLabel2={cm:WelcomeLine2}
de.WelcomeLabel1={cm:WelcomeLine1}
de.WelcomeLabel2={cm:WelcomeLine2}

[Code]
#ifdef OfflineMode
function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
end;
#else
const
  SafeAssetUrl = '{#SafeAssetUrl}';
  ChecksumUrl = '{#SafeChecksumUrl}';
  ArchiveName = '{#SafeArchiveName}';

var
  DownloadPage: TDownloadWizardPage;

function OnDownloadProgress(const Url, FileName: String; const Progress, ProgressMax: Int64): Boolean;
begin
  Result := True;
end;

procedure InitializeWizard;
begin
  DownloadPage := CreateDownloadPage(
    SetupMessage(msgWizardPreparing),
    CustomMessage('DownloadDescription'),
    @OnDownloadProgress);
end;

function IsSha256Hex(const Value: String): Boolean;
var
  Index: Integer;
  Character: Char;
begin
  Result := Length(Value) = 64;
  if not Result then
    Exit;
  for Index := 1 to Length(Value) do
  begin
    Character := Value[Index];
    if not (((Character >= '0') and (Character <= '9')) or
            ((Character >= 'a') and (Character <= 'f')) or
            ((Character >= 'A') and (Character <= 'F'))) then
    begin
      Result := False;
      Exit;
    end;
  end;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  ArchivePath, ChecksumPath, ExpectedHash: String;
  ChecksumContents: AnsiString;
begin
  Result := True;
  if CurPageID <> wpReady then
    Exit;

  DownloadPage.Clear;
  DownloadPage.Add(ChecksumUrl, ArchiveName + '.sha256', '');
  DownloadPage.Show;
  try
    try
      DownloadPage.Download;
      ChecksumPath := ExpandConstant('{tmp}\' + ArchiveName + '.sha256');
      if not LoadStringFromFile(ChecksumPath, ChecksumContents) then
        RaiseException(CustomMessage('ChecksumReadError'));
      ExpectedHash := Trim(String(ChecksumContents));
      if not IsSha256Hex(ExpectedHash) then
        RaiseException(CustomMessage('ChecksumFormatError'));

      DownloadPage.Clear;
      DownloadPage.Add(SafeAssetUrl, ArchiveName, ExpectedHash);
      DownloadPage.Download;

      ArchivePath := ExpandConstant('{tmp}\' + ArchiveName);
      ForceDirectories(ExpandConstant('{app}'));
      ExtractArchive(ArchivePath, ExpandConstant('{app}'), '', True, nil);

      if not FileExists(ExpandConstant('{app}\{#AppExeName}')) then
        RaiseException(CustomMessage('ArchiveMissingApp'));
    except
      MsgBox(CustomMessage('DownloadFailed') + #13#13 + CustomMessage('DownloadRetry'), mbCriticalError, MB_OK);
      Result := False;
    end;
  finally
    DownloadPage.Hide;
  end;
end;
#endif
