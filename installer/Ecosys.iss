#define AppName "Ecosys"
#ifndef AppVersion
#define AppVersion "0.1.0"
#endif
#define AppPublisher "Ecosys Open Source"
#define AppExeName "Ecosys.Windows.exe"
#define AppId "{{B7E2D4A8-8C1B-4D0D-9B3C-ECOSYS000001}"
#define SafeArchiveName "Ecosys-Windows-{#AppVersion}.zip"
#define SafeAssetUrl "https://github.com/Tomologaming/ecosys/releases/latest/download/{#SafeArchiveName}"
#define SafeChecksumUrl "https://github.com/Tomologaming/ecosys/releases/latest/download/{#SafeArchiveName}.sha256"

[Setup]
ArchiveExtraction=full
AppId={{B7E2D4A8-8C1B-4D0D-9B3C-ECOSYS000001}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
DefaultDirName={localappdata}\Programs\Ecosys
DefaultGroupName=Ecosys
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=Output
OutputBaseFilename=Ecosys-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
UninstallDisplayIcon={app}\{#AppExeName}
CloseApplications=yes
RestartApplications=no
MinVersion=10.0.17763
; The online installer unpacks the versioned release ZIP at runtime.
ArchiveExtraction=full

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "german"; MessagesFile: "compiler:Languages\German.isl"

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
Filename: "{app}\{#AppExeName}"; Description: "Ecosys starten"; Flags: nowait postinstall skipifsilent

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
    'Die aktuelle Ecosys-Version wird heruntergeladen.',
    @OnDownloadProgress);
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  ArchivePath: String;
begin
  Result := True;

  if CurPageID <> wpReady then
    Exit;

  DownloadPage.Clear;
  DownloadPage.Add(SafeAssetUrl, 'Ecosys-windows-safe.zip', '');
  DownloadPage.Show;

  try
    try
      DownloadPage.Download;
      ChecksumPath := ExpandConstant('{tmp}\' + ArchiveName + '.sha256');
      if not LoadStringFromFile(ChecksumPath, ChecksumContents) then
        RaiseException('Die Prüfsumme konnte nicht gelesen werden.');
      ExpectedHash := Trim(String(ChecksumContents));
      if not IsSha256Hex(ExpectedHash) then
        RaiseException('Die Prüfsumme hat ein unerwartetes Format.');

      DownloadPage.Clear;
      DownloadPage.Add(SafeAssetUrl, ArchiveName, ExpectedHash);
      DownloadPage.Download;

      ArchivePath := ExpandConstant('{tmp}\' + ArchiveName);
      ForceDirectories(ExpandConstant('{app}'));
      ExtractArchive(ArchivePath, ExpandConstant('{app}'), '', True, nil);

      if not FileExists(ExpandConstant('{app}\{#AppExeName}')) then
        RaiseException('Das Archiv enthielt die Ecosys-Anwendung nicht.');
    except
      MsgBox('Die Ecosys-Version konnte nicht heruntergeladen oder entpackt werden.'#13#13 +
             'Bitte prüfe deine Internetverbindung und versuche es erneut.', mbCriticalError, MB_OK);
      Result := False;
    end;
  finally
    DownloadPage.Hide;
  end;
end;
#endif
