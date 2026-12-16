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
; Inno Setup 7's dark style keeps the native wizard controls readable and
; DPI-aware. The branded artwork is drawn behind the pages.
WizardStyle=modern dark hidebevels includetitlebar
WizardBackColor=#071a14
WizardImageFile=
WizardSmallImageFile=assets\wizard-small.png
WizardSmallImageBackColor=none
WizardResizable=no
DisableReadyPage=yes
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
en.FolderLabel=Installation folder
de.FolderLabel=Installationsordner
en.FolderHint=Ecosys installs for your Windows account. Administrator rights are not required.
de.FolderHint=Ecosys wird für dein Windows-Konto installiert. Administratorrechte sind nicht nötig.
en.DesktopShortcut=Create a desktop shortcut
de.DesktopShortcut=Desktop-Verknüpfung erstellen
en.PrivacyNote=Ecosys keeps devices, keys and transfers on this PC. No account and no cloud are required.
de.PrivacyNote=Ecosys speichert Geräte, Schlüssel und Übertragungen auf diesem PC. Kein Konto und keine Cloud nötig.

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
; Backgrounds are embedded for the wizard and extracted on demand. They are
; never copied into the application directory.
Source: "assets\wizard-welcome.png"; Flags: dontcopy noencryption
Source: "assets\wizard-options.png"; Flags: dontcopy noencryption
Source: "assets\wizard-install.png"; Flags: dontcopy noencryption
Source: "assets\wizard-finish.png"; Flags: dontcopy noencryption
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
en.WelcomeLabel1=Welcome to [name]
en.WelcomeLabel2=Connect your devices directly and securely. No account, no cloud.
de.WelcomeLabel1=Willkommen bei [name]
de.WelcomeLabel2=Verbinde deine Geräte direkt und sicher. Kein Konto, keine Cloud.
en.WizardSelectDir=Installation options
en.SelectDirDesc=Choose the installation folder and your shortcuts.
de.WizardSelectDir=Installationsoptionen
de.SelectDirDesc=Wähle den Installationsordner und deine Verknüpfungen.
en.WizardPreparing=Preparing Ecosys
en.PreparingDesc=Ecosys is prepared for installation.
de.WizardPreparing=Ecosys wird vorbereitet
de.PreparingDesc=Ecosys wird für die Installation vorbereitet.
en.WizardInstalling=Installing Ecosys
en.InstallingLabel=Please wait while Ecosys is installed.
de.WizardInstalling=Ecosys wird installiert
de.InstallingLabel=Bitte warte, während Ecosys installiert wird.
en.FinishedHeadingLabel=Ecosys is ready
en.FinishedLabel=Ecosys is installed. You can start it now.
de.FinishedHeadingLabel=Ecosys ist bereit
de.FinishedLabel=Ecosys ist installiert. Du kannst die App jetzt starten.

[Code]
var
  DesktopCheck: TNewCheckBox;
  FolderLabel, FolderHint, PrivacyNote: TNewStaticText;
#ifndef OfflineMode
  DownloadPage: TDownloadWizardPage;
#endif

procedure SetBackImage(const FileName: String);
var
  Image: TPngImage;
  Images: TArrayOfGraphic;
begin
  Image := TPngImage.Create;
  try
    ExtractTemporaryFile(FileName);
    Image.LoadFromFile(ExpandConstant('{tmp}\' + FileName));
    SetLength(Images, 1);
    Images[0] := Image;
    WizardSetBackImage(Images, True, True, 255);
  finally
    Image.Free;
  end;
end;

procedure DesktopCheckClick(Sender: TObject);
begin
  if DesktopCheck.Checked then
    WizardSelectTasks('desktopicon')
  else
    WizardSelectTasks('!desktopicon');
end;

procedure BuildOptionsPage;
var
  Page: TNewNotebookPage;
  PageWidth, PageHeight: Integer;
begin
  Page := WizardForm.SelectDirPage;
  PageWidth := Page.ClientWidth;
  if PageWidth <= 0 then
    PageWidth := WizardForm.InnerNotebook.ClientWidth;
  PageHeight := Page.ClientHeight;
  if PageHeight <= 0 then
    PageHeight := WizardForm.InnerNotebook.ClientHeight;

  WizardForm.SelectDirBitmapImage.Visible := False;
  WizardForm.SelectDirLabel.Visible := False;
  WizardForm.SelectDirBrowseLabel.Visible := False;

  FolderLabel := TNewStaticText.Create(Page);
  FolderLabel.Parent := Page;
  FolderLabel.Caption := CustomMessage('FolderLabel');
  FolderLabel.AutoSize := False;
  FolderLabel.WordWrap := True;
  FolderLabel.Left := 0;
  FolderLabel.Top := 0;
  FolderLabel.Width := PageWidth;
  FolderLabel.Height := ScaleY(20);
  FolderLabel.Font.Size := 10;
  FolderLabel.Font.Style := [fsBold];
  FolderLabel.FocusControl := WizardForm.DirEdit;

  FolderHint := TNewStaticText.Create(Page);
  FolderHint.Parent := Page;
  FolderHint.Caption := CustomMessage('FolderHint');
  FolderHint.AutoSize := False;
  FolderHint.WordWrap := True;
  FolderHint.Left := 0;
  FolderHint.Top := ScaleY(22);
  FolderHint.Width := PageWidth;
  FolderHint.Height := ScaleY(34);
  FolderHint.Font.Size := 9;

  WizardForm.DirEdit.Left := 0;
  WizardForm.DirEdit.Top := ScaleY(58);
  WizardForm.DirEdit.Width := PageWidth - WizardForm.DirBrowseButton.Width - ScaleX(10);
  WizardForm.DirEdit.Height := ScaleY(26);

  WizardForm.DirBrowseButton.Left := PageWidth - WizardForm.DirBrowseButton.Width;
  WizardForm.DirBrowseButton.Top := ScaleY(58);
  WizardForm.DirBrowseButton.Height := ScaleY(26);

  DesktopCheck := TNewCheckBox.Create(Page);
  DesktopCheck.Parent := Page;
  DesktopCheck.Caption := CustomMessage('DesktopShortcut');
  DesktopCheck.Left := 0;
  DesktopCheck.Top := ScaleY(100);
  DesktopCheck.Width := PageWidth;
  DesktopCheck.Height := ScaleY(24);
  DesktopCheck.Font.Size := 9;
  DesktopCheck.Checked := WizardIsTaskSelected('desktopicon');
  DesktopCheck.OnClick := @DesktopCheckClick;

  PrivacyNote := TNewStaticText.Create(Page);
  PrivacyNote.Parent := Page;
  PrivacyNote.Caption := CustomMessage('PrivacyNote');
  PrivacyNote.AutoSize := False;
  PrivacyNote.WordWrap := True;
  PrivacyNote.Left := 0;
  PrivacyNote.Top := ScaleY(132);
  PrivacyNote.Width := PageWidth;
  PrivacyNote.Height := ScaleY(46);
  PrivacyNote.Font.Size := 8;

  WizardForm.DiskSpaceLabel.Left := 0;
  WizardForm.DiskSpaceLabel.Top := PageHeight - ScaleY(18);
  WizardForm.DiskSpaceLabel.Width := PageWidth;
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := PageID = wpSelectTasks;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  case CurPageID of
    wpWelcome: SetBackImage('wizard-welcome.png');
    wpSelectDir: SetBackImage('wizard-options.png');
    wpPreparing, wpInstalling: SetBackImage('wizard-install.png');
    wpFinished: SetBackImage('wizard-finish.png');
  end;

  if CurPageID = wpSelectDir then
    WizardForm.NextButton.Caption := SetupMessage(msgButtonInstall)
  else if CurPageID = wpFinished then
    WizardForm.NextButton.Caption := SetupMessage(msgButtonFinish)
  else
    WizardForm.NextButton.Caption := SetupMessage(msgButtonNext);
end;

#ifndef OfflineMode
const
  SafeAssetUrl = '{#SafeAssetUrl}';
  ChecksumUrl = '{#SafeChecksumUrl}';
  ArchiveName = '{#SafeArchiveName}';

function OnDownloadProgress(const Url, FileName: String; const Progress, ProgressMax: Int64): Boolean;
begin
  Result := True;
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

function DownloadPayload: Boolean;
var
  ArchivePath, ChecksumPath, ExpectedHash: String;
  ChecksumContents: AnsiString;
begin
  Result := False;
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

      Result := True;
    except
      if not DownloadPage.AbortedByUser then
        MsgBox(CustomMessage('DownloadFailed') + #13#13 + CustomMessage('DownloadRetry'), mbCriticalError, MB_OK);
    end;
  finally
    DownloadPage.Hide;
  end;
end;
#endif

procedure InitializeWizard;
begin
  SetBackImage('wizard-welcome.png');
  BuildOptionsPage;
#ifndef OfflineMode
  DownloadPage := CreateDownloadPage(
    SetupMessage(msgWizardPreparing),
    CustomMessage('DownloadDescription'),
    @OnDownloadProgress);
#endif
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID <> wpSelectDir then
    Exit;

  if DesktopCheck.Checked then
    WizardSelectTasks('desktopicon')
  else
    WizardSelectTasks('!desktopicon');

#ifndef OfflineMode
  Result := DownloadPayload;
#endif
end;
