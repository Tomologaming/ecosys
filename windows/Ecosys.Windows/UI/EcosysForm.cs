using System.Diagnostics;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using Ecosys.Windows.Camera;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Windows.Forms.Automation;
using Ecosys.Windows.Nfc;
using Ecosys.Windows.Protocol;
using Ecosys.Windows.Security;
using Ecosys.Windows.Sync;
using Ecosys.Windows.Transport;
using Ecosys.Windows.Update;

namespace Ecosys.Windows.UI;

internal sealed class EcosysForm : Form
{
    private enum PageId
    {
        Dashboard,
        Devices,
        Camera,
        Files,
        Clipboard,
        Security,
        Settings
    }

    private sealed record NavItem(PageId Id, string Label, Glyph Glyph, Keys Shortcut);

    private static readonly NavItem[] Navigation =
    [
        new(PageId.Dashboard, "Übersicht", Glyph.Dashboard, Keys.D1),
        new(PageId.Devices, "Geräte", Glyph.Devices, Keys.D2),
        new(PageId.Files, "Dateien", Glyph.Folder, Keys.D3),
        new(PageId.Clipboard, "Zwischenablage", Glyph.Clipboard, Keys.D4),
        new(PageId.Security, "Sicherheit", Glyph.ShieldCheck, Keys.D5),
        new(PageId.Camera, "Kamera", Glyph.Camera, Keys.D6),
        new(PageId.Settings, "Einstellungen", Glyph.Settings, Keys.D7)
    ];

    private readonly BluetoothTransport transport = new();
    private readonly Panel titleBar = new();
    private readonly Panel sidebar = new SidebarPanel();
    private readonly DeviceBar deviceBar = new();
    private readonly DeviceSwitcherPanel deviceSwitcher = new();
    private readonly RoundedButton searchDevicesButton = RoundedButton.Primary("Neues Gerät suchen", Glyph.Search);
    private readonly Panel statusBar = new();
    private readonly Panel pageHost = new();
    private readonly Dictionary<PageId, ScrollPage> pages = new();
    private readonly Dictionary<PageId, SidebarNavButton> navButtons = new();
    private readonly SidebarFooter sidebarFooter = new();
    private readonly Label sidebarSection = new();
    private readonly Label titleCaption = new();
    private readonly StatusPill privacyPill = new();
    private readonly RoundedButton minimizeButton = RoundedButton.Window(Glyph.Minimize, "Minimieren");
    private readonly RoundedButton maximizeButton = RoundedButton.Window(Glyph.Maximize, "Maximieren");
    private readonly RoundedButton closeButton = RoundedButton.Window(Glyph.Close, "Schließen", true);
    private readonly PulseDot statusDot = new();
    private readonly Label statusLabel = new();
    private readonly StatusPill channelPill = new();
    private readonly ToolTip toolTip = new();

    private readonly HeroPanel hero = new();
    private readonly DeviceSyncArt heroArt = new();
    private readonly RoundedButton heroScanButton = RoundedButton.Primary("Geräte suchen", Glyph.Search);
    private readonly RoundedButton heroDevicesButton = RoundedButton.Secondary("Geräteübersicht", Glyph.Devices);
    private readonly MetricTile metricConnection = new();
    private readonly MetricTile metricDevices = new();
    private readonly MetricTile metricChannel = new();
    private readonly Label connectionTitle = new();
    private readonly Label connectionDetail = new();
    private readonly RoundedButton sendButton = RoundedButton.Primary("Text senden", Glyph.Message);
    private readonly RoundedButton disconnectButton = RoundedButton.Secondary("Trennen", Glyph.Close);
    private readonly RoundedButton browseDevicesButton = RoundedButton.Secondary("Geräte anzeigen", Glyph.Devices);
    private readonly ActivityList activityList = new();
    private readonly List<string> activity = new();

    private readonly NearbyDevicesCard nearbyCard = new();
    private readonly KnownPeersCard peersCard = new();
    private readonly CalloutCard bluetoothHint = new();

    private readonly InfoRow fileConnectionRow = new();
    private readonly InfoRow fileNoiseRow = new();
    private readonly InfoRow fileFramesRow = new();
    private readonly InfoRow fileTransferRow = new();
    private readonly InfoRow clipboardRow = new();
    private readonly InfoRow settingsFileRow = new();
    private readonly InfoRow settingsClipboardRow = new();
    private readonly RoundedButton clipboardToggleButton = RoundedButton.Tint("Für Gerät freigeben", Glyph.Check);
    private readonly RoundedButton clipboardSendNowButton = RoundedButton.Secondary("Jetzt senden", Glyph.Clipboard);
    private readonly RoundedButton fileDevicesButton = RoundedButton.Secondary("Geräte auswählen", Glyph.Devices);
    private readonly RoundedButton chooseFileButton = RoundedButton.Primary("Datei auswählen", Glyph.Folder);
    private readonly RoundedButton nfcSendButton = RoundedButton.Secondary("Mit NFC senden", Glyph.Sync);
    private readonly StatusPill sendFilePill = new();
    private readonly Label sendFileLabel = new();
    private readonly Label sendFileDetail = new();
    private readonly Label sendFileProgressLabel = new();
    private readonly FileProgressBar sendFileProgress = new();
    private readonly StatusPill receiveFilePill = new();
    private readonly Label receiveFileLabel = new();
    private readonly Label receiveFileDetail = new();
    private readonly Label receiveFileProgressLabel = new();
    private readonly Label receiveFilePathLabel = new();
    private readonly FileProgressBar receiveFileProgress = new();

    private readonly Label securityTitle = new();
    private readonly Label securityDetail = new();
    private readonly StatusPill securityPill = new();
    private readonly Label noiseSecurityDetail = new();
    private readonly InfoRow settingsNoiseRow = new();
    private readonly InfoRow settingsMotionRow = new();

    private readonly Label localIdLabel = new();
    private readonly BuildAttestation buildAttestation = BuildAttestation.Load();
    private readonly UpdateSettings updateSettings = UpdateSettings.Load();
    private readonly PeerSigningKeys peerSigningKeys = PeerSigningKeys.Open();
    private readonly InfoRow ownBuildRow = new();
    private readonly InfoRow peerIntegrityRow = new();
    private readonly InfoRow officialClientsRow = new();
    private readonly InfoRow autoUpdateRow = new();
    private readonly InfoRow offlineVerifyRow = new();
    private readonly RoundedButton officialClientsButton = RoundedButton.Secondary("Nur offizielle Clients zulassen", Glyph.ShieldCheck);
    private readonly RoundedButton autoUpdateButton = RoundedButton.Secondary("Automatische Updates", Glyph.Sync);
    private readonly RoundedButton updateCheckButton = RoundedButton.Secondary("Nach Updates suchen", Glyph.Sync);
    private readonly RoundedButton offlineUpdateButton = RoundedButton.Secondary("Update aus Datei installieren", Glyph.Folder);
    private readonly RoundedButton offlineVerifyButton = RoundedButton.Secondary("Datei offline prüfen", Glyph.ShieldCheck);
    private readonly CalloutCard clientWarningCard = new();
    private readonly Label peerIntegrityLabel = new();
    private readonly System.Windows.Forms.Timer announceTimer = new() { Interval = 5000 };
    private string? peerOfficialDeviceId;
    private bool? peerIsOfficial;
    private string? peerOfficialReason;
    private string? peerSigningKey;
    private bool announceSentForSession;
    private string? announcedForPeerId;
    private bool updateCheckRunning;
    private readonly GlassPanel browserCard = new();
    private readonly StatusPill browserPill = new();
    private readonly Label browserStatus = new();
    private readonly Label browserDeviceLabel = new();
    private readonly Label browserInstruction = new();
    private readonly RoundedButton sendToBrowserButton = RoundedButton.Primary("Datei an Browser senden", Glyph.Folder);
    private bool browserAdvertisingStarted;
    private readonly RoundedButton settingsButton = RoundedButton.Secondary("Bluetooth-Einstellungen", Glyph.Settings);
    private readonly RoundedButton wlanButton = RoundedButton.Secondary("WLAN-Einstellungen", Glyph.Wlan);
    private readonly Label versionLabel = new();

    private KnownPeers peers = new();
    private ClipboardPeerStore clipboardPeers = new();
    private ClipboardCoordinator? clipboard;
    private readonly System.Windows.Forms.Timer clipboardTimer = new() { Interval = 700 };
    private readonly GlassPanel clipboardToast = new();
    private readonly GlyphView clipboardToastIcon = new();
    private readonly Label clipboardToastLabel = new();
    private readonly System.Windows.Forms.Timer clipboardToastTimer = new() { Interval = 4000 };
    private bool clipboardSessionReady;
    private bool clipboardSendInFlight;
    private FileTransferManager? fileTransfers;
    private NfcPairingService? nfcPairingService;
    private bool nfcSendBusy;
    private bool fileChannelWasReady;
    private Action? layoutSendFileCard;
    private Action? layoutReceiveFileCard;
    private DeviceIdentity? identity;
    private NativeNoise? nativeNoise;
    private NoiseIdentityStore? noiseIdentityStore;
    private NoiseIdentityMaterial? noiseIdentity;
    private bool noiseAvailable;
    // Continuity Camera (iPhone -> encrypted stream -> virtual camera).
    private readonly ComboBox cameraDeviceCombo = new ThemedComboBox();
    private readonly RoundedButton cameraConnectButton = RoundedButton.Primary("Verbinden", Glyph.Sync);
    private readonly RoundedButton cameraScanButton = RoundedButton.Secondary("Geräte suchen", Glyph.Search);
    private readonly Label cameraConnectionLabel = new();
    private readonly StatusPill cameraPill = new();
    private readonly CameraPreviewPanel cameraPreview = new();
    private readonly Label cameraDetailLabel = new();
    private readonly Label cameraStatsLabel = new();
    private readonly RoundedButton cameraToggleButton = RoundedButton.Primary("Übertragung starten", Glyph.Camera);
    private readonly InfoRow cameraVirtualNameRow = new();
    private readonly InfoRow cameraVirtualStateRow = new();
    private readonly Label cameraVirtualHintLabel = new();
    private readonly System.Windows.Forms.Timer cameraUiTimer = new() { Interval = 500 };
    private ContinuityCameraController? camera;
    private IReadOnlyList<BluetoothDeviceInfo> cameraDevices = Array.Empty<BluetoothDeviceInfo>();
    private string? cameraSelectedDeviceId;
    private bool cameraPeerAttached;
    private bool bluetoothScanning;
    private bool networkScanning;
    private bool bluetoothScanned;
    private bool networkScanned;
    private readonly List<BluetoothDeviceInfo> bluetoothDevices = new();
    private readonly List<BluetoothDeviceInfo> networkDevices = new();
    private string? connectedDeviceId;
    private string? connectedPlatform;
    private bool deviceSearchVisible;
    private bool IsAnyScanning => bluetoothScanning || networkScanning;
    private int DeviceCount => bluetoothDevices.Count + networkDevices.Count;
    private string? connectedName;
    private PageId activePage = PageId.Dashboard;
    private bool compactSidebar;
    private bool disposed;
    private readonly CancellationTokenSource lifetime = new();

    public EcosysForm()
    {
        Text = "Ecosys";
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(1140, 760);
        MinimumSize = new Size(900, 640);
        BackColor = Theme.Page;
        DoubleBuffered = true;
        AutoScaleMode = AutoScaleMode.Dpi;
        Icon = LogoArt.AppIcon;
        KeyPreview = true;

        peers = KnownPeers.Open(PeerStorePath());
        clipboardPeers = ClipboardPeerStore.Open(ClipboardStorePath());
        clipboard = new ClipboardCoordinator(clipboardPeers);
        clipboardTimer.Tick += async (_, _) => await PollClipboardAsync();
        fileTransfers = new FileTransferManager(
            () => noiseIdentity?.PublicKey,
            (payload, token) => transport.SendSecurePayloadAsync(payload, token),
            () => transport.CanSendSecurePayload,
            CanTransferFiles,
            FileTransferManager.DefaultQuarantineDirectory,
            FileTransferManager.DefaultReceivedDirectory,
            action => noiseIdentity is null
                ? throw new InvalidOperationException("Die geschützte Geräteidentität ist nicht verfügbar.")
                : noiseIdentity.WithPrivateKey(action));
        camera = new ContinuityCameraController(
            (payload, token) => transport.SendSecurePayloadAsync(payload, token),
            () => transport.CanSendSecurePayload,
            () => noiseIdentity?.PublicKey);
        camera.StateChanged += (_, _) =>
        {
            if (disposed)
                return;
            PostToUi(UpdateCameraUi);
        };
        camera.PreviewFrame += (bgra, width, height) =>
        {
            if (disposed)
                return;
            PostToUi(() => cameraPreview.SetFrame(bgra, width, height));
        };
        cameraUiTimer.Tick += (_, _) => UpdateCameraUi();
        cameraUiTimer.Start();
        BuildUi();
        WireEvents();
        InitializeNoiseIdentity();
        ShowPage(PageId.Dashboard);
        UpdateAllState();

        AddLog("Ecosys gestartet");
        Shown += (_, _) =>
        {
            UpdateMaximizedBounds();
            LayoutChrome();
            if (updateSettings.AutomaticUpdates)
                _ = CheckForUpdatesAsync(silent: true);
            _ = EnsureBrowserAdvertisingAsync();
        };
        Resize += (_, _) => LayoutChrome();
        FormClosed += async (_, _) =>
        {
            disposed = true;
            lifetime.Cancel();
            try { clipboardTimer.Stop(); clipboardTimer.Dispose(); } catch { }
            try { clipboardToastTimer.Stop(); clipboardToastTimer.Dispose(); } catch { }
            try { cameraUiTimer.Stop(); cameraUiTimer.Dispose(); } catch { }
            try { camera?.Dispose(); } catch { }
            try { clipboard?.ClearSensitive(); } catch { }
            try { fileTransfers?.Dispose(); } catch { }
            try { nfcPairingService?.Dispose(); } catch { }
            try { await transport.DisposeAsync(); } catch { }
            try { identity?.Dispose(); } catch { }
            try { noiseIdentity?.Dispose(); } catch { }
            try { lifetime.Dispose(); } catch { }
            try { toolTip.Dispose(); } catch { }
        };
    }

    // ------------------------------------------------------------------ shell

    private void BuildUi()
    {
        BuildTitleBar();
        BuildSidebar();
        BuildDeviceBar();
        BuildStatusBar();
        BuildPages();
        BuildClipboardToast();

        pageHost.BackColor = Theme.Page;
        Controls.Add(deviceSwitcher);
        Controls.Add(pageHost);
        Controls.Add(statusBar);
        Controls.Add(deviceBar);
        Controls.Add(sidebar);
        Controls.Add(titleBar);

        // Keyboard focus follows the visual order: title bar, sidebar, device bar, page, status bar.
        titleBar.TabIndex = 0;
        sidebar.TabIndex = 1;
        deviceBar.TabIndex = 2;
        pageHost.TabIndex = 3;
        statusBar.TabIndex = 4;

        LayoutChrome();
        RefreshPeers();
    }

    private void BuildTitleBar()
    {
        titleBar.BackColor = Theme.PageDeep;

        var mark = new PictureBox
        {
            Image = LogoArt.Image,
            SizeMode = PictureBoxSizeMode.Zoom,
            Size = new Size(24, 24),
            Location = new Point(18, 12),
            BackColor = Theme.PageDeep
        };
        var wordmark = new Label
        {
            Text = "Ecosys",
            Font = Theme.CardTitle,
            ForeColor = Theme.Ink,
            AutoSize = true,
            Location = new Point(50, 12),
            BackColor = Theme.PageDeep
        };
        titleCaption.Text = "Direkte Geräteverbindung";
        titleCaption.Font = Theme.BodySmall;
        titleCaption.ForeColor = Theme.Faint;
        titleCaption.AutoSize = true;
        titleCaption.Location = new Point(118, 15);
        titleCaption.BackColor = Theme.PageDeep;

        privacyPill.ShowDot = true;
        privacyPill.SetState("Lokal & privat", StatusTone.Success);
        privacyPill.AccessibleDescription = "Ecosys verbindet Geräte direkt, ohne Cloud und ohne Konto.";

        minimizeButton.AccessibleDescription = "Minimiert das Ecosys-Fenster.";
        maximizeButton.AccessibleDescription = "Maximiert oder stellt das Ecosys-Fenster wieder her.";
        closeButton.AccessibleDescription = "Schließt Ecosys.";
        minimizeButton.TabIndex = 0;
        maximizeButton.TabIndex = 1;
        closeButton.TabIndex = 2;
        minimizeButton.Click += (_, _) => WindowState = FormWindowState.Minimized;
        maximizeButton.Click += (_, _) => ToggleMaximize();
        closeButton.Click += (_, _) => Close();

        var border = new Panel { Dock = DockStyle.Bottom, Height = 1, BackColor = Theme.Line };
        titleBar.Controls.Add(mark);
        titleBar.Controls.Add(wordmark);
        titleBar.Controls.Add(titleCaption);
        titleBar.Controls.Add(privacyPill);
        titleBar.Controls.Add(minimizeButton);
        titleBar.Controls.Add(maximizeButton);
        titleBar.Controls.Add(closeButton);
        titleBar.Controls.Add(border);

        foreach (var control in new Control[] { titleBar, mark, wordmark, titleCaption, privacyPill })
        {
            control.MouseDown += DragWindow;
            control.MouseDoubleClick += (_, _) => ToggleMaximize();
        }
    }

    private void BuildSidebar()
    {
        sidebarSection.Text = "NAVIGATION";
        sidebarSection.Font = Theme.Section;
        sidebarSection.ForeColor = Theme.Faint;
        sidebarSection.BackColor = Color.Transparent;
        sidebarSection.AutoSize = true;
        sidebarSection.Location = new Point(22, 16);
        sidebar.Controls.Add(sidebarSection);

        foreach (var item in Navigation)
        {
            var button = new SidebarNavButton
            {
                TabIndex = (int)item.Id,
                Text = item.Label,
                Glyph = item.Glyph,
                AccessibleName = item.Label,
                AccessibleDescription = $"Öffnet den Bereich {item.Label}. Tastenkürzel Strg+{(int)item.Shortcut - (int)Keys.D0}."
            };
            button.Click += (_, _) => ShowPage(item.Id);
            toolTip.SetToolTip(button, $"{item.Label} (Strg+{(int)item.Shortcut - (int)Keys.D0})");
            navButtons[item.Id] = button;
            sidebar.Controls.Add(button);
        }

        sidebar.Controls.Add(sidebarFooter);
        sidebar.Resize += (_, _) => LayoutSidebar();
    }

    private void BuildDeviceBar()
    {
        deviceBar.AccessibleName = "Geräteleiste";
        deviceBar.SwitchRequested += (_, _) => ToggleDeviceSwitcher();
        deviceSwitcher.ChoiceRequested += (_, choice) => OnDeviceChoiceChosen(choice);
        deviceSwitcher.NewDeviceRequested += (_, _) =>
        {
            CloseDeviceSwitcher();
            RevealDeviceSearch();
        };
        deviceSwitcher.DismissRequested += (_, _) => CloseDeviceSwitcher();
        deviceBar.SetDevice(null, null, null, "Nicht verbunden", StatusTone.Neutral);
        deviceBar.Expanded = false;
    }

    private void BuildStatusBar()
    {
        statusBar.BackColor = Theme.Page;

        statusDot.Fill = Theme.Faint;
        statusDot.Location = new Point(28, 14);
        statusDot.Size = new Size(12, 12);

        statusLabel.Text = "Bluetooth wird geprüft …";
        statusLabel.Font = Theme.BodySmall;
        statusLabel.ForeColor = Theme.Muted;
        statusLabel.BackColor = Theme.Page;
        statusLabel.AutoSize = false;
        statusLabel.AutoEllipsis = true;
        statusLabel.Location = new Point(48, 9);
        statusLabel.Size = new Size(500, 22);
        statusLabel.LiveSetting = AutomationLiveSetting.Polite;

        channelPill.SetState("Nicht verbunden", StatusTone.Neutral);
        channelPill.AccessibleDescription = "Zeigt den Zustand des authentifizierten Noise-XX-Kanals.";

        var border = new Panel { Dock = DockStyle.Bottom, Height = 1, BackColor = Theme.Line };
        statusBar.Controls.Add(statusDot);
        statusBar.Controls.Add(statusLabel);
        statusBar.Controls.Add(channelPill);
        statusBar.Controls.Add(border);
        statusBar.Resize += (_, _) => LayoutStatusBar();
    }

    private void BuildPages()
    {
        pages[PageId.Dashboard] = BuildDashboardPage();
        pages[PageId.Devices] = BuildDevicesPage();
        pages[PageId.Camera] = BuildCameraPage();
        pages[PageId.Files] = BuildFilesPage();
        pages[PageId.Clipboard] = BuildClipboardPage();
        pages[PageId.Security] = BuildSecurityPage();
        pages[PageId.Settings] = BuildSettingsPage();

        foreach (var page in pages.Values)
        {
            page.Dock = DockStyle.Fill;
            page.Visible = false;
            pageHost.Controls.Add(page);
        }
    }

    private ScrollPage BuildDashboardPage()
    {
        var page = new ScrollPage();
        BuildHero();
        page.AddItem(hero, 16);

        clientWarningCard.Visible = false;
        clientWarningCard.Height = 0;
        clientWarningCard.SetContent(
            Glyph.ShieldCheck,
            "Verbindung nicht verifiziert",
            "Das verbundene Gerät ist kein offizieller, signierter Ecosys-Build.");
        page.AddItem(clientWarningCard, 0);

        var metrics = new MetricRow(metricConnection, metricDevices, metricChannel);
        page.AddItem(metrics, 16);
        page.AddItem(BuildConnectionCard(), 16);
        page.AddItem(BuildActivityCard(), 0);
        return page;
    }

    private void BuildHero()
    {
        hero.Height = 280;

        var eyebrow = new Label
        {
            Text = "PRIVAT · DIREKT · VERBUNDEN",
            Font = Theme.Section,
            ForeColor = Theme.Accent,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(32, 28)
        };
        var title = new Label
        {
            Text = "Deine Geräte.\nDirekt verbunden.",
            Font = Theme.Display,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(30, 52)
        };
        var subtitle = new Label
        {
            Text = "Sicherer Austausch zwischen Smartphone, Tablet und Computer – direkt über WLAN oder Bluetooth, ohne Cloud und ohne Konto.",
            Font = Theme.Body,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            Location = new Point(32, 140),
            Size = new Size(500, 44)
        };

        heroArt.BackColor = Color.Transparent;
        heroScanButton.Size = new Size(178, 42);
        heroScanButton.AccessibleName = "Geräte suchen";
        heroScanButton.AccessibleDescription = "Öffnet die Geräteübersicht mit getrennten Suchknöpfen für Bluetooth und Netzwerk.";
        heroDevicesButton.Size = new Size(178, 42);
        heroDevicesButton.AccessibleName = "Geräteübersicht öffnen";

        hero.Controls.Add(heroArt);
        hero.Controls.Add(eyebrow);
        hero.Controls.Add(title);
        hero.Controls.Add(subtitle);
        hero.Controls.Add(heroScanButton);
        hero.Controls.Add(heroDevicesButton);

        void LayoutHero()
        {
            var width = Math.Max(320, hero.ClientSize.Width);
            heroArt.Size = new Size(300, 214);
            heroArt.Location = new Point(width - heroArt.Width - 18, (hero.ClientSize.Height - heroArt.Height) / 2);
            heroArt.Visible = width >= 700;

            eyebrow.Location = new Point(32, 28);
            title.Location = new Point(30, 52);
            subtitle.Location = new Point(32, title.Bottom + 8);
            subtitle.Width = Math.Max(260, (heroArt.Visible ? heroArt.Left - 32 : width - 64));
            subtitle.Height = 44;
            var buttonsTop = Math.Min(hero.ClientSize.Height - 64, subtitle.Bottom + 18);
            heroScanButton.Location = new Point(32, buttonsTop);
            heroDevicesButton.Location = new Point(heroScanButton.Right + 10, buttonsTop);
        }

        hero.Resize += (_, _) => LayoutHero();
        LayoutHero();
    }

    private GlassPanel BuildConnectionCard()
    {
        var card = new GlassPanel { Height = 176 };

        var badge = new IconBadge
        {
            Glyph = Glyph.Bluetooth,
            Size = new Size(40, 40),
            Location = new Point(24, 22)
        };
        badge.SetTone(StatusTone.Neutral);

        connectionTitle.Text = "Kein Gerät verbunden";
        connectionTitle.Font = Theme.CardTitle;
        connectionTitle.ForeColor = Theme.Ink;
        connectionTitle.BackColor = Color.Transparent;
        connectionTitle.AutoSize = false;
        connectionTitle.AutoEllipsis = true;
        connectionTitle.Location = new Point(78, 22);
        connectionTitle.Size = new Size(500, 26);

        connectionDetail.Text = "Wähle in der Geräteübersicht ein Gerät aus, um eine Verbindung aufzubauen.";
        connectionDetail.Font = Theme.BodySmall;
        connectionDetail.ForeColor = Theme.Muted;
        connectionDetail.BackColor = Color.Transparent;
        connectionDetail.AutoSize = false;
        connectionDetail.AutoEllipsis = true;
        connectionDetail.Location = new Point(78, 48);
        connectionDetail.Size = new Size(500, 38);

        sendButton.Size = new Size(156, 38);
        sendButton.Location = new Point(24, 116);
        sendButton.Enabled = false;
        sendButton.AccessibleDescription = "Öffnet die Wegewahl (Bluetooth oder Netzwerk) und danach den sicheren Nachrichteneditor.";

        disconnectButton.Size = new Size(128, 38);
        disconnectButton.Location = new Point(sendButton.Right + 10, 116);
        disconnectButton.Enabled = false;
        disconnectButton.AccessibleDescription = "Trennt die aktuelle Verbindung und Noise-Sitzung.";

        browseDevicesButton.Size = new Size(170, 38);
        browseDevicesButton.Anchor = AnchorStyles.Top | AnchorStyles.Right;
        browseDevicesButton.Location = new Point(card.Width - 24 - browseDevicesButton.Width, 116);

        card.Controls.Add(badge);
        card.Controls.Add(connectionTitle);
        card.Controls.Add(connectionDetail);
        card.Controls.Add(sendButton);
        card.Controls.Add(disconnectButton);
        card.Controls.Add(browseDevicesButton);

        void LayoutCard()
        {
            var width = Math.Max(320, card.ClientSize.Width);
            connectionTitle.Width = Math.Max(160, width - 78 - 24);
            connectionDetail.Width = Math.Max(160, width - 78 - 24);
            browseDevicesButton.Location = new Point(Math.Max(24, width - 24 - browseDevicesButton.Width), 116);
        }

        card.Resize += (_, _) => LayoutCard();
        LayoutCard();
        return card;
    }

    private GlassPanel BuildActivityCard()
    {
        var card = new GlassPanel { Height = 256 };

        var title = new Label
        {
            Text = "Aktuelle Aktivität",
            Font = Theme.CardTitle,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(24, 18)
        };
        var subtitle = new Label
        {
            Text = "Die letzten sechs Ereignisse auf diesem Gerät.",
            Font = Theme.BodySmall,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(24, 44)
        };

        activityList.Location = new Point(24, 74);
        activityList.Size = new Size(600, 162);
        card.Controls.Add(title);
        card.Controls.Add(subtitle);
        card.Controls.Add(activityList);
        card.Resize += (_, _) =>
        {
            activityList.SetBounds(24, 74, Math.Max(200, card.ClientSize.Width - 48), 162);
        };
        return card;
    }

    private ScrollPage BuildDevicesPage()
    {
        var page = new ScrollPage();
        searchDevicesButton.Size = new Size(210, 38);
        searchDevicesButton.AccessibleName = "Neues Gerät suchen";
        searchDevicesButton.AccessibleDescription = "Zeigt die Gerätesuche mit getrennten Knöpfen für Bluetooth und Netzwerk.";
        searchDevicesButton.Click += (_, _) => RevealDeviceSearch();
        page.AddItem(new PageHeader(
            "GERÄTE",
            "Zielgerät wählen.",
            "Die Geräteleiste oben zeigt das verbundene oder ausgewählte Gerät. Öffne die Suche nur, wenn du ein neues Gerät brauchst – Bluetooth und Netzwerk werden getrennt gesucht und bestätigt.",
            searchDevicesButton), 16);

        nearbyCard.SetEmptyText(TransportKind.Bluetooth, "Noch nicht gesucht", "Tippe auf „Bluetooth“, um Ecosys-Geräte über Bluetooth zu suchen.");
        nearbyCard.SetEmptyText(TransportKind.Network, "Noch nicht gesucht", "Tippe auf „Netzwerk“, um Ecosys-Geräte im selben WLAN zu suchen.");
        nearbyCard.SetCount(TransportKind.Bluetooth, "Noch nicht gesucht");
        nearbyCard.SetCount(TransportKind.Network, "Noch nicht gesucht");
        browserCard.Visible = true;
        page.AddItem(BuildBrowserCard(), 16);
        nearbyCard.Visible = deviceSearchVisible;
        page.AddItem(nearbyCard, 16);
        page.AddItem(peersCard, 16);

        bluetoothHint.SetContent(
            Glyph.Bluetooth,
            "Beide Geräte im selben WLAN – oder Bluetooth",
            "Verbinde beide Geräte mit demselben WLAN (schnell) oder aktiviere Bluetooth. Beim ersten Verbinden zeigt Ecosys einen Sicherheitscode.");
        page.AddItem(bluetoothHint, 0);
        return page;
    }

    private GlassPanel BuildBrowserCard()
    {
        browserCard.Height = 300;
        browserCard.AccessibleName = "An Browser senden";

        var badge = new IconBadge
        {
            Glyph = Glyph.Computer,
            Size = new Size(44, 44),
            Location = new Point(24, 22)
        };
        badge.SetTone(StatusTone.Success);

        var title = NewCardLabel("An Browser senden", Theme.CardTitle, Theme.Ink, new Point(80, 22), new Size(280, 22));
        var subtitle = NewCardLabel(
            "Der Browser unter /web ist kein Ecosys-Gerät in der Liste: Er verbindet sich zu diesem PC, sobald du die Anleitung dort befolgst.",
            Theme.BodySmall, Theme.Muted, new Point(80, 46), new Size(520, 34));
        subtitle.AutoEllipsis = false;

        browserPill.ShowDot = true;
        browserPill.SetState("WARTET AUF BROWSER", StatusTone.Warning);
        browserPill.AccessibleDescription = "Zeigt den Zustand der Browser-Verbindung.";

        browserDeviceLabel.Font = Theme.BodyStrong;
        browserDeviceLabel.ForeColor = Theme.Ink;
        browserDeviceLabel.BackColor = Color.Transparent;
        browserDeviceLabel.AutoSize = false;
        browserDeviceLabel.AutoEllipsis = true;
        browserDeviceLabel.UseMnemonic = false;
        browserDeviceLabel.Location = new Point(24, 96);
        browserDeviceLabel.Size = new Size(600, 22);
        browserDeviceLabel.Text = $"Gerät in der Browser-Auswahl: Ecosys ({SafeDeviceName()})";

        browserInstruction.Font = Theme.BodySmall;
        browserInstruction.ForeColor = Theme.Muted;
        browserInstruction.BackColor = Color.Transparent;
        browserInstruction.AutoSize = false;
        browserInstruction.AutoEllipsis = false;
        browserInstruction.UseMnemonic = false;
        browserInstruction.Location = new Point(24, 126);
        browserInstruction.Size = new Size(700, 92);
        browserInstruction.Text =
            "1. Öffne in Chrome oder Edge auf einem Gerät mit Bluetooth https://ecosys.devs.surf/web/ .\n" +
            "2. Wähle dort „Empfangen“ und dann dieses Gerät „Ecosys“ im Bluetooth-Dialog aus.\n" +
            "3. Vergleiche den achtstelligen SAS-Code auf beiden Seiten und bestätige ihn auf beiden Geräten.\n" +
            "4. Wähle hier „Datei an Browser senden“ – der Browser muss jede Datei zuerst annehmen.";

        browserStatus.Font = Theme.BodySmall;
        browserStatus.ForeColor = Theme.Muted;
        browserStatus.BackColor = Color.Transparent;
        browserStatus.AutoSize = false;
        browserStatus.AutoEllipsis = true;
        browserStatus.UseMnemonic = false;
        browserStatus.Location = new Point(24, 230);
        browserStatus.Size = new Size(600, 22);
        browserStatus.Text = "Noch kein Browser verbunden. Ecosys ist im Bluetooth sichtbar.";

        sendToBrowserButton.Size = new Size(230, 40);
        sendToBrowserButton.Enabled = false;
        sendToBrowserButton.AccessibleName = "Datei an Browser senden";
        sendToBrowserButton.AccessibleDescription = "Öffnet die Dateiauswahl und sendet die Datei verschlüsselt an den bereits verbundenen Browser, der sie zuerst annehmen muss.";
        sendToBrowserButton.Location = new Point(24, 256);

        browserCard.Controls.Add(badge);
        browserCard.Controls.Add(title);
        browserCard.Controls.Add(subtitle);
        browserCard.Controls.Add(browserPill);
        browserCard.Controls.Add(browserDeviceLabel);
        browserCard.Controls.Add(browserInstruction);
        browserCard.Controls.Add(browserStatus);
        browserCard.Controls.Add(sendToBrowserButton);

        void LayoutCard()
        {
            var width = Math.Max(320, browserCard.ClientSize.Width);
            browserPill.Location = new Point(Math.Max(24, width - 24 - browserPill.Width), 26);
            var headerWidth = Math.Max(160, width - 80 - 24 - browserPill.Width - 16);
            subtitle.Width = headerWidth;
            var contentWidth = Math.Max(200, width - 48);
            browserDeviceLabel.Width = contentWidth;
            browserInstruction.Width = contentWidth;
            browserStatus.Width = contentWidth;
            browserCard.Height = sendToBrowserButton.Bottom + 20;
        }

        browserCard.Resize += (_, _) => LayoutCard();
        LayoutCard();
        return browserCard;
    }

    private static bool IsBrowserPlatform(string? platform)
    {
        var key = (platform ?? string.Empty).Trim().ToLowerInvariant();
        return key is "web" or "browser";
    }

    private bool BrowserConnected =>
        transport.CanSendSecurePayload && IsBrowserPlatform(ConnectedPlatformKey ?? connectedPlatform);

    private IReadOnlyList<KnownPeer> NormalKnownPeers =>
        peers.List.Where(peer => !IsBrowserPlatform(peer.Platform)).ToList();

    private async Task EnsureBrowserAdvertisingAsync()
    {
        if (browserAdvertisingStarted || disposed)
            return;
        browserAdvertisingStarted = true;
        try
        {
            await transport.EnsureBleAdvertisingAsync(lifetime.Token);
        }
        catch (OperationCanceledException) when (disposed || lifetime.IsCancellationRequested)
        {
            return;
        }
        catch (Exception ex)
        {
            browserAdvertisingStarted = false;
            if (IsUiAlive)
            {
                AddLog($"Browser-Bluetooth konnte nicht gestartet werden: {ex.Message}");
                SetStatus("Browser-Bluetooth konnte nicht gestartet werden");
            }
            return;
        }
        if (IsUiAlive)
            UpdateBrowserCard();
    }

    private void UpdateBrowserCard()
    {
        if (!IsUiAlive)
            return;
        var secure = transport.CanSendSecurePayload;
        var browser = BrowserConnected;
        if (browser)
        {
            browserPill.SetState("BROWSER VERBUNDEN", StatusTone.Success);
            var name = string.IsNullOrWhiteSpace(connectedName) ? "Browser" : connectedName;
            browserStatus.Text = $"Sicher mit {name} verbunden. Wähle eine Datei bis 100 MB; der Browser muss sie zuerst annehmen.";
        }
        else if (transport.IsConnected && !secure)
        {
            browserPill.SetState("SAS BESTÄTIGEN", StatusTone.Warning);
            browserStatus.Text = "Ein Gerät baut die Verbindung auf. Vergleiche den SAS-Code auf beiden Seiten und bestätige ihn.";
        }
        else if (secure)
        {
            browserPill.SetState("ANDERES GERÄT VERBUNDEN", StatusTone.Neutral);
            browserStatus.Text = $"Die sichere Verbindung gehört zu {connectedName ?? "einem anderen Gerät"}, nicht zu einem Browser.";
        }
        else
        {
            browserPill.SetState("WARTET AUF BROWSER", StatusTone.Warning);
            browserStatus.Text = "Noch kein Browser verbunden. Ecosys ist im Bluetooth sichtbar.";
        }
        var canSend = browser && CanTransferFiles() && fileTransfers?.CanStartSend == true;
        sendToBrowserButton.Enabled = canSend;
        toolTip.SetToolTip(sendToBrowserButton, browser
            ? "Öffnet die Dateiauswahl und sendet verschlüsselt an den Browser."
            : "Erst muss sich ein Browser über die /web-Seite sicher verbinden und der SAS-Code bestätigt werden.");
        browserDeviceLabel.Text = $"Gerät in der Browser-Auswahl: Ecosys ({SafeDeviceName()})";
    }

    private async Task SendFileToBrowserAsync()
    {
        if (disposed || !IsUiAlive || fileTransfers is null || noiseIdentity is null)
            return;
        if (!BrowserConnected)
        {
            SetStatus("Kein Browser sicher verbunden");
            AddLog("Dateiversand an Browser abgebrochen: kein Browser sicher verbunden");
            return;
        }
        if (!CanTransferFiles() || !fileTransfers.CanStartSend)
        {
            SetStatus("Sichere Dateiübertragung ist nicht verfügbar");
            AddLog("Dateiversand an Browser abgebrochen: sichere Übertragung nicht verfügbar");
            return;
        }

        using var dialog = new OpenFileDialog
        {
            Title = "Datei an Browser senden",
            CheckFileExists = true,
            Multiselect = false,
            Filter = "Alle Dateien (*.*)|*.*"
        };
        if (dialog.ShowDialog(this) != DialogResult.OK)
            return;
        if (!BrowserConnected || !CanTransferFiles() || !fileTransfers.CanStartSend)
        {
            SetStatus("Browser-Verbindung ist nicht mehr verfügbar");
            AddLog("Dateiversand an Browser abgebrochen: Verbindung nicht mehr verfügbar");
            return;
        }
        SetStatus("Datei wird an Browser gesendet …");
        AddLog($"Datei an Browser ausgewählt: {Path.GetFileName(dialog.FileName)}");
        await fileTransfers.StartSendAsync(dialog.FileName);
    }

    private ScrollPage BuildClipboardPage()
    {
        var page = new ScrollPage();
        page.AddItem(new PageHeader(
            "ZWISCHENABLAGE",
            "Text sicher teilen.",
            "Die Zwischenablage wird nur nach ausdrücklicher Freigabe je gekoppeltem Gerät verschlüsselt übertragen und nicht gespeichert."), 16);

        var card = new GlassPanel { Height = 76 + InfoRow.RowHeight + 16 + 64 };
        var title = NewCardLabel("Text-Zwischenablage", Theme.CardTitle, Theme.Ink, new Point(24, 18), new Size(300, 24));
        var subtitle = NewCardLabel(
            "Nur Text · verschlüsselt · nur für dieses gekoppelte Gerät",
            Theme.BodySmall, Theme.Muted, new Point(24, 42), new Size(420, 20));

        clipboardToggleButton.Size = new Size(220, 40);
        clipboardToggleButton.TabIndex = 0;
        clipboardToggleButton.AccessibleDescription = "Erlaubt oder verbietet die verschlüsselte Zwischenablage nur für das aktuell verbundene, authentifizierte Gerät.";
        clipboardSendNowButton.Size = new Size(170, 40);
        clipboardSendNowButton.TabIndex = 1;
        clipboardSendNowButton.AccessibleName = "Zwischenablage jetzt senden";
        clipboardSendNowButton.AccessibleDescription = "Sendet den aktuellen lokalen Zwischenablagentext einmal verschlüsselt an das verbundene Gerät.";

        card.Controls.Add(title);
        card.Controls.Add(subtitle);
        card.Controls.Add(clipboardRow);
        card.Controls.Add(clipboardToggleButton);
        card.Controls.Add(clipboardSendNowButton);

        void LayoutClipboardCard()
        {
            var width = Math.Max(320, card.ClientSize.Width);
            title.Width = Math.Max(160, width - 48);
            subtitle.Width = Math.Max(160, width - 48);
            clipboardRow.SetBounds(24, 76, Math.Max(200, width - 48), InfoRow.RowHeight);
            var top = 76 + InfoRow.RowHeight + 16;
            clipboardToggleButton.Location = new Point(24, top);
            clipboardSendNowButton.Location = new Point(clipboardToggleButton.Right + 12, top);
        }

        card.Resize += (_, _) => LayoutClipboardCard();
        LayoutClipboardCard();
        page.AddItem(card, 16);

        var note = new CalloutCard();
        note.SetContent(
            Glyph.Clipboard,
            "Nur Text, nur verschlüsselt",
            "Kopierter Text wird nur übertragen, solange Ecosys aktiv ist und die Freigabe für das verbundene Gerät aktiv ist. Beim Empfang zeigt Ecosys einen kurzen Hinweis. Inhalte werden nicht gespeichert.");
        page.AddItem(note, 0);
        return page;
    }

    private static Label NewCardLabel(string text, Font font, Color color, Point location, Size size) => new()
    {
        Text = text,
        Font = font,
        ForeColor = color,
        BackColor = Color.Transparent,
        AutoSize = false,
        AutoEllipsis = true,
        UseMnemonic = false,
        Location = location,
        Size = size
    };

    private ScrollPage BuildCameraPage()
    {
        var page = new ScrollPage();
        page.AddItem(new PageHeader(
            "CONTINUITY-KAMERA",
            "iPhone als Webcam.",
            "Der iPhone-Kamerastream wird verschlüsselt über Noise XX empfangen und als virtuelle Kamera für Zoom, Teams und Browser bereitgestellt. Der SAS-Code bleibt wie gewohnt sichtbar."), 16);

        page.AddItem(BuildCameraDeviceCard(), 16);
        page.AddItem(BuildCameraStreamCard(), 16);
        page.AddItem(BuildCameraVirtualCard(), 0);
        return page;
    }

    private GlassPanel BuildCameraDeviceCard()
    {
        var card = new GlassPanel { Height = 172 };

        var badge = new IconBadge
        {
            Glyph = Glyph.Phone,
            Size = new Size(44, 44),
            Location = new Point(24, 22)
        };
        badge.SetTone(StatusTone.Success);

        var title = NewCardLabel("iPhone auswählen", Theme.CardTitle, Theme.Ink, new Point(80, 22), new Size(280, 22));
        var subtitle = NewCardLabel(
            "Wähle ein Ecosys-Gerät im selben WLAN und verbinde es sicher. Beim ersten Kontakt vergleichst du den SAS-Code auf beiden Geräten.",
            Theme.BodySmall, Theme.Muted, new Point(80, 46), new Size(520, 34));
        subtitle.AutoEllipsis = false;

        cameraDeviceCombo.DropDownStyle = ComboBoxStyle.DropDownList;
        cameraDeviceCombo.FlatStyle = FlatStyle.Flat;
        cameraDeviceCombo.BackColor = Theme.Input;
        cameraDeviceCombo.ForeColor = Theme.Ink;
        cameraDeviceCombo.Font = Theme.Body;
        cameraDeviceCombo.AccessibleName = "Ecosys-Gerät auswählen";
        cameraDeviceCombo.AccessibleDescription = "Liste der gefundenen Ecosys-Geräte. Mit Verbinden wird der sichere Noise-Kanal aufgebaut.";
        cameraDeviceCombo.SelectedIndexChanged += (_, _) =>
        {
            cameraSelectedDeviceId = (cameraDeviceCombo.SelectedItem as CameraDeviceItem)?.Device.Id;
            UpdateCameraUi();
        };
        cameraDeviceCombo.Location = new Point(24, 92);
        cameraDeviceCombo.Size = new Size(360, 30);

        cameraConnectButton.Size = new Size(150, 38);
        cameraConnectButton.Location = new Point(394, 88);
        cameraConnectButton.AccessibleName = "Mit ausgewähltem iPhone verbinden";
        cameraConnectButton.AccessibleDescription = "Baut eine verschlüsselte Noise-XX-Verbindung zum ausgewählten Gerät auf.";
        cameraConnectButton.Click += async (_, _) => await ConnectCameraDeviceAsync();

        cameraScanButton.Size = new Size(178, 38);
        cameraScanButton.Location = new Point(554, 88);
        cameraScanButton.AccessibleDescription = "Sucht erneut nach Ecosys-Geräten in der Nähe.";
        cameraScanButton.Click += async (_, _) => await ScanAsync(TransportKind.Network);

        cameraConnectionLabel.Font = Theme.BodySmall;
        cameraConnectionLabel.ForeColor = Theme.Muted;
        cameraConnectionLabel.BackColor = Color.Transparent;
        cameraConnectionLabel.AutoSize = false;
        cameraConnectionLabel.AutoEllipsis = true;
        cameraConnectionLabel.UseMnemonic = false;
        cameraConnectionLabel.Location = new Point(24, 136);
        cameraConnectionLabel.Size = new Size(700, 20);
        cameraConnectionLabel.Text = "Nicht verbunden";

        card.Controls.Add(badge);
        card.Controls.Add(title);
        card.Controls.Add(subtitle);
        card.Controls.Add(cameraDeviceCombo);
        card.Controls.Add(cameraConnectButton);
        card.Controls.Add(cameraScanButton);
        card.Controls.Add(cameraConnectionLabel);

        void LayoutCard()
        {
            var width = Math.Max(320, card.ClientSize.Width);
            var headerWidth = Math.Max(160, width - 80 - 24);
            title.Width = headerWidth;
            subtitle.Width = headerWidth;
            var comboWidth = Math.Max(150, Math.Min(360, width - 48 - cameraConnectButton.Width - cameraScanButton.Width - 28));
            cameraDeviceCombo.SetBounds(24, 92, comboWidth, 30);
            cameraConnectButton.Location = new Point(cameraDeviceCombo.Right + 10, 88);
            cameraScanButton.Location = new Point(cameraConnectButton.Right + 10, 88);
            cameraConnectionLabel.Width = Math.Max(160, width - 48);
        }

        card.Resize += (_, _) => LayoutCard();
        LayoutCard();
        return card;
    }

    private GlassPanel BuildCameraStreamCard()
    {
        var card = new GlassPanel { Height = 566 };

        var badge = new IconBadge
        {
            Glyph = Glyph.Camera,
            Size = new Size(44, 44),
            Location = new Point(24, 22)
        };
        badge.SetTone(StatusTone.Success);

        var title = NewCardLabel("Live-Vorschau", Theme.CardTitle, Theme.Ink, new Point(80, 22), new Size(280, 22));
        var subtitle = NewCardLabel(
            "H.264 · 1280×720 · 15 fps. Das iPhone muss Ecosys geöffnet haben; erlaube Ecosys in der Windows-Firewall für private Netzwerke.",
            Theme.BodySmall, Theme.Muted, new Point(80, 46), new Size(520, 34));
        subtitle.AutoEllipsis = false;

        cameraPill.ShowDot = true;
        cameraPill.SetState("NICHT VERBUNDEN", StatusTone.Neutral);
        cameraPill.AccessibleDescription = "Zeigt den Zustand der Continuity-Kamera.";

        cameraPreview.Location = new Point(24, 96);
        cameraPreview.Size = new Size(600, 300);
        cameraPreview.AccessibleName = "Live-Vorschau des iPhone-Kamerabilds";

        cameraDetailLabel.Font = Theme.BodySmall;
        cameraDetailLabel.ForeColor = Theme.Muted;
        cameraDetailLabel.BackColor = Color.Transparent;
        cameraDetailLabel.AutoSize = false;
        cameraDetailLabel.AutoEllipsis = false;
        cameraDetailLabel.UseMnemonic = false;
        cameraDetailLabel.Location = new Point(24, 406);
        cameraDetailLabel.Size = new Size(600, 40);
        cameraDetailLabel.Text = "Noch keine Verbindung. Verbinde ein iPhone, um die Kamera zu starten.";

        cameraStatsLabel.Font = Theme.MonoSmall;
        cameraStatsLabel.ForeColor = Theme.Faint;
        cameraStatsLabel.BackColor = Color.Transparent;
        cameraStatsLabel.AutoSize = false;
        cameraStatsLabel.AutoEllipsis = true;
        cameraStatsLabel.UseMnemonic = false;
        cameraStatsLabel.Location = new Point(24, 450);
        cameraStatsLabel.Size = new Size(600, 20);
        cameraStatsLabel.Text = "Frames: 0 · verworfen: 0";

        cameraToggleButton.Size = new Size(230, 42);
        cameraToggleButton.Location = new Point(24, 492);
        cameraToggleButton.Enabled = false;
        cameraToggleButton.AccessibleDescription = "Startet oder stoppt die verschlüsselte Kameraübertragung vom iPhone.";
        cameraToggleButton.Click += async (_, _) => await ToggleCameraAsync();

        var note = NewCardLabel(
            "Bei einem Verbindungsabbruch zeigt die virtuelle Kamera ein schwarzes Bild, bis die Verbindung wieder steht.",
            Theme.BodySmall, Theme.Faint, new Point(270, 494), new Size(400, 38));
        note.AutoEllipsis = false;

        card.Controls.Add(badge);
        card.Controls.Add(title);
        card.Controls.Add(subtitle);
        card.Controls.Add(cameraPill);
        card.Controls.Add(cameraPreview);
        card.Controls.Add(cameraDetailLabel);
        card.Controls.Add(cameraStatsLabel);
        card.Controls.Add(cameraToggleButton);
        card.Controls.Add(note);

        void LayoutCard()
        {
            var width = Math.Max(320, card.ClientSize.Width);
            cameraPill.Location = new Point(Math.Max(24, width - 24 - cameraPill.Width), 26);
            var headerWidth = Math.Max(160, width - 80 - 24 - cameraPill.Width - 16);
            title.Width = headerWidth;
            subtitle.Width = headerWidth;
            var contentWidth = Math.Max(200, width - 48);
            var previewHeight = Math.Max(180, (int)Math.Round(contentWidth * 9.0 / 16.0));
            previewHeight = Math.Min(previewHeight, 420);
            cameraPreview.SetBounds(24, 96, contentWidth, previewHeight);
            var detailTop = cameraPreview.Bottom + 10;
            cameraDetailLabel.SetBounds(24, detailTop, contentWidth, 40);
            cameraStatsLabel.SetBounds(24, cameraDetailLabel.Bottom + 4, contentWidth, 20);
            var buttonTop = cameraStatsLabel.Bottom + 14;
            cameraToggleButton.Location = new Point(24, buttonTop);
            note.Location = new Point(cameraToggleButton.Right + 12, buttonTop + 2);
            note.Size = new Size(Math.Max(120, width - cameraToggleButton.Right - 12 - 24), 38);
            card.Height = buttonTop + 64;
        }

        card.Resize += (_, _) => LayoutCard();
        LayoutCard();
        return card;
    }

    private GlassPanel BuildCameraVirtualCard()
    {
        var card = new GlassPanel { Height = 262 };

        var title = NewCardLabel("Virtuelle Kamera", Theme.CardTitle, Theme.Ink, new Point(24, 18), new Size(400, 24));
        var subtitle = NewCardLabel(
            "Andere Programme sehen den iPhone-Stream als echte Webcam – ohne Cloud und ohne zusätzliche Software.",
            Theme.BodySmall, Theme.Muted, new Point(24, 44), new Size(600, 20));

        cameraVirtualNameRow.Location = new Point(24, 76);
        cameraVirtualNameRow.Size = new Size(600, InfoRow.RowHeight);
        cameraVirtualNameRow.SetContent(
            "Kamera-Name",
            Glyph.Computer,
            "Sichtbar in Zoom, Teams und im Browser.",
            camera?.VirtualCameraName ?? VirtualCameraContract.CameraName,
            StatusTone.Success,
            false);

        cameraVirtualStateRow.ShowSeparator = false;
        cameraVirtualStateRow.Location = new Point(24, 76 + InfoRow.RowHeight);
        cameraVirtualStateRow.Size = new Size(600, InfoRow.RowHeight);
        cameraVirtualStateRow.SetContent(
            "Status",
            Glyph.ShieldCheck,
            "Wird geprüft …",
            "Unbekannt",
            StatusTone.Neutral,
            false);

        cameraVirtualHintLabel.Font = Theme.BodySmall;
        cameraVirtualHintLabel.ForeColor = Theme.Faint;
        cameraVirtualHintLabel.BackColor = Color.Transparent;
        cameraVirtualHintLabel.AutoSize = false;
        cameraVirtualHintLabel.AutoEllipsis = false;
        cameraVirtualHintLabel.UseMnemonic = false;
        cameraVirtualHintLabel.Location = new Point(24, 76 + InfoRow.RowHeight * 2 + 8);
        cameraVirtualHintLabel.Size = new Size(600, 40);
        cameraVirtualHintLabel.Text = string.Empty;

        card.Controls.Add(title);
        card.Controls.Add(subtitle);
        card.Controls.Add(cameraVirtualNameRow);
        card.Controls.Add(cameraVirtualStateRow);
        card.Controls.Add(cameraVirtualHintLabel);

        void LayoutCard()
        {
            var width = Math.Max(320, card.ClientSize.Width);
            subtitle.Width = Math.Max(160, width - 48);
            cameraVirtualNameRow.SetBounds(24, 76, Math.Max(200, width - 48), InfoRow.RowHeight);
            cameraVirtualStateRow.SetBounds(24, 76 + InfoRow.RowHeight, Math.Max(200, width - 48), InfoRow.RowHeight);
            cameraVirtualHintLabel.SetBounds(24, 76 + InfoRow.RowHeight * 2 + 8, Math.Max(200, width - 48), 40);
        }

        card.Resize += (_, _) => LayoutCard();
        LayoutCard();
        return card;
    }

    private ScrollPage BuildFilesPage()
    {
        var page = new ScrollPage();
        page.AddItem(new PageHeader(
            "DATEIEN & TEILEN",
            "Dateien sicher übertragen.",
            "Dateien gehen verschlüsselt über den authentifizierten Noise-Kanal. Der Empfänger muss zustimmen, und Ecosys prüft jede Datei per SHA-256."), 16);

        page.AddItem(BuildSendFileCard(), 16);
        page.AddItem(BuildReceiveFileCard(), 16);

        var channelCard = BuildChannelCard();
        page.AddItem(channelCard, 16);

        var note = new CalloutCard();
        note.SetContent(
            Glyph.ShieldCheck,
            "Erst prüfen, dann speichern",
            "Eingehende Dateien werden erst nach deiner Zustimmung angenommen und nur nach erfolgreicher SHA-256-Prüfung in deinem Downloads-Ordner abgelegt. Unvollständige Dateien werden gelöscht. Text aus der Zwischenablage wird nur nach ausdrücklicher Freigabe im Bereich „Zwischenablage“ verschlüsselt geteilt und nicht gespeichert.");
        page.AddItem(note, 0);
        return page;
    }

    private GlassPanel BuildSendFileCard()
    {
        var card = new GlassPanel { Height = 252 };

        var badge = new IconBadge
        {
            Glyph = Glyph.Folder,
            Size = new Size(44, 44),
            Location = new Point(24, 22)
        };
        badge.SetTone(StatusTone.Success);

        var title = NewCardLabel("Datei senden", Theme.CardTitle, Theme.Ink, new Point(80, 22), new Size(280, 22));
        var subtitle = NewCardLabel(
            "Wähle eine Datei bis 100 MB. Das andere Gerät muss den Empfang bestätigen.",
            Theme.BodySmall, Theme.Muted, new Point(80, 46), new Size(400, 34));
        subtitle.AutoEllipsis = false;

        sendFilePill.ShowDot = true;
        sendFilePill.SetState("NICHT VERBUNDEN", StatusTone.Neutral);
        sendFilePill.AccessibleDescription = "Zeigt den Zustand der Dateiübertragung.";

        sendFileLabel.Font = Theme.BodyStrong;
        sendFileLabel.ForeColor = Theme.Ink;
        sendFileLabel.BackColor = Color.Transparent;
        sendFileLabel.AutoSize = false;
        sendFileLabel.AutoEllipsis = true;
        sendFileLabel.UseMnemonic = false;
        sendFileLabel.Location = new Point(24, 94);
        sendFileLabel.Size = new Size(600, 22);
        sendFileLabel.Text = "Keine Datei ausgewählt";

        sendFileDetail.Font = Theme.BodySmall;
        sendFileDetail.ForeColor = Theme.Muted;
        sendFileDetail.BackColor = Color.Transparent;
        sendFileDetail.AutoSize = false;
        sendFileDetail.AutoEllipsis = true;
        sendFileDetail.UseMnemonic = false;
        sendFileDetail.Location = new Point(24, 118);
        sendFileDetail.Size = new Size(600, 22);

        sendFileProgress.Visible = false;
        sendFileProgress.Location = new Point(24, 154);
        sendFileProgress.Size = new Size(600, 10);
        sendFileProgress.AccessibleName = "Fortschritt beim Senden";

        sendFileProgressLabel.Visible = false;
        sendFileProgressLabel.Font = Theme.BodySmall;
        sendFileProgressLabel.ForeColor = Theme.Faint;
        sendFileProgressLabel.BackColor = Color.Transparent;
        sendFileProgressLabel.AutoSize = false;
        sendFileProgressLabel.AutoEllipsis = true;
        sendFileProgressLabel.UseMnemonic = false;
        sendFileProgressLabel.Location = new Point(24, 170);
        sendFileProgressLabel.Size = new Size(600, 20);

        chooseFileButton.Size = new Size(180, 38);
        chooseFileButton.Location = new Point(24, 198);
        chooseFileButton.AccessibleDescription = "Öffnet die Dateiauswahl und danach die Wegewahl (Bluetooth oder Netzwerk). Die Datei wird erst nach Annahme durch das andere Gerät gesendet.";

        fileDevicesButton.Size = new Size(180, 38);
        fileDevicesButton.Location = new Point(214, 198);
        fileDevicesButton.AccessibleDescription = "Wechselt zur Geräteübersicht, um eine sichere Verbindung aufzubauen.";

        nfcSendButton.Size = new Size(180, 38);
        nfcSendButton.Location = new Point(404, 198);
        nfcSendButton.Enabled = false;
        nfcSendButton.AccessibleName = "Mit NFC senden";
        nfcSendButton.AccessibleDescription = "Liest per NFC-Leser die Bestätigung des Android-Geräts und startet danach die Übertragung über die bestehende sichere Verbindung.";

        card.Controls.Add(badge);
        card.Controls.Add(title);
        card.Controls.Add(subtitle);
        card.Controls.Add(sendFilePill);
        card.Controls.Add(sendFileLabel);
        card.Controls.Add(sendFileDetail);
        card.Controls.Add(sendFileProgress);
        card.Controls.Add(sendFileProgressLabel);
        card.Controls.Add(chooseFileButton);
        card.Controls.Add(fileDevicesButton);
        card.Controls.Add(nfcSendButton);

        void LayoutCard()
        {
            var width = Math.Max(320, card.ClientSize.Width);
            sendFilePill.Location = new Point(Math.Max(24, width - 24 - sendFilePill.Width), 26);
            var headerWidth = Math.Max(160, width - 80 - 24 - sendFilePill.Width - 16);
            title.Width = headerWidth;
            subtitle.Width = headerWidth;
            var contentWidth = Math.Max(200, width - 48);
            sendFileLabel.Width = contentWidth;
            sendFileDetail.Width = contentWidth;
            sendFileProgress.Width = contentWidth;
            sendFileProgressLabel.Width = contentWidth;
            fileDevicesButton.Location = new Point(24 + chooseFileButton.Width + 10, 198);
            nfcSendButton.Location = new Point(fileDevicesButton.Right + 10, 198);
        }

        layoutSendFileCard = LayoutCard;
        card.Resize += (_, _) => LayoutCard();
        LayoutCard();
        return card;
    }

    private GlassPanel BuildReceiveFileCard()
    {
        var card = new GlassPanel { Height = 252 };

        var badge = new IconBadge
        {
            Glyph = Glyph.ArrowRight,
            Size = new Size(44, 44),
            Location = new Point(24, 22)
        };
        badge.SetTone(StatusTone.Neutral);

        var title = NewCardLabel("Datei empfangen", Theme.CardTitle, Theme.Ink, new Point(80, 22), new Size(280, 22));
        var subtitle = NewCardLabel(
            "Eingehende Dateien werden erst nach deiner Zustimmung gespeichert und vor dem Ablegen per SHA-256 geprüft.",
            Theme.BodySmall, Theme.Muted, new Point(80, 46), new Size(400, 34));
        subtitle.AutoEllipsis = false;

        receiveFilePill.ShowDot = true;
        receiveFilePill.SetState("NICHT VERBUNDEN", StatusTone.Neutral);
        receiveFilePill.AccessibleDescription = "Zeigt den Zustand des Dateiempfangs.";

        receiveFileLabel.Font = Theme.BodyStrong;
        receiveFileLabel.ForeColor = Theme.Ink;
        receiveFileLabel.BackColor = Color.Transparent;
        receiveFileLabel.AutoSize = false;
        receiveFileLabel.AutoEllipsis = true;
        receiveFileLabel.UseMnemonic = false;
        receiveFileLabel.Location = new Point(24, 94);
        receiveFileLabel.Size = new Size(600, 22);
        receiveFileLabel.Text = "Kein eingehendes Angebot";

        receiveFileDetail.Font = Theme.BodySmall;
        receiveFileDetail.ForeColor = Theme.Muted;
        receiveFileDetail.BackColor = Color.Transparent;
        receiveFileDetail.AutoSize = false;
        receiveFileDetail.AutoEllipsis = true;
        receiveFileDetail.UseMnemonic = false;
        receiveFileDetail.Location = new Point(24, 118);
        receiveFileDetail.Size = new Size(600, 22);

        receiveFileProgress.Visible = false;
        receiveFileProgress.Location = new Point(24, 154);
        receiveFileProgress.Size = new Size(600, 10);
        receiveFileProgress.AccessibleName = "Fortschritt beim Empfangen";

        receiveFileProgressLabel.Visible = false;
        receiveFileProgressLabel.Font = Theme.BodySmall;
        receiveFileProgressLabel.ForeColor = Theme.Faint;
        receiveFileProgressLabel.BackColor = Color.Transparent;
        receiveFileProgressLabel.AutoSize = false;
        receiveFileProgressLabel.AutoEllipsis = true;
        receiveFileProgressLabel.UseMnemonic = false;
        receiveFileProgressLabel.Location = new Point(24, 170);
        receiveFileProgressLabel.Size = new Size(600, 20);

        receiveFilePathLabel.Visible = false;
        receiveFilePathLabel.Font = Theme.MonoSmall;
        receiveFilePathLabel.ForeColor = Theme.Faint;
        receiveFilePathLabel.BackColor = Color.Transparent;
        receiveFilePathLabel.AutoSize = false;
        receiveFilePathLabel.AutoEllipsis = true;
        receiveFilePathLabel.UseMnemonic = false;
        receiveFilePathLabel.Location = new Point(24, 198);
        receiveFilePathLabel.Size = new Size(600, 38);

        card.Controls.Add(badge);
        card.Controls.Add(title);
        card.Controls.Add(subtitle);
        card.Controls.Add(receiveFilePill);
        card.Controls.Add(receiveFileLabel);
        card.Controls.Add(receiveFileDetail);
        card.Controls.Add(receiveFileProgress);
        card.Controls.Add(receiveFileProgressLabel);
        card.Controls.Add(receiveFilePathLabel);

        void LayoutCard()
        {
            var width = Math.Max(320, card.ClientSize.Width);
            receiveFilePill.Location = new Point(Math.Max(24, width - 24 - receiveFilePill.Width), 26);
            var headerWidth = Math.Max(160, width - 80 - 24 - receiveFilePill.Width - 16);
            title.Width = headerWidth;
            subtitle.Width = headerWidth;
            var contentWidth = Math.Max(200, width - 48);
            receiveFileLabel.Width = contentWidth;
            receiveFileDetail.Width = contentWidth;
            receiveFileProgress.Width = contentWidth;
            receiveFileProgressLabel.Width = contentWidth;
            receiveFilePathLabel.Width = contentWidth;
        }

        layoutReceiveFileCard = LayoutCard;
        card.Resize += (_, _) => LayoutCard();
        LayoutCard();
        return card;
    }

    private ScrollPage BuildSecurityPage()
    {
        var page = new ScrollPage();
        page.AddItem(new PageHeader(
            "SICHERHEIT",
            "Sicher verbunden. Ohne Umwege.",
            "Ecosys authentifiziert jedes Gerät, bevor Daten fließen – direkt zwischen deinen Geräten."), 16);

        var stateCard = new GlassPanel { Height = 190 };
        var badge = new IconBadge
        {
            Glyph = Glyph.ShieldCheck,
            Size = new Size(52, 52),
            Location = new Point(24, 24)
        };
        badge.SetTone(StatusTone.Success);

        securityTitle.Text = "Noch keine sichere Sitzung";
        securityTitle.Font = Theme.CardTitle;
        securityTitle.ForeColor = Theme.Ink;
        securityTitle.BackColor = Color.Transparent;
        securityTitle.AutoSize = false;
        securityTitle.AutoEllipsis = true;
        securityTitle.Location = new Point(92, 28);
        securityTitle.Size = new Size(420, 26);

        var coreCaption = new Label
        {
            Text = "NOISE XX · RUST-SICHERHEITSKERN",
            Font = Theme.Section,
            ForeColor = Theme.Faint,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(92, 56)
        };

        securityPill.SetState("NICHT VERBUNDEN", StatusTone.Neutral);
        securityPill.Location = new Point(stateCard.Width - 24 - securityPill.Width, 28);

        securityDetail.Text = "Verbinde ein Gerät, um den authentifizierten Noise-XX-Kanal aufzubauen.";
        securityDetail.Font = Theme.BodySmall;
        securityDetail.ForeColor = Theme.Muted;
        securityDetail.BackColor = Color.Transparent;
        securityDetail.AutoSize = false;
        securityDetail.AutoEllipsis = true;
        securityDetail.Location = new Point(24, 100);
        securityDetail.Size = new Size(600, 56);

        stateCard.Controls.Add(badge);
        stateCard.Controls.Add(securityTitle);
        stateCard.Controls.Add(coreCaption);
        stateCard.Controls.Add(securityPill);
        stateCard.Controls.Add(securityDetail);
        stateCard.Resize += (_, _) =>
        {
            var width = Math.Max(320, stateCard.ClientSize.Width);
            securityTitle.Width = Math.Max(160, width - 92 - 24 - securityPill.Width - 12);
            securityDetail.Width = Math.Max(200, width - 48);
            securityPill.Location = new Point(Math.Max(24, width - 24 - securityPill.Width), 28);
        };
        page.AddItem(stateCard, 16);

        var protection = new InfoRow();
        protection.SetContent(
            "Noise XX",
            Glyph.ShieldCheck,
            "Jede Sitzung wird gegenseitig authentifiziert und verschlüsselt.",
            "",
            StatusTone.Success,
            false);
        var sas = new InfoRow();
        sas.SetContent(
            "SAS-Abgleich",
            Glyph.Key,
            "Beim ersten Kontakt bestätigst du einen Code auf beiden Geräten.",
            "",
            StatusTone.Warning,
            false);
        var dpapi = new InfoRow();
        dpapi.SetContent(
            "DPAPI-Schutz",
            Glyph.Lock,
            "Der private Geräteschlüssel bleibt lokal und ist an dein Windows-Konto gebunden.",
            "",
            StatusTone.Neutral,
            false);
        var noCloud = new InfoRow();
        noCloud.SetContent(
            "Ohne Cloud",
            Glyph.Devices,
            "Keine Konten, keine Server, keine Weitergabe an Dritte.",
            "",
            StatusTone.Success,
            false);

        page.AddItem(BuildInfoCard(
            "So schützt dich Ecosys",
            "Vier Schichten, ein direkter Weg.",
            protection,
            sas,
            dpapi,
            noCloud,
            peerIntegrityRow), 16);

        var coreCard = new GlassPanel { Height = 168 };
        var coreTitle = new Label
        {
            Text = "Sicherheitskern",
            Font = Theme.CardTitle,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(24, 18)
        };
        noiseSecurityDetail.Text = "Rust-Sicherheitskern wird initialisiert …";
        noiseSecurityDetail.Font = Theme.BodySmall;
        noiseSecurityDetail.ForeColor = Theme.Muted;
        noiseSecurityDetail.BackColor = Color.Transparent;
        noiseSecurityDetail.AutoSize = false;
        noiseSecurityDetail.AutoEllipsis = true;
        noiseSecurityDetail.Location = new Point(24, 46);
        noiseSecurityDetail.Size = new Size(600, 52);
        peerIntegrityLabel.Text = string.Empty;
        peerIntegrityLabel.Font = Theme.BodySmall;
        peerIntegrityLabel.ForeColor = Theme.Warning;
        peerIntegrityLabel.BackColor = Color.Transparent;
        peerIntegrityLabel.AutoSize = false;
        peerIntegrityLabel.AutoEllipsis = false;
        peerIntegrityLabel.Location = new Point(24, 100);
        peerIntegrityLabel.Size = new Size(600, 52);
        peerIntegrityLabel.TabStop = false;

        coreCard.Controls.Add(coreTitle);
        coreCard.Controls.Add(noiseSecurityDetail);
        coreCard.Controls.Add(peerIntegrityLabel);
        coreCard.Resize += (_, _) =>
        {
            noiseSecurityDetail.Width = Math.Max(200, coreCard.ClientSize.Width - 48);
            peerIntegrityLabel.Width = Math.Max(200, coreCard.ClientSize.Width - 48);
        };
        page.AddItem(coreCard, 0);
        return page;
    }

    private ScrollPage BuildSettingsPage()
    {
        var page = new ScrollPage();
        page.AddItem(new PageHeader(
            "EINSTELLUNGEN",
            "Alles übersichtlich an einem Ort.",
            "Gerät, Sicherheit und Darstellung – klar gruppiert und ohne versteckte Schalter."), 16);

        page.AddItem(BuildIdentityCard(), 16);
        page.AddItem(BuildClientIntegrityCard(), 16);

        var keyRow = new InfoRow();
        keyRow.SetContent(
            "SAS-Bestätigung",
            Glyph.Key,
            "Beim ersten Kontakt vergleichst du einen Code auf beiden Geräten.",
            "Erforderlich",
            StatusTone.Neutral,
            false);
        var dpapiRow = new InfoRow();
        dpapiRow.SetContent(
            "Lokaler Schlüsselschutz",
            Glyph.Lock,
            "Der private Geräteschlüssel ist mit Windows DPAPI geschützt.",
            "DPAPI",
            StatusTone.Neutral,
            false);
        settingsFileRow.SetContent(
            "Dateiübertragung",
            Glyph.Folder,
            "Status wird geprüft …",
            "Gesperrt",
            StatusTone.Neutral,
            false);
        settingsClipboardRow.SetContent(
            "Zwischenablage",
            Glyph.Clipboard,
            "Wird geprüft …",
            "Gesperrt",
            StatusTone.Neutral,
            false);

        page.AddItem(BuildInfoCard(
            "Sicherheit & Datenschutz",
            "Was Ecosys lokal schützt.",
            settingsNoiseRow,
            keyRow,
            dpapiRow,
            settingsFileRow,
            settingsClipboardRow), 16);

        var contrastRow = new InfoRow();
        contrastRow.SetContent(
            "Hoher Kontrast",
            Glyph.Info,
            "Windows-Farben und Kontraste werden respektiert.",
            SystemInformation.HighContrast ? "Aktiv" : "Standard",
            StatusTone.Neutral,
            false);
        var keyboardRow = new InfoRow();
        keyboardRow.SetContent(
            "Tastaturbedienung",
            Glyph.Key,
            "Tab, Pfeiltasten, Enter und Esc bedienen die Oberfläche.",
            "Unterstützt",
            StatusTone.Neutral,
            false);

        page.AddItem(BuildInfoCard(
            "Darstellung & System",
            "Ecosys folgt den Windows-Einstellungen.",
            settingsMotionRow,
            contrastRow,
            keyboardRow), 16);

        versionLabel.Text = $"Ecosys {typeof(EcosysForm).Assembly.GetName().Version?.ToString(3) ?? "0.1.0"} · Windows";
        versionLabel.Font = Theme.Tiny;
        versionLabel.ForeColor = Theme.Faint;
        versionLabel.BackColor = Theme.Page;
        versionLabel.AutoSize = false;
        versionLabel.TextAlign = ContentAlignment.MiddleCenter;
        versionLabel.Height = 24;
        page.AddItem(versionLabel, 0);
        return page;
    }

    private GlassPanel BuildClientIntegrityCard()
    {
        var card = new GlassPanel { Height = 500 };
        var title = NewCardLabel("Build-Schutz & Updates", Theme.CardTitle, Theme.Ink, new Point(24, 18), new Size(400, 24));
        var subtitle = NewCardLabel(
            "Signierte Builds, signierte Dateien und Updates – lokal geprüft mit dem Projekt-Schlüssel.",
            Theme.BodySmall, Theme.Muted, new Point(24, 44), new Size(600, 20));

        ownBuildRow.SetContent(
            "Build-Ausweis",
            Glyph.ShieldCheck,
            "Wird geprüft …",
            "Unbekannt",
            StatusTone.Neutral,
            false);
        officialClientsRow.SetContent(
            "Nur offizielle Clients zulassen",
            Glyph.ShieldCheck,
            "Lehnt Verbindungen zu unsignierten oder fremden Clients ab.",
            updateSettings.RequireOfficialClients ? "An" : "Aus",
            updateSettings.RequireOfficialClients ? StatusTone.Success : StatusTone.Neutral,
            false);
        autoUpdateRow.SetContent(
            "Automatische Updates",
            Glyph.Sync,
            "Prüft beim Start GitHub Releases und installiert nur signierte Pakete.",
            updateSettings.AutomaticUpdates ? "An" : "Aus",
            updateSettings.AutomaticUpdates ? StatusTone.Success : StatusTone.Neutral,
            false);
        offlineVerifyRow.SetContent(
            "Offline-Prüfung",
            Glyph.Folder,
            "Prüft Dateien mit dem gespeicherten Geräteschlüssel (z. B. von USB).",
            "Bereit",
            StatusTone.Neutral,
            false);

        var rowsTop = 76;
        ownBuildRow.SetBounds(24, rowsTop, 600, InfoRow.RowHeight);
        officialClientsRow.SetBounds(24, rowsTop + InfoRow.RowHeight, 600, InfoRow.RowHeight);
        autoUpdateRow.SetBounds(24, rowsTop + InfoRow.RowHeight * 2, 600, InfoRow.RowHeight);
        offlineVerifyRow.SetBounds(24, rowsTop + InfoRow.RowHeight * 3, 600, InfoRow.RowHeight);

        var buttonsTop = rowsTop + InfoRow.RowHeight * 4 + 14;
        officialClientsButton.Size = new Size(280, 40);
        officialClientsButton.AccessibleDescription = "Wenn aktiv, werden Verbindungen zu unsignierten oder fremden Clients abgelehnt.";
        autoUpdateButton.Size = new Size(240, 40);
        autoUpdateButton.AccessibleDescription = "Schaltet die automatische Update-Prüfung beim Start ein oder aus.";
        updateCheckButton.Size = new Size(220, 40);
        updateCheckButton.AccessibleDescription = "Prüft GitHub Releases auf eine signierte neue Version.";
        offlineUpdateButton.Size = new Size(280, 40);
        offlineUpdateButton.AccessibleDescription = "Installiert ein signiertes Update aus einer Datei oder einem USB-Stick.";
        offlineVerifyButton.Size = new Size(220, 40);
        offlineVerifyButton.AccessibleDescription = "Prüft eine Datei und ihr Manifest offline gegen bekannte Geräteschlüssel.";

        card.Controls.Add(title);
        card.Controls.Add(subtitle);
        card.Controls.Add(ownBuildRow);
        card.Controls.Add(officialClientsRow);
        card.Controls.Add(autoUpdateRow);
        card.Controls.Add(offlineVerifyRow);
        card.Controls.Add(officialClientsButton);
        card.Controls.Add(autoUpdateButton);
        card.Controls.Add(updateCheckButton);
        card.Controls.Add(offlineUpdateButton);
        card.Controls.Add(offlineVerifyButton);

        void LayoutCard()
        {
            var width = Math.Max(320, card.ClientSize.Width);
            title.Width = Math.Max(160, width - 48);
            subtitle.Width = Math.Max(160, width - 48);
            foreach (var row in new[] { ownBuildRow, officialClientsRow, autoUpdateRow, offlineVerifyRow })
                row.SetBounds(24, row.Top, Math.Max(200, width - 48), InfoRow.RowHeight);
            var top = buttonsTop;
            officialClientsButton.Location = new Point(24, top);
            autoUpdateButton.Location = new Point(officialClientsButton.Right + 12, top);
            top += 50;
            updateCheckButton.Location = new Point(24, top);
            offlineUpdateButton.Location = new Point(updateCheckButton.Right + 12, top);
            offlineVerifyButton.Location = new Point(offlineUpdateButton.Right + 12, top);
            card.Height = top + 64;
        }

        card.Resize += (_, _) => LayoutCard();
        LayoutCard();
        return card;
    }

    private GlassPanel BuildIdentityCard()
    {
        var card = new GlassPanel { Height = 166 };

        var badge = new IconBadge
        {
            Glyph = Glyph.Computer,
            Size = new Size(44, 44),
            Location = new Point(24, 24)
        };
        badge.SetTone(StatusTone.Neutral);

        var name = new Label
        {
            Text = Environment.MachineName,
            Font = Theme.CardTitle,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(84, 24),
            Size = new Size(360, 26)
        };
        var platform = new Label
        {
            Text = "Windows · Ecosys",
            Font = Theme.BodySmall,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(84, 50)
        };
        var idCaption = new Label
        {
            Text = "GERÄTE-ID · LEGACY",
            Font = Theme.Section,
            ForeColor = Theme.Faint,
            BackColor = Color.Transparent,
            AutoSize = true,
            Location = new Point(24, 96)
        };
        localIdLabel.Text = "wird geladen";
        localIdLabel.Font = Theme.Mono;
        localIdLabel.ForeColor = Theme.Muted;
        localIdLabel.BackColor = Color.Transparent;
        localIdLabel.AutoSize = false;
        localIdLabel.AutoEllipsis = true;
        localIdLabel.Location = new Point(24, 114);
        localIdLabel.Size = new Size(360, 22);

        settingsButton.Size = new Size(210, 38);
        settingsButton.Anchor = AnchorStyles.Top | AnchorStyles.Right;
        settingsButton.Location = new Point(card.Width - 24 - settingsButton.Width, 24);
        settingsButton.AccessibleDescription = "Öffnet die Bluetooth-Einstellungen von Windows.";

        wlanButton.Size = new Size(210, 38);
        wlanButton.Anchor = AnchorStyles.Top | AnchorStyles.Right;
        wlanButton.Location = new Point(card.Width - 24 - wlanButton.Width, 68);
        wlanButton.AccessibleDescription = "Öffnet die WLAN-Einstellungen von Windows.";

        card.Controls.Add(badge);
        card.Controls.Add(name);
        card.Controls.Add(platform);
        card.Controls.Add(idCaption);
        card.Controls.Add(localIdLabel);
        card.Controls.Add(settingsButton);
        card.Controls.Add(wlanButton);
        card.Resize += (_, _) =>
        {
            var width = Math.Max(320, card.ClientSize.Width);
            settingsButton.Location = new Point(Math.Max(24, width - 24 - settingsButton.Width), 24);
            wlanButton.Location = new Point(Math.Max(24, width - 24 - wlanButton.Width), 68);
            name.Width = Math.Max(120, width - 84 - settingsButton.Width - 48);
            localIdLabel.Width = Math.Max(120, width - 48);
        };

        try
        {
            identity = new DeviceIdentity();
            var deviceId = identity.DeviceId;
            localIdLabel.Text = deviceId.Length > 14
                ? $"{deviceId[..10]}…{deviceId[^4..]}"
                : deviceId;
        }
        catch (Exception ex)
        {
            localIdLabel.Text = "nicht verfügbar";
            AddLog($"Geräteidentität nicht verfügbar: {ex.Message}");
        }

        return card;
    }

    private GlassPanel BuildChannelCard()
    {
        return BuildInfoCard(
            "Dein sicherer Kanal",
            "Live aus der aktuellen Verbindung – ohne erfundene Fortschritte.",
            fileConnectionRow,
            fileNoiseRow,
            fileFramesRow,
            fileTransferRow);
    }

    private static GlassPanel BuildInfoCard(string titleText, string subtitleText, params InfoRow[] rows)
    {
        const int headerHeight = 76;
        var card = new GlassPanel
        {
            Height = headerHeight + rows.Length * InfoRow.RowHeight + 16
        };

        var title = new Label
        {
            Text = titleText,
            Font = Theme.CardTitle,
            ForeColor = Theme.Ink,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(24, 18),
            Size = new Size(400, 26)
        };
        var subtitle = new Label
        {
            Text = subtitleText,
            Font = Theme.BodySmall,
            ForeColor = Theme.Muted,
            BackColor = Color.Transparent,
            AutoSize = false,
            AutoEllipsis = true,
            Location = new Point(24, 44),
            Size = new Size(400, 20)
        };
        card.Controls.Add(title);
        card.Controls.Add(subtitle);

        for (var index = 0; index < rows.Length; index++)
        {
            rows[index].ShowSeparator = index < rows.Length - 1;
            card.Controls.Add(rows[index]);
        }

        void LayoutCard()
        {
            var width = Math.Max(200, card.ClientSize.Width - 48);
            title.Width = width;
            subtitle.Width = width;
            for (var index = 0; index < rows.Length; index++)
            {
                rows[index].SetBounds(24, headerHeight + index * InfoRow.RowHeight, width, InfoRow.RowHeight);
            }
        }

        card.Resize += (_, _) => LayoutCard();
        LayoutCard();
        return card;
    }

    // ------------------------------------------------------------------ layout

    private void LayoutChrome()
    {
        if (ClientSize.Width <= 0 || ClientSize.Height <= 0)
            return;

        var width = ClientSize.Width;
        var height = ClientSize.Height;
        titleBar.SetBounds(0, 0, width, Theme.TitleBarHeight);

        compactSidebar = width < Theme.SidebarCollapseBelow;
        var sidebarWidth = compactSidebar ? Theme.SidebarCompactWidth : Theme.SidebarWidth;
        sidebar.SetBounds(0, Theme.TitleBarHeight, sidebarWidth, height - Theme.TitleBarHeight);
        deviceBar.SetBounds(sidebarWidth, Theme.TitleBarHeight, width - sidebarWidth, Theme.DeviceBarHeight);
        statusBar.SetBounds(sidebarWidth, Theme.TitleBarHeight + Theme.DeviceBarHeight, width - sidebarWidth, Theme.StatusBarHeight);
        pageHost.SetBounds(
            sidebarWidth,
            Theme.TitleBarHeight + Theme.DeviceBarHeight + Theme.StatusBarHeight,
            width - sidebarWidth,
            height - Theme.TitleBarHeight - Theme.DeviceBarHeight - Theme.StatusBarHeight);

        LayoutTitleBar();
        LayoutSidebar();
        LayoutStatusBar();
        LayoutClipboardToast();
        LayoutDeviceSwitcher();
    }

    private void LayoutTitleBar()
    {
        var width = titleBar.ClientSize.Width;
        if (width <= 0)
            return;

        closeButton.Location = new Point(width - 12 - closeButton.Width, 8);
        maximizeButton.Location = new Point(closeButton.Left - 4 - maximizeButton.Width, 8);
        minimizeButton.Location = new Point(maximizeButton.Left - 4 - minimizeButton.Width, 8);
        privacyPill.Location = new Point(
            Math.Max(120, minimizeButton.Left - 14 - privacyPill.Width),
            (Theme.TitleBarHeight - privacyPill.Height) / 2);
        titleCaption.Visible = width >= 980;
        privacyPill.Visible = width >= 760;
        UpdateMaximizeGlyph();
    }

    private void LayoutSidebar()
    {
        var width = sidebar.ClientSize.Width;
        sidebarSection.Visible = !compactSidebar;
        sidebarSection.Location = new Point(22, 16);

        var top = compactSidebar ? 16 : 44;
        var left = compactSidebar ? 10 : 12;
        var navWidth = Math.Max(44, width - left * 2);
        foreach (var item in Navigation)
        {
            var button = navButtons[item.Id];
            button.Compact = compactSidebar;
            button.SetBounds(left, top, navWidth, 46);
            top += 52;
        }

        sidebarFooter.Compact = compactSidebar;
        if (compactSidebar)
            sidebarFooter.SetBounds(10, Math.Max(0, sidebar.ClientSize.Height - 58), Math.Max(44, width - 20), 46);
        else
            sidebarFooter.SetBounds(12, Math.Max(0, sidebar.ClientSize.Height - 82), Math.Max(44, width - 24), 66);
    }

    private void BuildClipboardToast()
    {
        clipboardToast.FillColor = Theme.SurfaceRaised;
        clipboardToast.BorderColor = Theme.AccentSoftLine;
        clipboardToast.Radius = Theme.RadiusInner;
        clipboardToast.ShowBorder = true;
        clipboardToast.Height = 44;
        clipboardToast.Visible = false;
        clipboardToast.TabStop = false;
        clipboardToast.AccessibleRole = AccessibleRole.StaticText;

        clipboardToastIcon.Glyph = Glyph.Check;
        clipboardToastIcon.GlyphColor = Theme.Accent;
        clipboardToastIcon.Size = new Size(18, 18);
        clipboardToastIcon.BackColor = Color.Transparent;

        clipboardToastLabel.AutoSize = false;
        clipboardToastLabel.Font = Theme.BodyStrong;
        clipboardToastLabel.ForeColor = Theme.Ink;
        clipboardToastLabel.BackColor = Color.Transparent;
        clipboardToastLabel.TextAlign = ContentAlignment.MiddleLeft;
        clipboardToastLabel.TabStop = false;

        clipboardToast.Controls.Add(clipboardToastIcon);
        clipboardToast.Controls.Add(clipboardToastLabel);
        Controls.Add(clipboardToast);
        clipboardToast.BringToFront();

        clipboardToastTimer.Tick += (_, _) => HideClipboardReceivedNotice();
    }

    private static string ClipboardReceivedNoticeText() =>
        CultureInfo.CurrentUICulture.TwoLetterISOLanguageName.Equals("en", StringComparison.OrdinalIgnoreCase)
            ? "Text received from clipboard"
            : "Text aus der Zwischenablage empfangen";

    private void LayoutClipboardToast()
    {
        if (clipboardToast.IsDisposed)
            return;
        var maxWidth = Math.Max(160, pageHost.Width - 32);
        var textWidth = TextRenderer.MeasureText(
            clipboardToastLabel.Text,
            clipboardToastLabel.Font,
            new Size(int.MaxValue, int.MaxValue),
            TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine).Width;
        var width = Math.Min(maxWidth, textWidth + 18 + 9 + 26);
        clipboardToast.Size = new Size(width, 44);
        clipboardToastIcon.Location = new Point(13, (clipboardToast.Height - clipboardToastIcon.Height) / 2);
        clipboardToastLabel.SetBounds(40, 0, Math.Max(0, width - 52), clipboardToast.Height);
        var x = pageHost.Left + Math.Max(16, (pageHost.Width - width) / 2);
        var y = Math.Max(pageHost.Top + 12, pageHost.Bottom - 64);
        clipboardToast.Location = new Point(x, y);
    }

    private void ShowClipboardReceivedNotice()
    {
        if (!IsUiAlive || disposed)
            return;
        if (InvokeRequired)
        {
            PostToUi(ShowClipboardReceivedNotice);
            return;
        }

        var message = ClipboardReceivedNoticeText();
        clipboardToastLabel.Text = message;
        clipboardToast.AccessibleName = message;
        LayoutClipboardToast();
        clipboardToast.Visible = true;
        clipboardToast.BringToFront();
        clipboardToastTimer.Stop();
        clipboardToastTimer.Start();
        AccessibilityAnnouncer.Announce(clipboardToast, message);
    }

    private void HideClipboardReceivedNotice()
    {
        clipboardToastTimer.Stop();
        if (!clipboardToast.IsDisposed)
            clipboardToast.Visible = false;
    }

    private void LayoutStatusBar()
    {
        var width = statusBar.ClientSize.Width;
        if (width <= 0)
            return;

        channelPill.Location = new Point(
            Math.Max(12, width - 24 - channelPill.Width),
            (Theme.StatusBarHeight - channelPill.Height) / 2);
        statusDot.Location = new Point(28, (Theme.StatusBarHeight - statusDot.Height) / 2);
        var labelWidth = Math.Max(120, channelPill.Left - 48 - 16);
        statusLabel.SetBounds(48, 9, labelWidth, 22);
    }

    private void UpdateMaximizeGlyph()
    {
        var maximized = WindowState == FormWindowState.Maximized;
        var nextGlyph = maximized ? Glyph.Restore : Glyph.Maximize;
        if (maximizeButton.Icon != nextGlyph)
            maximizeButton.Icon = nextGlyph;
        var nextName = maximized ? "Wiederherstellen" : "Maximieren";
        if (maximizeButton.AccessibleName != nextName)
            maximizeButton.AccessibleName = nextName;
    }

    private void ShowPage(PageId page)
    {
        if (!pages.TryGetValue(page, out var target))
            return;
        if (page == PageId.Devices && !disposed)
            _ = EnsureBrowserAdvertisingAsync();

        CloseDeviceSwitcher();
        activePage = page;
        var moveFocus = false;
        foreach (var (id, view) in pages)
        {
            if (id != page && view.ContainsFocus)
                moveFocus = true;
            view.Visible = id == page;
        }

        target.Visible = true;
        target.BringToFront();
        target.AutoScrollPosition = Point.Empty;
        target.Relayout();

        foreach (var (id, button) in navButtons)
            button.Selected = id == page;

        // If the focused control was on the page that just got hidden, move
        // focus to the matching sidebar entry instead of losing it.
        if (moveFocus && navButtons.TryGetValue(page, out var navButton))
            navButton.Focus();
    }

    // ------------------------------------------------------------------ events

    private void WireEvents()
    {
        transport.StatusChanged += (_, message) => SetStatus(message);
        transport.DevicesChanged += (_, result) => ShowDevices(result.Path, result.Devices);
        transport.MessageReceived += (_, message) => OnMessage(message);
        transport.Authenticated += (_, _) => OnSessionAuthenticated();
        transport.Disconnected += (_, _) => OnSessionDisconnected();
        announceTimer.Tick += async (_, _) => await OnAnnounceTimeoutAsync();
        officialClientsButton.Click += (_, _) => ToggleRequireOfficialClients();
        autoUpdateButton.Click += (_, _) => ToggleAutomaticUpdates();
        updateCheckButton.Click += async (_, _) => await CheckForUpdatesAsync(silent: false);
        offlineUpdateButton.Click += (_, _) => InstallOfflineUpdate();
        offlineVerifyButton.Click += (_, _) => VerifyOfflineFile();

        if (fileTransfers is not null)
        {
            fileTransfers.StateChanged += (_, _) => RefreshFileTransferUi();
            fileTransfers.OfferReceived += (_, offer) => ShowFileOffer(offer);
            fileTransfers.Notice += (_, message) =>
            {
                if (disposed)
                    return;
                AddLog(message);
                SetStatus(message);
            };
            chooseFileButton.Click += async (_, _) => await ChooseFileAsync();
        }
        sendToBrowserButton.Click += async (_, _) => await SendFileToBrowserAsync();

        nfcSendButton.Click += async (_, _) => await SendFileViaNfcAsync();

        nearbyCard.ScanRequested += async (_, path) => await ScanAsync(path);
        nearbyCard.ConnectRequested += async (_, device) => await ConnectAsync(device);
        peersCard.TrustToggled += (_, id) => TogglePeerTrust(id);
        peersCard.ClearRequested += (_, _) => ClearPeerHistory();

        heroScanButton.Click += (_, _) => RevealDeviceSearch();
        heroDevicesButton.Click += (_, _) => ShowPage(PageId.Devices);
        browseDevicesButton.Click += (_, _) => ShowPage(PageId.Devices);
        fileDevicesButton.Click += (_, _) => ShowPage(PageId.Devices);
        settingsButton.Click += (_, _) => OpenSettings("ms-settings:bluetooth");
        wlanButton.Click += (_, _) => OpenSettings("ms-settings:network-wifi");
        sendButton.Click += async (_, _) => await SendHelloAsync();
        clipboardToggleButton.Click += async (_, _) => await ToggleClipboardSharingAsync();
        clipboardSendNowButton.Click += async (_, _) => await SendClipboardNowAsync();
        disconnectButton.Click += async (_, _) => await DisconnectAsync();
    }

    private static TransportKind KindOf(BluetoothDeviceInfo device) =>
        device.Id.StartsWith("lan:", StringComparison.Ordinal)
            ? TransportKind.Network
            : TransportKind.Bluetooth;

    private static string PathLabel(TransportKind path) =>
        path == TransportKind.Network ? "Netzwerk" : "Bluetooth";

    private async Task ScanAsync(TransportKind path)
    {
        if (!IsUiAlive)
            return;
        var alreadyScanning = path == TransportKind.Network ? networkScanning : bluetoothScanning;
        if (alreadyScanning)
            return;

        if (path == TransportKind.Network)
        {
            networkScanning = true;
            networkScanned = true;
        }
        else
        {
            bluetoothScanning = true;
            bluetoothScanned = true;
        }
        SetScanningUi(path, true);
        AddLog($"Suche nach Ecosys-Geräten über {PathLabel(path)}");
        try
        {
            await transport.ScanAsync(path, lifetime.Token);
        }
        catch (OperationCanceledException) when (disposed || lifetime.IsCancellationRequested)
        {
            // The window is closing; no status or dialog is needed.
        }
        catch (Exception ex)
        {
            if (!IsUiAlive)
                return;
            SetStatus($"{PathLabel(path)}-Suche fehlgeschlagen");
            AddLog($"Suche über {PathLabel(path)} fehlgeschlagen: {ex.Message}");
            var friendly = UserMessages.ForScan(ex);
            var title = path == TransportKind.Network ? "Netzwerk-Suche nicht möglich" : friendly.Title;
            var message = path == TransportKind.Network
                ? "Ecosys konnte nicht im lokalen Netzwerk nach Geräten suchen. Prüfe, ob beide Geräte im selben WLAN sind und Windows den Zugriff auf private Netzwerke erlaubt."
                : friendly.Message;
            NoticeDialog.Show(
                this,
                "Gerätesuche",
                title,
                message,
                friendly.Detail,
                NoticeKind.Warning);
        }
        finally
        {
            if (path == TransportKind.Network)
                networkScanning = false;
            else
                bluetoothScanning = false;
            if (IsUiAlive)
            {
                SetScanningUi(path, false);
                UpdateAllState();
            }
        }
    }

    private void SetScanningUi(TransportKind path, bool isScanning)
    {
        if (!IsUiAlive)
            return;
        nearbyCard.SetScanning(path, isScanning);
        statusDot.Active = IsAnyScanning;
        if (IsAnyScanning)
            statusDot.Fill = Theme.Warning;
        UpdateAllState();
    }

    private void ShowDevices(TransportKind path, IReadOnlyList<BluetoothDeviceInfo> devices)
    {
        if (!IsUiAlive)
            return;
        if (InvokeRequired)
        {
            PostToUi(() => ShowDevices(path, devices));
            return;
        }

        var list = path == TransportKind.Network ? networkDevices : bluetoothDevices;
        list.Clear();
        list.AddRange(devices);
        if (path == TransportKind.Network)
            networkScanned = true;
        else
            bluetoothScanned = true;
        // The camera streams over the local network, so the camera page lists LAN devices.
        RefreshCameraDeviceList(networkDevices);

        var pathLabel = path == TransportKind.Network ? "im lokalen Netzwerk" : "über Bluetooth";
        var searchHint = path == TransportKind.Network ? "„Netzwerk“" : "„Bluetooth“";
        var emptyTitle = devices.Count == 0
            ? $"Keine Ecosys-Geräte {pathLabel} gefunden"
            : "Noch nicht gesucht";
        var emptyDetail = devices.Count == 0
            ? path == TransportKind.Network
                ? $"Öffne Ecosys auf dem anderen Gerät und prüfe, ob beide Geräte im selben WLAN sind. Tippe danach erneut auf {searchHint}."
                : $"Öffne Ecosys auf dem anderen Gerät und aktiviere Bluetooth. Tippe danach erneut auf {searchHint}."
            : $"Tippe auf {searchHint}, um erneut zu suchen.";
        nearbyCard.SetDevices(path, devices, emptyTitle, emptyDetail);
        nearbyCard.SetCount(path, devices.Count == 0
            ? $"Keine Ecosys-Geräte {pathLabel} gefunden"
            : $"{devices.Count} Gerät{(devices.Count == 1 ? "" : "e")} {pathLabel} gefunden");
        if (pages.TryGetValue(PageId.Devices, out var devicesPage))
            devicesPage.Relayout();
        UpdateAllState();
    }

    private async Task ConnectAsync(BluetoothDeviceInfo device)
    {
        if (!IsUiAlive)
            return;
        var kind = KindOf(device);
        SetConnection(device.Name, $"Verbindung über {PathLabel(kind)} wird aufgebaut …");
        AddLog($"Verbinde mit {device.Name} über {PathLabel(kind)}");
        try
        {
            await transport.ConnectAsync(device, lifetime.Token);
            connectedDeviceId = device.Id;
            SetConnection(
                device.Name,
                $"Verbunden über {device.Detail} · Noise-XX-Authentifizierung läuft …");
            AddLog($"Verbunden mit {device.Name}");
        }
        catch (OperationCanceledException) when (disposed || lifetime.IsCancellationRequested)
        {
            // The window is closing; no status or dialog is needed.
        }
        catch (Exception ex)
        {
            connectedDeviceId = null;
            if (!IsUiAlive)
                return;
            SetConnection(null, "Verbindung fehlgeschlagen");
            AddLog($"Verbindung fehlgeschlagen: {ex.Message}");
            var friendly = UserMessages.ForConnect(ex);
            NoticeDialog.Show(
                this,
                "Verbindung",
                friendly.Title,
                friendly.Message,
                friendly.Detail,
                NoticeKind.Warning);
        }
        finally
        {
            if (IsUiAlive)
                UpdateAllState();
        }
    }

    private void SetStatus(string message)
    {
        if (!IsUiAlive)
            return;
        if (InvokeRequired)
        {
            PostToUi(() => SetStatus(message));
            return;
        }

        if (statusLabel.Text != message)
            statusLabel.Text = message;
        if (toolTip.GetToolTip(statusLabel) != message)
            toolTip.SetToolTip(statusLabel, message);
        statusDot.Fill = transport.IsConnected
            ? Theme.Accent
            : IsAnyScanning
                ? Theme.Warning
                : Theme.Faint;
        sendButton.Enabled = noiseAvailable;
        disconnectButton.Enabled = transport.IsConnected;
        UpdateAllState();
    }

    private void SetConnection(string? deviceName, string detail)
    {
        if (!IsUiAlive)
            return;
        if (InvokeRequired)
        {
            PostToUi(() => SetConnection(deviceName, detail));
            return;
        }

        if (!string.Equals(connectedName, deviceName, StringComparison.Ordinal))
            connectedPlatform = null;
        connectedName = deviceName;
        connectionTitle.Text = deviceName is null ? "Kein Gerät verbunden" : deviceName;
        connectionDetail.Text = detail;
        sendButton.Enabled = noiseAvailable;
        disconnectButton.Enabled = transport.IsConnected;
        statusDot.Fill = transport.IsConnected
            ? Theme.Accent
            : IsAnyScanning
                ? Theme.Warning
                : Theme.Faint;

        UpdateAllState();
    }

    // ---------------------------------------------------------- device bar

    private void ToggleDeviceSwitcher()
    {
        if (deviceSwitcher.Visible)
            CloseDeviceSwitcher();
        else
            OpenDeviceSwitcher();
    }

    private void OpenDeviceSwitcher()
    {
        if (!IsUiAlive)
            return;
        deviceSwitcher.SetChoices(BuildDeviceChoices());
        deviceSwitcher.Visible = true;
        deviceSwitcher.BringToFront();
        deviceBar.Expanded = true;
        LayoutDeviceSwitcher();
        deviceSwitcher.FocusFirst();
    }

    private void CloseDeviceSwitcher()
    {
        if (!deviceSwitcher.Visible)
            return;
        deviceSwitcher.Visible = false;
        deviceBar.Expanded = false;
    }

    private void RefreshDeviceSwitcherIfOpen()
    {
        if (!deviceSwitcher.Visible)
            return;
        deviceSwitcher.SetChoices(BuildDeviceChoices());
        LayoutDeviceSwitcher();
    }

    private void LayoutDeviceSwitcher()
    {
        if (!deviceSwitcher.Visible || deviceBar.Width <= 0)
            return;
        var available = Math.Max(280, deviceBar.Width - 24);
        var width = Math.Min(520, available);
        if (width < 420 && available >= 420)
            width = 420;
        var x = deviceBar.Left + Math.Max(12, (deviceBar.Width - width) / 2);
        var y = deviceBar.Bottom + 6;
        var maxHeight = Math.Max(200, ClientSize.Height - y - 16);
        deviceSwitcher.SetBounds(x, y, width, Math.Min(deviceSwitcher.PreferredHeight, maxHeight));
    }

    private void RevealDeviceSearch()
    {
        CloseDeviceSwitcher();
        deviceSearchVisible = true;
        nearbyCard.Visible = true;
        if (activePage != PageId.Devices)
            ShowPage(PageId.Devices);
        if (pages.TryGetValue(PageId.Devices, out var devicesPage))
            devicesPage.Relayout();
    }

    private string? ConnectedPlatformKey =>
        connectedPlatform ??
        (connectedDeviceId is null ? null : peers.Find(connectedDeviceId)?.Platform) ??
        (transport.AuthenticatedPeerDeviceId is null ? null : peers.Find(transport.AuthenticatedPeerDeviceId)?.Platform);

    private void UpdateDeviceBar()
    {
        if (disposed)
            return;

        if (transport.IsConnected)
        {
            var state = transport.SecurityState;
            string stateText;
            StatusTone tone;
            if (transport.CanSendSecurePayload)
            {
                stateText = "Verschlüsselt verbunden";
                tone = StatusTone.Success;
            }
            else
            {
                tone = StatusTone.Warning;
                stateText = state switch
                {
                    SecureSessionGate.SessionState.PairingPending => "Sicherheitscode bestätigen",
                    SecureSessionGate.SessionState.Handshaking => "Handshake läuft",
                    SecureSessionGate.SessionState.AuthorizationGranted => "Autorisiert",
                    SecureSessionGate.SessionState.TransportConnected => "Handshake startet",
                    SecureSessionGate.SessionState.Authenticated => "Sicherer Kanal wird vorbereitet",
                    _ => "Sicherer Kanal fehlt"
                };
            }

            var routeName = transport.IsLanConnection
                ? "WLAN"
                : transport.IsBleConnection ? "Bluetooth" : null;
            deviceBar.SetDevice(
                connectedName ?? "Ecosys-Gerät",
                PlatformPresentation.DisplayName(ConnectedPlatformKey),
                routeName,
                stateText,
                tone);
            return;
        }

        if (connectedName is not null && connectedDeviceId is not null)
        {
            deviceBar.SetDevice(
                connectedName,
                PlatformPresentation.DisplayName(ConnectedPlatformKey),
                null,
                "Ausgewählt · Verbindung wird aufgebaut",
                StatusTone.Warning);
            return;
        }

        deviceBar.SetDevice(
            null,
            null,
            null,
            IsAnyScanning ? "Suche läuft …" : "Nicht verbunden",
            IsAnyScanning ? StatusTone.Warning : StatusTone.Neutral);
    }

    private List<DeviceChoice> BuildDeviceChoices()
    {
        var choices = new List<DeviceChoice>();
        var seen = new HashSet<string>(StringComparer.Ordinal);

        if (transport.IsConnected || (connectedName is not null && connectedDeviceId is not null))
        {
            var id = connectedDeviceId ?? transport.AuthenticatedPeerDeviceId;
            var routeName = transport.IsConnected
                ? transport.IsLanConnection
                    ? "WLAN"
                    : transport.IsBleConnection ? "Bluetooth" : string.Empty
                : string.Empty;
            var state = transport.IsConnected
                ? transport.CanSendSecurePayload ? "Verschlüsselt verbunden" : "Sicherer Kanal fehlt"
                : "Verbindung wird aufgebaut";
            choices.Add(new DeviceChoice(
                id,
                connectedName ?? "Ecosys-Gerät",
                PlatformPresentation.DisplayName(ConnectedPlatformKey),
                routeName,
                state,
                transport.IsConnected,
                false,
                null));
            if (id is not null)
                seen.Add(id);
        }

        foreach (var device in bluetoothDevices)
            AddDiscoveredChoice(choices, seen, device, TransportKind.Bluetooth);
        foreach (var device in networkDevices)
            AddDiscoveredChoice(choices, seen, device, TransportKind.Network);

        foreach (var peer in NormalKnownPeers)
        {
            if (!seen.Add(peer.Id))
                continue;
            var discovered = bluetoothDevices.Concat(networkDevices)
                .FirstOrDefault(device => string.Equals(device.Id, peer.Id, StringComparison.Ordinal));
            var routeName = discovered is null
                ? string.Empty
                : discovered.Id.StartsWith("lan:", StringComparison.Ordinal) ? "Netzwerk" : "Bluetooth";
            var lastSeen = KnownPeers.DescribeLastSeen(DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), peer.LastSeen);
            choices.Add(new DeviceChoice(
                peer.Id,
                peer.Name,
                PlatformPresentation.DisplayName(peer.Platform),
                routeName,
                discovered is not null ? "In Reichweite" : $"Zuletzt {lastSeen}",
                false,
                true,
                discovered));
        }

        return choices;
    }

    private void AddDiscoveredChoice(List<DeviceChoice> choices, HashSet<string> seen, BluetoothDeviceInfo device, TransportKind kind)
    {
        if (!seen.Add(device.Id))
            return;
        // Known peers are listed below with their stored platform and last-seen state.
        if (peers.Find(device.Id) is not null)
            return;
        choices.Add(new DeviceChoice(
            device.Id,
            device.Name,
            PlatformPresentation.DisplayName(null),
            PathLabel(kind),
            "Gefunden",
            false,
            false,
            device));
    }

    private void OnDeviceChoiceChosen(DeviceChoice choice)
    {
        CloseDeviceSwitcher();
        if (choice.IsConnected)
            return;
        if (choice.Discoverable is not null)
        {
            _ = ConnectAsync(choice.Discoverable);
            return;
        }
        if (!choice.IsKnownPeer)
            return;

        var discovered = bluetoothDevices.Concat(networkDevices)
            .FirstOrDefault(device => string.Equals(device.Id, choice.Id, StringComparison.Ordinal));
        if (discovered is not null)
        {
            _ = ConnectAsync(discovered);
            return;
        }

        RevealDeviceSearch();
        SetStatus($"{choice.Name} ist nicht in Reichweite. Suche über Bluetooth oder Netzwerk.");
        AddLog($"Gerät {choice.Name} nicht in Reichweite – Suche geöffnet");
    }

    private void UpdateAllState()
    {
        if (disposed)
            return;

        var channelReady = transport.CanSendSecurePayload;
        if (fileChannelWasReady && !channelReady)
            fileTransfers?.OnSessionEnded();
        fileChannelWasReady = channelReady;

        var authenticatedPeerId = transport.AuthenticatedPeerDeviceId;
        if (channelReady && authenticatedPeerId is not null &&
            !string.Equals(announcedForPeerId, authenticatedPeerId, StringComparison.Ordinal))
        {
            announcedForPeerId = authenticatedPeerId;
            _ = SendDeviceAnnounceAsync();
        }

        if (clipboardSessionReady != channelReady)
        {
            clipboardSessionReady = channelReady;
            clipboard?.SetSession(channelReady);
        }
        if (channelReady && clipboard is not null)
        {
            var authenticatedPeer = transport.AuthenticatedPeerDeviceId;
            if (authenticatedPeer is not null && clipboard.PeerDeviceId != authenticatedPeer)
            {
                clipboard.AttachPeer(authenticatedPeer);
                UpdateClipboardUi();
                if (clipboard.PeerAllowed)
                    _ = AnnounceClipboardStateAsync();
            }
        }
        SyncClipboardTimer();
        sendButton.Enabled = noiseAvailable;
        SyncCameraPeer();

        UpdateDashboardMetrics();
        UpdateSecurityUi();
        UpdateFeatureUi();
        UpdateChannelPill();
        RefreshFileTransferUi();
        UpdatePeerIntegrityUi();
        UpdateBrowserCard();
        UpdateDeviceBar();
        RefreshDeviceSwitcherIfOpen();
        LayoutStatusBar();
    }

    private void UpdateDashboardMetrics()
    {
        var connected = transport.IsConnected;
        metricConnection.SetContent(
            "Verbindung",
            Glyph.Bluetooth,
            connected ? "Verbunden" : "Nicht verbunden",
            connected ? connectedName ?? "Verbindung aktiv" : "Noch kein Gerät ausgewählt.",
            connected ? StatusTone.Success : StatusTone.Neutral);

        var deviceValue = DeviceCount == 0
            ? bluetoothScanned || networkScanned ? "0 gefunden" : "Noch keine"
            : $"{DeviceCount} gefunden";
        var deviceDetail = IsAnyScanning
            ? "Suche läuft …"
            : bluetoothScanned || networkScanned
                ? $"Bluetooth: {bluetoothDevices.Count} · Netzwerk: {networkDevices.Count}"
                : "Noch nicht gesucht";
        metricDevices.SetContent(
            "In der Nähe",
            Glyph.Search,
            deviceValue,
            deviceDetail,
            DeviceCount > 0 ? StatusTone.Success : IsAnyScanning ? StatusTone.Warning : StatusTone.Neutral);

        var state = transport.SecurityState;
        var channelValue = transport.CanExchangeApplicationData
            ? "Bereit"
            : state == SecureSessionGate.SessionState.Authenticated
                ? "Authentifiziert"
                : "Gesperrt";
        var channelDetail = transport.CanExchangeApplicationData
            ? "Verschlüsselte App-Frames"
            : state == SecureSessionGate.SessionState.Authenticated
                ? "Frames noch nicht bereit"
                : "Noise-XX-Authentifizierung fehlt";
        metricChannel.SetContent(
            "Sicherer Kanal",
            Glyph.ShieldCheck,
            channelValue,
            channelDetail,
            transport.CanExchangeApplicationData
                ? StatusTone.Success
                : state == SecureSessionGate.SessionState.Authenticated
                    ? StatusTone.Warning
                    : StatusTone.Neutral);
    }

    private void UpdateSecurityUi()
    {
        var state = transport.SecurityState;
        var canExchange = transport.CanExchangeApplicationData;
        string title;
        string detail;
        string pill;
        StatusTone tone;

        if (!noiseAvailable)
        {
            title = "Sicherheitskern nicht verfügbar";
            detail = "Der Rust-Noise-Kern oder die geschützte Geräteidentität konnte nicht geladen werden. Verbindungen bleiben blockiert.";
            pill = "GESPERRT";
            tone = StatusTone.Error;
        }
        else
        {
            switch (state)
            {
                case SecureSessionGate.SessionState.TransportConnected:
                    title = transport.IsLanConnection ? "WLAN verbunden" : "Bluetooth verbunden";
                    detail = "Der sichere Handshake startet, sobald das andere Gerät antwortet.";
                    pill = "HANDSHAKE";
                    tone = StatusTone.Warning;
                    break;
                case SecureSessionGate.SessionState.Handshaking:
                    title = "Sicherheitscode wird ausgehandelt";
                    detail = "Ecosys baut einen verschlüsselten Noise-XX-Kanal auf.";
                    pill = "PRÜFUNG";
                    tone = StatusTone.Warning;
                    break;
                case SecureSessionGate.SessionState.PairingPending:
                    title = "Bestätigung erforderlich";
                    detail = "Vergleiche den Sicherheitscode auf beiden Geräten.";
                    pill = "BESTÄTIGEN";
                    tone = StatusTone.Warning;
                    break;
                case SecureSessionGate.SessionState.AuthorizationGranted:
                    title = "Gerät autorisiert";
                    detail = "Die verschlüsselte Sitzung wird vorbereitet.";
                    pill = "FAST BEREIT";
                    tone = StatusTone.Warning;
                    break;
                case SecureSessionGate.SessionState.Authenticated:
                    if (canExchange)
                    {
                        title = "Sicher verbunden";
                        detail = "Noise XX authentifiziert. Verschlüsselte App-Frames sind bereit.";
                        pill = "GESCHÜTZT";
                        tone = StatusTone.Success;
                    }
                    else
                    {
                        title = "Authentifiziert";
                        detail = SecureSessionGate.FramesNotReadyReason;
                        pill = "FRAMES AUSSTEHEND";
                        tone = StatusTone.Warning;
                    }
                    break;
                default:
                    title = "Noch keine sichere Sitzung";
                    detail = "Verbinde ein Gerät, um den authentifizierten Noise-XX-Kanal aufzubauen.";
                    pill = "NICHT VERBUNDEN";
                    tone = StatusTone.Neutral;
                    break;
            }
        }

        securityTitle.Text = title;
        securityDetail.Text = detail;
        securityPill.SetState(pill, tone);

        settingsNoiseRow.SetContent(
            "Noise-XX-Sitzungen",
            Glyph.ShieldCheck,
            "Jede Verbindung wird gegenseitig authentifiziert und verschlüsselt.",
            noiseAvailable ? "Bereit" : "Nicht verfügbar",
            noiseAvailable ? StatusTone.Success : StatusTone.Error,
            false);
        settingsMotionRow.SetContent(
            "Bewegung",
            Glyph.Activity,
            "Ecosys beachtet die Windows-Einstellung für reduzierte Animationen.",
            Theme.AnimationsEnabled ? "System" : "Reduziert",
            StatusTone.Neutral,
            false);
    }

    private void UpdateFeatureUi()
    {
        var connected = transport.IsConnected;
        var state = transport.SecurityState;
        var canExchange = transport.CanExchangeApplicationData;

        fileConnectionRow.SetContent(
            "Verbindung",
            Glyph.Bluetooth,
            connected ? "Ein Gerät ist verbunden." : IsAnyScanning ? "Die Suche läuft." : "Noch kein Gerät verbunden.",
            connected ? "Verbunden" : IsAnyScanning ? "Suche" : "Nicht verbunden",
            connected ? StatusTone.Success : IsAnyScanning ? StatusTone.Warning : StatusTone.Neutral,
            true);

        var (noiseDetail, noisePill, noiseTone) = state switch
        {
            SecureSessionGate.SessionState.TransportConnected =>
                ("Wartet auf den Noise-XX-Handshake.", "Wartet", StatusTone.Warning),
            SecureSessionGate.SessionState.Handshaking =>
                ("Handshake läuft.", "Läuft", StatusTone.Warning),
            SecureSessionGate.SessionState.PairingPending =>
                ("Sicherheitscode auf beiden Geräten vergleichen.", "Bestätigen", StatusTone.Warning),
            SecureSessionGate.SessionState.AuthorizationGranted =>
                ("Sitzung wird vorbereitet.", "Autorisiert", StatusTone.Warning),
            SecureSessionGate.SessionState.Authenticated =>
                ("Noise XX hat das Gerät authentifiziert.", "Authentifiziert", StatusTone.Success),
            _ => ("Noch keine sichere Sitzung.", "Nicht gestartet", StatusTone.Neutral)
        };
        fileNoiseRow.SetContent(
            "Noise-XX-Authentifizierung",
            Glyph.ShieldCheck,
            noiseDetail,
            noisePill,
            noiseTone,
            true);

        fileFramesRow.SetContent(
            "Verschlüsselte App-Frames",
            Glyph.Lock,
            canExchange
                ? "Verschlüsselte App-Frames sind bereit."
                : state == SecureSessionGate.SessionState.Authenticated
                    ? "Authentifiziert, Frames noch nicht bereit."
                    : "Erst nach authentifizierter Verbindung verfügbar.",
            canExchange ? "Bereit" : state == SecureSessionGate.SessionState.Authenticated ? "Ausstehend" : "Gesperrt",
            canExchange ? StatusTone.Success : state == SecureSessionGate.SessionState.Authenticated ? StatusTone.Warning : StatusTone.Neutral,
            true);

        var canTransfer = CanTransferFiles();
        fileTransferRow.SetContent(
            "Dateiübertragung",
            Glyph.Folder,
            canTransfer
                ? transport.IsLanConnection
                    ? "Bereit für Dateien bis 100 MB. Der Empfänger muss zustimmen; SHA-256 wird geprüft. Übertragung über WLAN (schnell)."
                    : "Bereit für Dateien bis 100 MB. Der Empfänger muss zustimmen; SHA-256 wird geprüft. Über BLE ist der Versand langsam."
                : "Erst nach authentifizierter Verbindung verfügbar.",
            canTransfer ? "Bereit" : "Gesperrt",
            canTransfer ? StatusTone.Success : canExchange ? StatusTone.Warning : StatusTone.Neutral,
            true);

        settingsFileRow.SetContent(
            "Dateiübertragung",
            Glyph.Folder,
            canTransfer
                ? "Über WLAN (schnell), RFCOMM und BLE (mit Fragmentierung) verfügbar; der Empfänger muss zustimmen."
                : "Erst nach authentifizierter Verbindung verfügbar.",
            canTransfer ? "Bereit" : "Gesperrt",
            canTransfer ? StatusTone.Success : canExchange ? StatusTone.Warning : StatusTone.Neutral,
            false);
        UpdateClipboardUi();
    }

    private void UpdateChannelPill()
    {
        var state = transport.SecurityState;
        if (transport.CanExchangeApplicationData)
        {
            channelPill.SetState("Sicherer Kanal aktiv", StatusTone.Success);
            return;
        }

        if (state is SecureSessionGate.SessionState.TransportConnected
            or SecureSessionGate.SessionState.Handshaking
            or SecureSessionGate.SessionState.PairingPending
            or SecureSessionGate.SessionState.AuthorizationGranted)
        {
            channelPill.SetState("Sicherheit wird geprüft", StatusTone.Warning);
            return;
        }

        channelPill.SetState(
            transport.IsConnected ? "Sicherer Kanal gesperrt" : "Nicht verbunden",
            transport.IsConnected ? StatusTone.Warning : StatusTone.Neutral);
    }

    // ------------------------------------------------------------- secure text

    private sealed record SendTarget(TransportKind Path, BluetoothDeviceInfo Device);

    private TransportKind? ActiveConnectionKind =>
        transport.IsConnected
            ? transport.IsLanConnection ? TransportKind.Network : TransportKind.Bluetooth
            : null;

    private bool ConnectedTo(SendTarget target)
    {
        if (ActiveConnectionKind != target.Path)
            return false;
        if (connectedDeviceId is not null)
            return string.Equals(connectedDeviceId, target.Device.Id, StringComparison.Ordinal);
        return string.IsNullOrEmpty(connectedName) ||
            string.Equals(connectedName, target.Device.Name, StringComparison.Ordinal);
    }

    /// <summary>Asks the user for an explicit send path and a device found through it.</summary>
    private SendTarget? PickSendTarget()
    {
        using var dialog = new SendTargetDialog(bluetoothDevices, networkDevices, connectedDeviceId);
        if (dialog.ShowDialog(this) != DialogResult.OK ||
            dialog.SelectedDevice is null ||
            dialog.SelectedPath is null)
            return null;
        return new SendTarget(dialog.SelectedPath.Value, dialog.SelectedDevice);
    }

    /// <summary>
    /// Reuses an authenticated session only when it runs over the chosen path to
    /// the chosen device. Otherwise connects explicitly over that path and waits
    /// for the Noise XX/SAS session and the encrypted frame gate.
    /// </summary>
    private async Task<bool> EnsureSendTargetAsync(SendTarget target)
    {
        if (transport.CanSendSecurePayload && ConnectedTo(target))
            return true;

        try
        {
            connectedDeviceId = null;
            AddLog($"Verbinde mit {target.Device.Name} über {PathLabel(target.Path)}");
            await transport.ConnectAsync(target.Device, lifetime.Token);
            connectedDeviceId = target.Device.Id;
            SetConnection(
                target.Device.Name,
                $"Verbunden über {target.Device.Detail} · Noise-XX-Authentifizierung läuft …");
            AddLog($"Verbunden mit {target.Device.Name}");
        }
        catch (OperationCanceledException) when (disposed || lifetime.IsCancellationRequested)
        {
            return false;
        }
        catch (Exception ex)
        {
            connectedDeviceId = null;
            if (!IsUiAlive)
                return false;
            SetConnection(null, "Verbindung fehlgeschlagen");
            AddLog($"Verbindung fehlgeschlagen: {ex.Message}");
            var friendly = UserMessages.ForConnect(ex);
            NoticeDialog.Show(
                this,
                "Verbindung",
                friendly.Title,
                friendly.Message,
                friendly.Detail,
                NoticeKind.Warning);
            UpdateAllState();
            return false;
        }

        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(110);
        while (IsUiAlive && !disposed && !lifetime.IsCancellationRequested && DateTime.UtcNow < deadline)
        {
            if (transport.CanSendSecurePayload && ConnectedTo(target))
            {
                UpdateAllState();
                return true;
            }
            if (!transport.IsConnected)
                break;
            try
            {
                await Task.Delay(150, lifetime.Token);
            }
            catch (OperationCanceledException)
            {
                return false;
            }
        }

        if (IsUiAlive)
        {
            SetStatus("Sichere Verbindung nicht rechtzeitig bereit");
            AddLog("Senden abgebrochen: sichere Verbindung nicht rechtzeitig bereit");
            UpdateAllState();
        }
        return false;
    }

    private async Task SendHelloAsync()
    {
        if (noiseIdentity is null)
        {
            SetStatus(SecureSessionGate.BlockedReason);
            return;
        }

        var target = PickSendTarget();
        if (target is null)
            return;

        using var prompt = new MessageComposerDialog();
        if (prompt.ShowDialog(this) != DialogResult.OK)
            return;

        var body = prompt.MessageText;
        if (string.IsNullOrEmpty(body))
            return;

        if (!await EnsureSendTargetAsync(target))
            return;
        if (!transport.CanSendSecurePayload)
        {
            SetStatus(SecureSessionGate.BlockedReason);
            return;
        }

        var messageId = Guid.NewGuid().ToString("N");
        byte[]? envelope = null;
        try
        {
            envelope = NativeNoise.EncodeTextMessage(
                noiseIdentity.PublicKey,
                messageId,
                DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
                body);
            if (envelope.Length + 18 > transport.MaximumSecurePayloadBytes)
                throw new InvalidDataException("Die Nachricht überschreitet das sichere Nutzdatenlimit des aktuellen Transports.");
            await transport.SendSecureTextAsync(envelope, messageId);
            AddLog("Sichere Nachricht gesendet · warte auf Zustellbestätigung");
            SetStatus("Textnachricht verschlüsselt gesendet");
        }
        catch (Exception ex)
        {
            if (!IsUiAlive)
                return;
            AddLog($"Sicherer Versand fehlgeschlagen: {ex.Message}");
            SetStatus("Sicherer Versand fehlgeschlagen");
            var friendly = UserMessages.ForSend(ex);
            NoticeDialog.Show(
                this,
                "Sichere Nachricht",
                friendly.Title,
                friendly.Message,
                friendly.Detail,
                NoticeKind.Warning);
        }
        finally
        {
            if (envelope is not null)
                CryptographicOperations.ZeroMemory(envelope);
        }
    }

    private async Task SendDeliveryReceiptAsync(string receivedId)
    {
        if (string.IsNullOrWhiteSpace(receivedId) || !transport.CanSendSecurePayload || noiseIdentity is null)
            return;

        byte[]? envelope = null;
        try
        {
            var receiptId = Guid.NewGuid().ToString("N");
            envelope = NativeNoise.EncodeDeliveryReceipt(
                noiseIdentity.PublicKey,
                receiptId,
                DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
                receivedId);
            await transport.SendSecurePayloadAsync(envelope);
        }
        catch (Exception ex)
        {
            AddLog($"Zustellbestätigung konnte nicht gesendet werden: {ex.Message}");
        }
        finally
        {
            if (envelope is not null)
                CryptographicOperations.ZeroMemory(envelope);
        }
    }

    // -------------------------------------------------------------- clipboard

    private static string ClipboardStorePath() => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Ecosys",
        "clipboard-peers.json");

    private void SyncClipboardTimer()
    {
        var shouldPoll = clipboard is not null &&
                         transport.CanSendSecurePayload &&
                         clipboard.CanAutoSend;
        if (shouldPoll)
        {
            if (!clipboardTimer.Enabled)
                clipboardTimer.Start();
        }
        else if (clipboardTimer.Enabled)
        {
            clipboardTimer.Stop();
        }
    }

    private void UpdateClipboardUi()
    {
        if (!IsUiAlive || clipboard is null)
            return;

        var ready = transport.CanSendSecurePayload && clipboard.SessionReady;
        var peerKnown = ready && clipboard.PeerDeviceId is not null;
        var allowed = peerKnown && clipboard.PeerAllowed;
        var remoteReady = allowed && clipboard.RemoteEnabled && clipboard.RemoteMaxChars > 0;
        var peerLabel = string.IsNullOrWhiteSpace(connectedName) ? "das verbundene Gerät" : connectedName;

        clipboardToggleButton.Enabled = peerKnown;
        clipboardToggleButton.Text = allowed ? "Freigabe entziehen" : "Für Gerät freigeben";
        clipboardToggleButton.AccessibleName = allowed
            ? "Zwischenablage-Freigabe für dieses Gerät entziehen"
            : "Zwischenablage für dieses Gerät freigeben";
        clipboardSendNowButton.Enabled = ready && allowed && remoteReady;

        string detail;
        string trailing;
        StatusTone tone;
        if (!ready)
        {
            detail = "Erst nach authentifizierter Verbindung mit einem gekoppelten Gerät verfügbar.";
            trailing = "Gesperrt";
            tone = StatusTone.Neutral;
        }
        else if (!peerKnown)
        {
            detail = "Warte auf die authentifizierte Geräteerkennung.";
            trailing = "Wartet";
            tone = StatusTone.Warning;
        }
        else if (!allowed)
        {
            detail = "Für dieses Gerät nicht freigegeben. Kopierter Text wird nicht übertragen.";
            trailing = "Aus";
            tone = StatusTone.Neutral;
        }
        else if (!remoteReady)
        {
            detail = "Für dieses Gerät freigegeben. Das andere Gerät hat die Freigabe noch nicht aktiviert.";
            trailing = "Wartet";
            tone = StatusTone.Warning;
        }
        else
        {
            detail = $"Nur für {peerLabel} freigegeben. Text wird verschlüsselt übertragen und nicht gespeichert.";
            trailing = "Bereit";
            tone = StatusTone.Success;
        }

        settingsClipboardRow.SetContent("Zwischenablage", Glyph.Clipboard, detail, trailing, tone, false);
        clipboardRow.SetContent("Zwischenablage", Glyph.Clipboard, detail, trailing, tone, true);
        SyncClipboardTimer();
    }

    private async Task ToggleClipboardSharingAsync()
    {
        if (clipboard is null)
            return;
        if (!clipboard.CanToggle)
        {
            SetStatus("Erst mit einem authentifizierten Gerät verbinden");
            return;
        }

        if (!clipboard.Toggle(out var stateToSend) || stateToSend is null)
        {
            AddLog("Zwischenablage-Freigabe konnte nicht gespeichert werden");
            SetStatus("Zwischenablage-Freigabe konnte nicht gespeichert werden");
            return;
        }

        UpdateClipboardUi();
        if (stateToSend.Enabled)
        {
            AddLog("Zwischenablage für das verbundene Gerät freigegeben");
            SetStatus("Zwischenablage-Freigabe aktiv");
        }
        else
        {
            AddLog("Zwischenablage-Freigabe für das verbundene Gerät entzogen");
            SetStatus("Zwischenablage-Freigabe entzogen");
        }
        await SendClipboardStateAsync(stateToSend.Enabled);
    }

    /// <summary>Announces sharing after an authenticated hello, but only for an allowlisted peer.</summary>
    private async Task AnnounceClipboardStateAsync()
    {
        if (clipboard is null || !clipboard.SessionReady || !clipboard.PeerAllowed || clipboard.PeerDeviceId is null)
            return;
        await SendClipboardStateAsync(true);
    }

    private async Task SendClipboardStateAsync(bool enabled)
    {
        if (clipboard is null || !clipboard.SessionReady || noiseIdentity is null || !transport.CanSendSecurePayload)
            return;

        byte[]? envelope = null;
        try
        {
            var messageId = Guid.NewGuid().ToString("N");
            envelope = NativeNoise.EncodeClipboardState(
                noiseIdentity.PublicKey,
                messageId,
                DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
                enabled,
                ClipboardSync.MaxChars);
            await transport.SendSecurePayloadAsync(envelope);
        }
        catch (Exception ex)
        {
            if (!IsUiAlive)
                return;
            AddLog($"Zwischenablage-Status konnte nicht gesendet werden ({ex.GetType().Name})");
            SetStatus("Zwischenablage-Status konnte nicht gesendet werden");
        }
        finally
        {
            if (envelope is not null)
                CryptographicOperations.ZeroMemory(envelope);
        }
    }

    private static string? TryReadClipboardText()
    {
        try
        {
            return System.Windows.Forms.Clipboard.ContainsText()
                ? System.Windows.Forms.Clipboard.GetText()
                : null;
        }
        catch (Exception ex) when (ex is ExternalException or ThreadStateException or ArgumentException)
        {
            // Another process can hold the Windows clipboard open. Poll again later.
            return null;
        }
    }

    private async Task PollClipboardAsync()
    {
        if (disposed || clipboard is null || clipboardSendInFlight)
            return;
        if (!transport.CanSendSecurePayload || !clipboard.CanAutoSend)
        {
            SyncClipboardTimer();
            return;
        }

        var text = TryReadClipboardText();
        if (text is null)
            return;
        var decision = clipboard.PrepareAutoSend(text);
        if (!decision.CanSend || decision.Update is null)
            return;
        await SendClipboardSetAsync(decision.Update);
    }

    private async Task SendClipboardSetAsync(ClipboardUpdate update)
    {
        if (clipboard is null || noiseIdentity is null || !transport.CanSendSecurePayload)
            return;
        if (clipboardSendInFlight)
            return;

        clipboardSendInFlight = true;
        byte[]? envelope = null;
        try
        {
            var messageId = Guid.NewGuid().ToString("N");
            try
            {
                envelope = NativeNoise.EncodeClipboardSet(
                    noiseIdentity.PublicKey,
                    messageId,
                    DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
                    update.Text);
            }
            catch (Exception)
            {
                // Encoding rejects content that exceeds the bounded envelope. Keep
                // the send cache so an unchanged oversized value is not retried.
                if (IsUiAlive)
                {
                    AddLog("Zwischenablage zu groß für den sicheren Kanal");
                    SetStatus("Zwischenablage zu groß für den sicheren Kanal");
                }
                return;
            }

            if (envelope.Length + 18 > transport.MaximumSecurePayloadBytes)
                throw new InvalidDataException("Clipboard envelope exceeds the transport frame limit.");

            await transport.SendSecurePayloadAsync(envelope);
            if (!IsUiAlive)
                return;
            AddLog("Zwischenablage verschlüsselt gesendet");
            SetStatus("Zwischenablage gesendet");
        }
        catch (InvalidDataException)
        {
            // The encoded envelope does not fit the frame limit. Keep the send
            // cache so an unchanged value is not retried on every poll tick.
            if (!IsUiAlive)
                return;
            AddLog("Zwischenablage zu groß für den sicheren Kanal");
            SetStatus("Zwischenablage zu groß für den sicheren Kanal");
        }
        catch (Exception ex)
        {
            clipboard.OnSendFailed();
            if (!IsUiAlive)
                return;
            AddLog($"Zwischenablage konnte nicht gesendet werden ({ex.GetType().Name})");
            SetStatus("Zwischenablage konnte nicht gesendet werden");
        }
        finally
        {
            if (envelope is not null)
                CryptographicOperations.ZeroMemory(envelope);
            clipboardSendInFlight = false;
        }
    }

    private async Task SendClipboardNowAsync()
    {
        if (clipboard is null)
            return;
        if (!transport.CanSendSecurePayload || !clipboard.SessionReady)
        {
            SetStatus("Erst mit einem authentifizierten Gerät verbinden");
            return;
        }
        if (clipboard.PeerDeviceId is null || !clipboard.PeerAllowed)
        {
            SetStatus("Zwischenablage für dieses Gerät zuerst freigeben");
            return;
        }
        if (!clipboard.RemoteEnabled || clipboard.RemoteMaxChars <= 0)
        {
            SetStatus("Das andere Gerät hat die Zwischenablage-Freigabe nicht aktiviert");
            return;
        }
        if (clipboardSendInFlight)
            return;

        var text = TryReadClipboardText();
        if (text is null)
        {
            SetStatus("Keine sendbare Zwischenablage");
            return;
        }

        var decision = clipboard.PrepareManualSend(text);
        if (!decision.CanSend || decision.Update is null)
        {
            SetStatus(decision.Block switch
            {
                ClipboardSendBlock.Empty => "Keine sendbare Zwischenablage",
                ClipboardSendBlock.TooLarge => "Zwischenablage ist zu groß für das andere Gerät",
                ClipboardSendBlock.RemoteDisabled => "Das andere Gerät hat die Zwischenablage-Freigabe nicht aktiviert",
                ClipboardSendBlock.PeerNotAllowed => "Zwischenablage für dieses Gerät zuerst freigeben",
                ClipboardSendBlock.NoSession => "Erst mit einem authentifizierten Gerät verbinden",
                _ => "Kein neuer Zwischenablagentext zum Senden"
            });
            return;
        }

        await SendClipboardSetAsync(decision.Update);
    }

    // ---------------------------------------------------------- file transfer

    private bool CanTransferFiles() =>
        transport.CanSendSecurePayload &&
        transport.MaximumSecurePayloadBytes >= FileTransferRules.MaximumChunkEnvelopeBytes;

    private bool ConnectedOverBle =>
        transport.IsBleConnection;

    private static int Percent(long part, long total) =>
        total <= 0 ? 0 : (int)Math.Clamp(part * 100 / total, 0, 100);

    private async Task ChooseFileAsync()
    {
        if (fileTransfers is null || !fileTransfers.CanStartSend || noiseIdentity is null)
            return;

        using var dialog = new OpenFileDialog
        {
            Title = "Datei auswählen",
            CheckFileExists = true,
            Multiselect = false,
            Filter = "Alle Dateien (*.*)|*.*"
        };
        if (dialog.ShowDialog(this) != DialogResult.OK)
            return;

        var target = PickSendTarget();
        if (target is null)
            return;
        if (!await EnsureSendTargetAsync(target))
            return;
        if (!CanTransferFiles() || !fileTransfers.CanStartSend)
        {
            SetStatus("Sichere Dateiübertragung ist nicht verfügbar");
            AddLog("Dateiversand abgebrochen: sichere Übertragung nicht verfügbar");
            return;
        }
        await fileTransfers.StartSendAsync(dialog.FileName);
    }

    private async Task SendFileViaNfcAsync()
    {
        if (disposed || nfcSendBusy || fileTransfers is null || !IsUiAlive)
            return;

        if (nfcPairingService is null || noiseIdentity is null)
        {
            NoticeDialog.Show(
                this,
                "Mit NFC senden",
                "NFC nicht verfügbar",
                "Die geschützte Noise-Identität ist nicht geladen. NFC kann erst nach sicherem Start verwendet werden.",
                null,
                NoticeKind.Warning);
            return;
        }

        if (!CanTransferFiles() || !fileTransfers.CanStartSend)
        {
            NoticeDialog.Show(
                this,
                "Mit NFC senden",
                "Erst Gerät sicher verbinden",
                "NFC startet nur die Übertragung über eine bereits authentifizierte Verbindung. Verbinde zuerst ein Gerät und warte auf die SAS-Bestätigung.",
                null,
                NoticeKind.Warning);
            return;
        }

        if (!NfcPcscReader.HasReader(out _, out var readerError))
        {
            NoticeDialog.Show(
                this,
                "Mit NFC senden",
                "Kein NFC-Leser gefunden",
                readerError ?? "Dieser PC hat keinen nutzbaren NFC-Leser. Bitte einen PC/SC-NFC-Leser (z. B. ACR122U) anschließen und den Treiber installieren.",
                "Ohne PC/SC-Leser bleibt der normale Dateiversand über „Datei auswählen“ verfügbar.",
                NoticeKind.Warning);
            return;
        }

        var localFingerprint = NfcToken.FingerprintOf(noiseIdentity.PublicKey);
        if (localFingerprint is null)
        {
            NoticeDialog.Show(
                this,
                "Mit NFC senden",
                "NFC nicht verfügbar",
                "Die lokale Noise-Identität hat ein ungültiges Format.",
                null,
                NoticeKind.Warning);
            return;
        }

        using var dialog = new OpenFileDialog
        {
            Title = "Datei für NFC-Versand auswählen",
            CheckFileExists = true,
            Multiselect = false,
            Filter = "Alle Dateien (*.*)|*.*"
        };
        if (dialog.ShowDialog(this) != DialogResult.OK)
            return;

        nfcSendBusy = true;
        UpdateAllState();
        AddLog("NFC aktiv – halte das Android-Gerät an den NFC-Leser");
        SetStatus("NFC aktiv – halte das Android-Gerät an den NFC-Leser …");
        try
        {
            var (ok, message) = await nfcPairingService.WaitForSendAsync(localFingerprint, lifetime.Token);
            if (!IsUiAlive || disposed)
                return;
            if (!ok)
            {
                SetStatus(message);
                AddLog($"NFC nicht bestätigt: {message}");
                NoticeDialog.Show(this, "Mit NFC senden", "NFC nicht bestätigt", message, null, NoticeKind.Warning);
                return;
            }

            if (!CanTransferFiles() || !fileTransfers.CanStartSend)
            {
                SetStatus("NFC bestätigt, aber die sichere Verbindung ist nicht mehr aktiv");
                NoticeDialog.Show(
                    this,
                    "Mit NFC senden",
                    "Verbindung nicht mehr aktiv",
                    "Die NFC-Bestätigung war erfolgreich, aber die sichere Verbindung wurde inzwischen getrennt. Bitte erneut verbinden und noch einmal antippen.",
                    null,
                    NoticeKind.Warning);
                return;
            }

            AddLog("NFC bestätigt – Datei wird über die bestehende Verbindung gesendet");
            SetStatus("NFC bestätigt – Datei wird gesendet …");
            await fileTransfers.StartSendAsync(dialog.FileName);
        }
        catch (OperationCanceledException) when (disposed || lifetime.IsCancellationRequested)
        {
            // The window is closing; no dialog is needed.
        }
        catch (Exception ex)
        {
            if (!IsUiAlive)
                return;
            AddLog($"NFC-Versand fehlgeschlagen: {ex.Message}");
            SetStatus("NFC-Versand fehlgeschlagen");
            NoticeDialog.Show(
                this,
                "Mit NFC senden",
                "NFC-Versand fehlgeschlagen",
                "Die Datei konnte nach der NFC-Bestätigung nicht gestartet werden.",
                ex.Message,
                NoticeKind.Warning);
        }
        finally
        {
            nfcSendBusy = false;
            if (IsUiAlive)
                UpdateAllState();
        }
    }

    private void ShowFileOffer(IncomingFileOffer offer)
    {
        if (!IsUiAlive || fileTransfers is null)
            return;
        if (InvokeRequired)
        {
            PostToUi(() => ShowFileOffer(offer));
            return;
        }

        using var dialog = new FileOfferDialog(offer, connectedName ?? "Ecosys-Gerät");
        var accepted = dialog.ShowDialog(this) == DialogResult.Yes;
        if (accepted)
            _ = fileTransfers.AcceptIncomingOfferAsync(offer.TransferId);
        else
            _ = fileTransfers.RejectIncomingOfferAsync(offer.TransferId);
    }

    private void RefreshFileTransferUi()
    {
        if (!IsUiAlive || fileTransfers is null)
            return;
        if (InvokeRequired)
        {
            PostToUi(RefreshFileTransferUi);
            return;
        }

        var canSendControl = transport.CanSendSecurePayload;
        var canTransfer = CanTransferFiles();
        var outgoing = fileTransfers.Outgoing;
        var incoming = fileTransfers.Incoming;

        string pillText;
        StatusTone pillTone;
        string fileText;
        string detailText;
        switch (outgoing.Stage)
        {
            case FileSendStage.WaitingForAccept:
                pillText = "WARTET AUF ANNAHME";
                pillTone = StatusTone.Warning;
                fileText = FileText(outgoing);
                detailText = outgoing.StatusText;
                break;
            case FileSendStage.Sending:
                pillText = "WIRD GESENDET";
                pillTone = StatusTone.Warning;
                fileText = FileText(outgoing);
                detailText = outgoing.TotalChunks == 0 ? "Leere Datei wird gesendet …" : "Datei wird verschlüsselt gesendet …";
                break;
            case FileSendStage.Sent:
                pillText = "GESENDET";
                pillTone = StatusTone.Success;
                fileText = FileText(outgoing);
                detailText = outgoing.StatusText;
                break;
            case FileSendStage.Rejected:
                pillText = "ABGELEHNT";
                pillTone = StatusTone.Warning;
                fileText = FileText(outgoing);
                detailText = outgoing.StatusText;
                break;
            case FileSendStage.Failed:
                pillText = "FEHLER";
                pillTone = StatusTone.Error;
                fileText = FileText(outgoing);
                detailText = outgoing.StatusText;
                break;
            case FileSendStage.Aborted:
                pillText = "ABGEBROCHEN";
                pillTone = StatusTone.Warning;
                fileText = FileText(outgoing);
                detailText = outgoing.StatusText;
                break;
            default:
                fileText = "Keine Datei ausgewählt";
                pillText = !canSendControl ? "NICHT VERBUNDEN" : "BEREIT";
                pillTone = !canSendControl ? StatusTone.Neutral : StatusTone.Success;
                detailText = !canSendControl
                    ? "Wähle beim Senden Bluetooth oder Netzwerk und ein Gerät, das über diesen Weg gefunden wurde. Die Datei wird nur über den sicheren Kanal gesendet."
                    : transport.IsLanConnection
                        ? "Bereit: Wähle eine Datei bis 100 MB. Über WLAN geht die Übertragung schnell; das andere Gerät muss zustimmen."
                        : ConnectedOverBle
                            ? "Bereit: Wähle eine Datei bis 100 MB. Über BLE ist die Übertragung langsam; das andere Gerät muss zustimmen."
                            : "Bereit: Wähle eine Datei bis 100 MB. Das andere Gerät muss den Empfang bestätigen.";
                break;
        }

        var sendLayoutChanged = sendFilePill.SetState(pillText, pillTone);
        if (sendFileLabel.Text != fileText)
            sendFileLabel.Text = fileText;
        if (sendFileDetail.Text != detailText)
            sendFileDetail.Text = detailText;
        if (toolTip.GetToolTip(sendFileLabel) != fileText)
            toolTip.SetToolTip(sendFileLabel, fileText);
        if (toolTip.GetToolTip(sendFileDetail) != detailText)
            toolTip.SetToolTip(sendFileDetail, detailText);

        var sending = outgoing.Stage == FileSendStage.Sending && outgoing.TotalChunks > 0;
        sendFileProgress.Visible = sending;
        sendFileProgressLabel.Visible = sending;
        if (sending)
        {
            sendFileProgress.Value = outgoing.TotalBytes > 0
                ? (double)outgoing.SentBytes / outgoing.TotalBytes
                : 0d;
            var progressText =
                $"{FileTransferRules.FormatSize(outgoing.SentBytes)} von {FileTransferRules.FormatSize(outgoing.TotalBytes)} · {Percent(outgoing.SentBytes, outgoing.TotalBytes)} % · Chunk {outgoing.ChunksSent} von {outgoing.TotalChunks}";
            if (sendFileProgressLabel.Text != progressText)
                sendFileProgressLabel.Text = progressText;
            sendFileProgress.AccessibleDescription = progressText;
        }
        chooseFileButton.Enabled = noiseAvailable && fileTransfers.CanStartSend;
        nfcSendButton.Enabled = canTransfer && fileTransfers.CanStartSend && !nfcSendBusy;
        if (sendLayoutChanged)
            layoutSendFileCard?.Invoke();

        switch (incoming.Stage)
        {
            case FileReceiveStage.OfferPending:
                pillText = "ANGEBOT";
                pillTone = StatusTone.Warning;
                fileText = IncomingFileText(incoming);
                detailText = "Eingehendes Angebot – entscheide im Dialog, ob du die Datei annimmst.";
                break;
            case FileReceiveStage.Receiving:
                pillText = "EMPFÄNGT";
                pillTone = StatusTone.Warning;
                fileText = IncomingFileText(incoming);
                detailText = incoming.Offer?.Size == 0 ? "Leere Datei wird empfangen …" : "Datei wird empfangen und geprüft …";
                break;
            case FileReceiveStage.Completed:
                pillText = "EMPFANGEN";
                pillTone = StatusTone.Success;
                fileText = IncomingFileText(incoming);
                detailText = incoming.StatusText;
                break;
            case FileReceiveStage.Failed:
                pillText = "FEHLER";
                pillTone = StatusTone.Error;
                fileText = IncomingFileText(incoming);
                detailText = incoming.StatusText;
                break;
            case FileReceiveStage.Aborted:
                pillText = "ABGEBROCHEN";
                pillTone = StatusTone.Warning;
                fileText = IncomingFileText(incoming);
                detailText = incoming.StatusText;
                break;
            default:
                fileText = "Kein eingehendes Angebot";
                pillText = !canSendControl ? "NICHT VERBUNDEN" : "BEREIT";
                pillTone = !canSendControl ? StatusTone.Neutral : StatusTone.Success;
                detailText = !canSendControl
                    ? "Verbinde zuerst ein Gerät, um Dateien zu empfangen."
                    : incoming.StatusText;
                break;
        }

        var receiveLayoutChanged = receiveFilePill.SetState(pillText, pillTone);
        if (receiveFileLabel.Text != fileText)
            receiveFileLabel.Text = fileText;
        if (receiveFileDetail.Text != detailText)
            receiveFileDetail.Text = detailText;
        if (toolTip.GetToolTip(receiveFileLabel) != fileText)
            toolTip.SetToolTip(receiveFileLabel, fileText);
        if (toolTip.GetToolTip(receiveFileDetail) != detailText)
            toolTip.SetToolTip(receiveFileDetail, detailText);

        var receiving = incoming.Stage == FileReceiveStage.Receiving && incoming.Offer is { Size: > 0 };
        receiveFileProgress.Visible = receiving;
        receiveFileProgressLabel.Visible = receiving;
        if (receiving && incoming.Offer is not null)
        {
            receiveFileProgress.Value = (double)incoming.ReceivedBytes / incoming.Offer.Size;
            var progressText =
                $"{FileTransferRules.FormatSize(incoming.ReceivedBytes)} von {FileTransferRules.FormatSize(incoming.Offer.Size)} · {Percent(incoming.ReceivedBytes, incoming.Offer.Size)} %";
            if (receiveFileProgressLabel.Text != progressText)
                receiveFileProgressLabel.Text = progressText;
            receiveFileProgress.AccessibleDescription = progressText;
        }

        var savedPath = incoming.Stage == FileReceiveStage.Completed ? incoming.SavedPath : null;
        receiveFilePathLabel.Visible = savedPath is not null;
        var pathText = savedPath is null ? string.Empty : $"Gespeichert unter: {savedPath}";
        if (receiveFilePathLabel.Text != pathText)
            receiveFilePathLabel.Text = pathText;
        if (toolTip.GetToolTip(receiveFilePathLabel) != (savedPath ?? string.Empty))
            toolTip.SetToolTip(receiveFilePathLabel, savedPath ?? string.Empty);
        if (receiveLayoutChanged)
            layoutReceiveFileCard?.Invoke();
    }

    private static string FileText(OutgoingFileState state) =>
        state.FileName is null
            ? "Keine Datei ausgewählt"
            : $"{state.FileName} · {FileTransferRules.FormatSize(state.TotalBytes)}";

    private static string IncomingFileText(IncomingFileState state) =>
        state.Offer is null
            ? "Kein eingehendes Angebot"
            : $"{state.Offer.FileName} · {FileTransferRules.FormatSize(state.Offer.Size)}";

    private async Task DisconnectAsync()
    {
        try
        {
            await transport.DisconnectAsync();
            connectedDeviceId = null;
            SetConnection(null, "Verbindung getrennt");
            AddLog("Verbindung getrennt");
        }
        catch (Exception ex)
        {
            AddLog($"Trennen fehlgeschlagen: {ex.Message}");
        }
    }

    // -------------------------------------------------- client integrity & updates

    private void OnSessionAuthenticated()
    {
        if (!IsUiAlive)
            return;
        PostToUi(() =>
        {
            var peerId = transport.AuthenticatedPeerDeviceId;
            if (!string.Equals(peerOfficialDeviceId, peerId, StringComparison.Ordinal))
                ResetPeerIntegrity(peerId);
            announceTimer.Stop();
            announceTimer.Start();
            UpdatePeerIntegrityUi();
            UpdateAllState();
        });
    }

    private void OnSessionDisconnected()
    {
        if (!IsUiAlive)
            return;
        PostToUi(() =>
        {
            ResetPeerIntegrity(null);
            announceTimer.Stop();
            UpdatePeerIntegrityUi();
        });
    }

    private void ResetPeerIntegrity(string? peerDeviceId)
    {
        peerOfficialDeviceId = peerDeviceId;
        peerIsOfficial = null;
        peerOfficialReason = null;
        peerSigningKey = null;
        announceSentForSession = false;
        announcedForPeerId = null;
    }

    private async Task SendDeviceAnnounceAsync()
    {
        if (noiseIdentity is null || !transport.CanSendSecurePayload || announceSentForSession)
            return;
        var identity = noiseIdentity;
        announceSentForSession = true;
        byte[]? envelope = null;
        try
        {
            var claim = buildAttestation.IsOfficial
                ? new NativeNoise.BuildClaim(buildAttestation.Version, buildAttestation.ArtifactSha256, buildAttestation.Signature)
                : null;
            var deviceName = SafeDeviceName();
            var messageId = Guid.NewGuid().ToString("N");
            var timestamp = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            envelope = identity.WithPrivateKey(privateKey => NativeNoise.EncodeDeviceAnnounce(
                identity.PublicKey, privateKey, messageId, timestamp, deviceName, "windows", claim));
            await transport.SendSecurePayloadAsync(envelope, lifetime.Token);
            if (IsUiAlive)
                AddLog(buildAttestation.IsOfficial
                    ? $"Build-Ausweis gesendet (offiziell, Version {buildAttestation.Version})"
                    : "Build-Ausweis gesendet (inoffizieller Build)");
        }
        catch (Exception error) when (error is InvalidOperationException or InvalidDataException or CryptographicException or IOException or ObjectDisposedException)
        {
            if (IsUiAlive)
                AddLog($"Build-Ausweis konnte nicht gesendet werden: {error.Message}");
        }
        finally
        {
            if (envelope is not null)
                CryptographicOperations.ZeroMemory(envelope);
        }
    }

    private static string SafeDeviceName()
    {
        var name = Environment.MachineName;
        if (string.IsNullOrWhiteSpace(name))
            return "Ecosys-Windows";
        return name.Length > 32 ? name[..32] : name;
    }

    private async Task OnAnnounceTimeoutAsync()
    {
        announceTimer.Stop();
        if (!IsUiAlive || !transport.CanSendSecurePayload || peerIsOfficial is not null)
            return;
        MarkUnannouncedPeer(transport.AuthenticatedPeerDeviceId);
        if (!updateSettings.RequireOfficialClients)
            return;
        const string reason = "Kein gültiger Build-Ausweis erhalten – Verbindung abgelehnt, weil nur offizielle Clients zugelassen sind.";
        AddLog(reason);
        SetStatus("Verbindung abgelehnt: kein offizieller Client");
        NoticeDialog.Show(this, "Client-Prüfung", "Verbindung abgelehnt", reason, null, NoticeKind.Warning);
        await DisconnectAsync();
    }

    private void HandlePeerAnnounce(
        string? deviceId, string deviceName, string platform, string signingKey,
        bool officialValid, string reason)
    {
        if (string.IsNullOrEmpty(deviceId))
            return;
        if (!PeerSigningKeys.IsDeviceId(deviceId) || !PeerSigningKeys.IsHex(signingKey, 32))
        {
            officialValid = false;
            reason = "Ungültiger Geräteschlüssel im Build-Ausweis";
        }
        else
        {
            var bind = peerSigningKeys.Bind(deviceId, signingKey);
            if (bind is SigningKeyBindResult.Changed or SigningKeyBindResult.Invalid)
            {
                officialValid = false;
                reason = bind == SigningKeyBindResult.Changed
                    ? "Geräteschlüssel hat sich geändert – mögliche Manipulation"
                    : "Geräteschlüssel konnte nicht gespeichert werden";
            }
            else
            {
                peerSigningKey = signingKey;
            }
        }

        peerOfficialDeviceId = deviceId;
        peerIsOfficial = officialValid;
        peerOfficialReason = officialValid ? reason : reason;
        connectedName = deviceName;
        connectedPlatform = platform;
        if (IsUiAlive)
        {
            connectionTitle.Text = deviceName;
            connectionDetail.Text = officialValid
                ? $"{deviceName} ({platform}) · {reason}"
                : $"{deviceName} ({platform}) · Kein offizieller Build – nicht verifiziert";
            AddLog(officialValid
                ? $"Client-Prüfung: {deviceName} ({platform}) ist ein offizieller Build ({reason})"
                : $"WARNUNG: {deviceName} ({platform}) ist kein offizieller Build: {reason}");
            SetStatus(officialValid
                ? $"{deviceName} ist als offizieller Client bestätigt"
                : $"Warnung: {deviceName} ist kein offizieller Ecosys-Build");
        }

        announceTimer.Stop();

        UpdatePeerIntegrityUi();

        if (!officialValid && updateSettings.RequireOfficialClients)
        {
            var message = $"Verbindung abgelehnt: {deviceName} ist kein offizieller, signierter Ecosys-Client ({reason}).";
            AddLog(message);
            SetStatus("Verbindung abgelehnt: kein offizieller Client");
            if (IsUiAlive)
            {
                NoticeDialog.Show(this, "Client-Prüfung", "Nur offizielle Clients zugelassen", message, null, NoticeKind.Warning);
                _ = DisconnectAsync();
            }
        }
    }

    /// <summary>A peer that never announced itself is treated as an unknown/foreign client.</summary>
    private void MarkUnannouncedPeer(string? deviceId)
    {
        var name = connectedName ?? "Das verbundene Gerät";
        var reason = deviceId is null
            ? "Absender unbekannt"
            : "Kein Build-Ausweis empfangen (älterer oder fremder Client)";
        peerIsOfficial = false;
        peerOfficialReason = reason;
        if (IsUiAlive)
        {
            AddLog($"WARNUNG: {name} hat keinen Build-Ausweis gesendet: {reason}");
            SetStatus($"Warnung: {name} ist kein verifizierter offizieller Client");
        }
        UpdatePeerIntegrityUi();
    }

    private string? VerifyIncomingOfferSignature(
        string? deviceId, string transferId, string fileName, ulong size, uint chunks,
        string sha256, string signer, string signature)
    {
        if (string.IsNullOrEmpty(deviceId))
            return "Datei abgelehnt: Absender konnte nicht authentifiziert werden.";
        if (string.IsNullOrEmpty(signer) || string.IsNullOrEmpty(signature))
            return "Datei abgelehnt: Signatur der SHA-256-Prüfsumme fehlt – möglicherweise beschädigt oder manipuliert.";
        if (!NativeNoise.VerifyFileSignature(signer, transferId, fileName, size, chunks, sha256, signature))
            return "Datei abgelehnt: Signatur der SHA-256-Prüfsumme ist ungültig – die Datei ist möglicherweise beschädigt oder manipuliert.";
        var bound = peerSigningKey;
        if (bound is null && !peerSigningKeys.TryGet(deviceId, out bound))
            return "Datei abgelehnt: Der Geräteschlüssel des Absenders wurde noch nicht bestätigt.";
        if (!string.Equals(bound, signer, StringComparison.Ordinal))
            return "Datei abgelehnt: Die Prüfsumme ist nicht an den Geräteschlüssel dieses Geräts gebunden – möglicherweise manipuliert.";
        return null;
    }

    private void UpdatePeerIntegrityUi()
    {
        if (!IsUiAlive)
            return;
        var connected = transport.CanSendSecurePayload && peerOfficialDeviceId is not null;
        if (connected && peerOfficialDeviceId is not null &&
            !string.Equals(peerOfficialDeviceId, transport.AuthenticatedPeerDeviceId, StringComparison.Ordinal))
        {
            peerIsOfficial = null;
            peerOfficialReason = null;
        }

        string detail;
        string trailing;
        StatusTone tone;
        if (!connected)
        {
            detail = "Beim Verbinden tauschen beide Seiten einen signierten Build-Ausweis aus.";
            trailing = "—";
            tone = StatusTone.Neutral;
        }
        else if (peerIsOfficial == true)
        {
            detail = $"Offizieller, mit dem Projekt-Schlüssel signierter Build ({peerOfficialReason}).";
            trailing = "Offiziell";
            tone = StatusTone.Success;
        }
        else if (peerIsOfficial == false)
        {
            detail = $"Kein offizieller Ecosys-Build: {peerOfficialReason}. Die Verbindung ist nicht verifiziert.";
            trailing = "Nicht offiziell";
            tone = StatusTone.Error;
        }
        else
        {
            detail = "Build-Ausweis des verbundenen Geräts wird geprüft …";
            trailing = "Wird geprüft";
            tone = StatusTone.Warning;
        }

        peerIntegrityRow.SetContent("Client-Prüfung", Glyph.ShieldCheck, detail, trailing, tone, true);
        var warning = connected && peerIsOfficial != true;
        clientWarningCard.Visible = warning;
        clientWarningCard.Height = warning ? 78 : 0;
        clientWarningCard.SetContent(
            Glyph.ShieldCheck,
            peerIsOfficial == false ? "Verbindung nicht verifiziert" : "Client wird geprüft",
            peerIsOfficial == false
                ? $"Kein offizieller Ecosys-Build: {peerOfficialReason}"
                : "Der Build-Ausweis des verbundenen Geräts wird noch geprüft.");
        peerIntegrityLabel.Text = !connected
            ? string.Empty
            : peerIsOfficial == true
                ? $"Offizieller Client: {peerOfficialReason}"
                : $"Warnung: Kein offizieller Ecosys-Build – {peerOfficialReason}. Die Verbindung ist nicht verifiziert.";
        peerIntegrityLabel.ForeColor = peerIsOfficial == true ? Theme.Accent : Theme.Warning;

        ownBuildRow.SetContent(
            "Build-Ausweis",
            Glyph.ShieldCheck,
            buildAttestation.IsOfficial
                ? $"Dieser Build ist offiziell signiert (Version {buildAttestation.Version})."
                : $"Inoffizieller Build: {buildAttestation.Reason}",
            buildAttestation.IsOfficial ? "Offiziell" : "Inoffiziell",
            buildAttestation.IsOfficial ? StatusTone.Success : StatusTone.Warning,
            false);
        officialClientsRow.SetContent(
            "Nur offizielle Clients zulassen",
            Glyph.ShieldCheck,
            updateSettings.RequireOfficialClients
                ? "Unsignierte oder fremde Clients werden abgelehnt."
                : "Warnung bei unsignierten oder fremden Clients; Verbindung bleibt erlaubt.",
            updateSettings.RequireOfficialClients ? "An" : "Aus",
            updateSettings.RequireOfficialClients ? StatusTone.Success : StatusTone.Neutral,
            false);
        autoUpdateRow.SetContent(
            "Automatische Updates",
            Glyph.Sync,
            updateSettings.AutomaticUpdates
                ? "Prüft beim Start GitHub Releases und installiert nur signierte Pakete."
                : "Update-Kanal ist ausgeschaltet; manuelle Prüfung bleibt möglich.",
            updateSettings.AutomaticUpdates ? "An" : "Aus",
            updateSettings.AutomaticUpdates ? StatusTone.Success : StatusTone.Neutral,
            false);
        officialClientsButton.Text = updateSettings.RequireOfficialClients
            ? "Nur offizielle Clients: An"
            : "Nur offizielle Clients zulassen";
        autoUpdateButton.Text = updateSettings.AutomaticUpdates
            ? "Automatische Updates: An"
            : "Automatische Updates: Aus";
        if (pages.TryGetValue(PageId.Dashboard, out var dashboard))
            dashboard.Relayout();
    }

    private void ToggleRequireOfficialClients()
    {
        updateSettings.RequireOfficialClients = !updateSettings.RequireOfficialClients;
        if (!updateSettings.Save())
            AddLog("Einstellung konnte nicht gespeichert werden");
        AddLog(updateSettings.RequireOfficialClients
            ? "Nur offizielle Clients zulassen aktiviert"
            : "Nur offizielle Clients zulassen deaktiviert");
        UpdatePeerIntegrityUi();
        if (updateSettings.RequireOfficialClients && transport.CanSendSecurePayload && peerIsOfficial != true)
        {
            announceTimer.Stop();
            if (peerIsOfficial == false)
            {
                var reason = peerOfficialReason ?? "Kein offizieller Build-Ausweis";
                AddLog($"Verbindung wird wegen nicht-offiziellem Client getrennt: {reason}");
                _ = DisconnectAsync();
            }
            else
            {
                announceTimer.Start();
            }
        }
    }

    private void ToggleAutomaticUpdates()
    {
        updateSettings.AutomaticUpdates = !updateSettings.AutomaticUpdates;
        if (!updateSettings.Save())
            AddLog("Einstellung konnte nicht gespeichert werden");
        AddLog(updateSettings.AutomaticUpdates
            ? "Automatische Updates aktiviert"
            : "Automatische Updates deaktiviert");
        UpdatePeerIntegrityUi();
    }

    private async Task CheckForUpdatesAsync(bool silent)
    {
        if (updateCheckRunning || !IsUiAlive)
            return;
        updateCheckRunning = true;
        try
        {
            if (!silent)
                SetStatus("Suche nach Updates …");
            var result = await new UpdateService().CheckAndInstallAsync(buildAttestation.Version, lifetime.Token).ConfigureAwait(true);
            if (!IsUiAlive)
                return;
            AddLog(result.Message);
            if (!silent || result.UpdateStarted)
                SetStatus(result.Message);
            if (!silent)
            {
                NoticeDialog.Show(
                    this,
                    "Updates",
                    result.UpdateStarted ? "Update wird installiert" : "Update-Prüfung",
                    result.Message,
                    result.UpdateStarted ? "Ecosys beendet sich, ersetzt die Dateien und startet neu." : null,
                    result.UpdateStarted ? NoticeKind.Info : NoticeKind.Warning);
            }
            if (result.RequiresExit)
                Close();
        }
        catch (Exception error) when (error is InvalidOperationException or IOException or DllNotFoundException or System.Net.Http.HttpRequestException)
        {
            if (IsUiAlive)
            {
                AddLog($"Update-Prüfung fehlgeschlagen: {error.Message}");
                if (!silent)
                    NoticeDialog.Show(this, "Updates", "Update-Prüfung fehlgeschlagen", error.Message, null, NoticeKind.Warning);
            }
        }
        finally
        {
            updateCheckRunning = false;
        }
    }

    private void InstallOfflineUpdate()
    {
        if (!IsUiAlive)
            return;
        using var dialog = new OpenFileDialog
        {
            Title = "Signiertes Update auswählen (ecosys-update.json oder ZIP)",
            CheckFileExists = true,
            Multiselect = false,
            Filter = "Ecosys Update (ecosys-update.json, *.zip)|ecosys-update.json;*.zip|Alle Dateien (*.*)|*.*"
        };
        if (dialog.ShowDialog(this) != DialogResult.OK)
            return;
        var result = UpdateService.InstallFromOfflineFile(dialog.FileName, buildAttestation.Version);
        AddLog(result.Message);
        SetStatus(result.Message);
        NoticeDialog.Show(
            this,
            "Offline-Update",
            result.UpdateStarted ? "Update wird installiert" : "Offline-Update",
            result.Message,
            result.UpdateStarted
                ? "Signatur und SHA-256 wurden geprüft. Ecosys beendet sich und startet mit der neuen Version neu."
                : "Es wurde nichts installiert, wenn Signatur oder Prüfsumme nicht stimmen.",
            result.UpdateStarted ? NoticeKind.Info : NoticeKind.Warning);
        if (result.RequiresExit)
            Close();
    }

    private void VerifyOfflineFile()
    {
        if (!IsUiAlive)
            return;
        using var fileDialog = new OpenFileDialog
        {
            Title = "Zu prüfende Datei auswählen",
            CheckFileExists = true,
            Multiselect = false,
            Filter = "Alle Dateien (*.*)|*.*"
        };
        if (fileDialog.ShowDialog(this) != DialogResult.OK)
            return;
        using var manifestDialog = new OpenFileDialog
        {
            Title = "Signiertes Datei-Manifest auswählen (.json)",
            CheckFileExists = true,
            Multiselect = false,
            Filter = "Ecosys Datei-Manifest (*.json)|*.json|Alle Dateien (*.*)|*.*"
        };
        if (manifestDialog.ShowDialog(this) != DialogResult.OK)
            return;

        string title;
        string message;
        string? detail = null;
        NoticeKind kind;
        try
        {
            using var document = JsonDocument.Parse(File.ReadAllBytes(manifestDialog.FileName));
            var root = document.RootElement;
            string Text(string name) => root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
                ? value.GetString() ?? string.Empty : string.Empty;
            ulong Number(string name) => root.TryGetProperty(name, out var value) && value.TryGetUInt64(out var parsed) ? parsed : 0;
            if (!string.Equals(Text("format"), "ecosys-file-manifest/1", StringComparison.Ordinal))
                throw new InvalidDataException("Unbekanntes Manifest-Format.");
            var transferId = Text("transferId");
            var fileName = Text("fileName");
            var size = Number("size");
            var chunks = (uint)Math.Min(uint.MaxValue, Number("chunks"));
            var sha256 = Text("sha256");
            var senderDeviceId = Text("senderDeviceId");
            var signer = Text("signer");
            var signature = Text("signature");
            if (!NativeNoise.VerifyFileSignature(signer, transferId, fileName, size, chunks, sha256, signature))
            {
                title = "Manifest-Signatur ungültig";
                message = "Das Datei-Manifest ist nicht gültig signiert. Die Datei ist möglicherweise beschädigt oder manipuliert.";
                kind = NoticeKind.Error;
            }
            else if (!peerSigningKeys.TryGet(senderDeviceId, out var knownKey) ||
                     !string.Equals(knownKey, signer, StringComparison.Ordinal))
            {
                title = "Unbekanntes Gerät";
                message = "Der Absender oder sein Geräteschlüssel ist nicht bekannt. Offline werden nur Dateien bekannter, gekoppelter Geräte geprüft.";
                kind = NoticeKind.Warning;
            }
            else
            {
                var bytes = File.ReadAllBytes(fileDialog.FileName);
                var actual = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(bytes)).ToLowerInvariant();
                if ((ulong)bytes.LongLength != size || !string.Equals(actual, sha256, StringComparison.Ordinal))
                {
                    title = "Datei beschädigt oder manipuliert";
                    message = "Die SHA-256-Prüfsumme der Datei weicht von der signierten Prüfsumme ab.";
                    detail = $"Erwartet: {sha256}";
                    kind = NoticeKind.Error;
                }
                else
                {
                    title = "Datei gültig";
                    message = $"Signatur und SHA-256 passen zum bekannten Gerät {senderDeviceId}.";
                    detail = $"SHA-256: {actual}";
                    kind = NoticeKind.Info;
                }
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or InvalidDataException or CryptographicException or InvalidOperationException or DllNotFoundException)
        {
            title = "Offline-Prüfung fehlgeschlagen";
            message = error.Message;
            kind = NoticeKind.Error;
        }

        offlineVerifyRow.SetContent(
            "Offline-Prüfung",
            Glyph.Folder,
            message,
            kind == NoticeKind.Error ? "Ungültig" : kind == NoticeKind.Warning ? "Unbekannt" : "Gültig",
            kind == NoticeKind.Error ? StatusTone.Error : kind == NoticeKind.Warning ? StatusTone.Warning : StatusTone.Success,
            false);
        AddLog($"Offline-Prüfung: {title}");
        NoticeDialog.Show(this, "Offline-Prüfung", title, message, detail, kind);
    }

    private void OnMessage(string raw)
    {
        if (!IsUiAlive)
            return;
        if (InvokeRequired)
        {
            PostToUi(() => OnMessage(raw));
            return;
        }

        // BluetoothTransport raises this event only after Noise decryption, Rust schema
        // validation, replay protection and sender-to-peer binding have succeeded.
        try
        {
            using var document = JsonDocument.Parse(raw);
            var root = document.RootElement;
            var kind = root.GetProperty("type").GetString();
            var payload = root.GetProperty("payload");
            var validatedSender = root.GetProperty("sender").GetString();
            if (clipboard is not null && clipboard.SessionReady &&
                validatedSender is not null && clipboard.PeerDeviceId != validatedSender)
            {
                // Every frame here passed Rust sender-to-Noise-key binding, so this
                // device ID is an authenticated peer identity, not a display name.
                clipboard.AttachPeer(validatedSender);
                UpdateClipboardUi();
                if (clipboard.PeerAllowed)
                    _ = AnnounceClipboardStateAsync();
            }
            switch (kind)
            {
                case "hello":
                {
                    var name = payload.GetProperty("deviceName").GetString() ?? "Ecosys-Gerät";
                    var platform = payload.GetProperty("platform").GetString() ?? "unbekannte Plattform";
                    connectedPlatform = platform;
                    connectedName = name;
                    connectionTitle.Text = name;
                    connectionDetail.Text = $"{name} ({platform}) · Noise-authentifizierter Peer";
                    AddLog($"Sicheres Hello von {name} ({platform})");
                    SetStatus($"{name} ist sicher verbunden");
                    if (camera is not null && transport.CanSendSecurePayload)
                    {
                        cameraPeerAttached = true;
                        camera.AttachPeer(name, true);
                        UpdateCameraUi();
                    }
                    // The sender field is bound to the authenticated Noise key by Rust.
                    clipboard?.AttachPeer(root.GetProperty("sender").GetString());
                    UpdateClipboardUi();
                    UpdateDeviceBar();
                    RefreshDeviceSwitcherIfOpen();
                    _ = AnnounceClipboardStateAsync();
                    break;
                }
                case "clipboard.state":
                {
                    // The envelope passed Rust authentication, peer binding and replay checks.
                    if (EcosysMessage.TryParseClipboardState(raw, out var remoteEnabled, out var remoteMaxChars))
                    {
                        if (clipboard?.HandleRemoteState(remoteEnabled, remoteMaxChars) == true)
                            UpdateClipboardUi();
                    }
                    break;
                }
                case "clipboard.set":
                {
                    var format = payload.TryGetProperty("format", out var formatElement) &&
                                 formatElement.ValueKind == JsonValueKind.String
                        ? formatElement.GetString()
                        : null;
                    // Unknown formats are ignored before any content is read.
                    if (!string.Equals(format, ClipboardSync.Format, StringComparison.Ordinal))
                        break;
                    if (!EcosysMessage.TryParseClipboard(raw, out var clipboardText, out var clipboardHash, out var clipboardBytes))
                        break;
                    if (clipboard?.HandleIncomingSet(format, clipboardText, clipboardHash, clipboardBytes, out var incomingUpdate) != true ||
                        incomingUpdate is null)
                        break;
                    try
                    {
                        System.Windows.Forms.Clipboard.SetText(incomingUpdate.Text);
                        AddLog("Zwischenablage vom verbundenen Gerät übernommen");
                        SetStatus("Zwischenablage aktualisiert");
                        ShowClipboardReceivedNotice();
                    }
                    catch (Exception ex) when (ex is ExternalException or ThreadStateException or ArgumentException)
                    {
                        // A busy clipboard is not an error worth interrupting the user for.
                        AddLog("Zwischenablage konnte nicht aktualisiert werden");
                    }
                    break;
                }
                case "text":
                {
                    AddLog($"Sichere Nachricht: {payload.GetProperty("text").GetString()}");
                    var receivedId = root.GetProperty("messageId").GetString();
                    if (!string.IsNullOrWhiteSpace(receivedId))
                        _ = SendDeliveryReceiptAsync(receivedId);
                    break;
                }
                case "receipt":
                    AddLog($"Zustellung bestätigt: {payload.GetProperty("receivedMessageId").GetString()}");
                    break;
                case "ping":
                    AddLog("Authentifizierter Ping empfangen");
                    break;
                case "pong":
                    AddLog("Authentifizierter Pong empfangen");
                    break;
                case "device.announce":
                {
                    var deviceName = payload.TryGetProperty("deviceName", out var nameElement) && nameElement.ValueKind == JsonValueKind.String
                        ? nameElement.GetString() ?? "Ecosys-Gerät" : "Ecosys-Gerät";
                    var platform = payload.TryGetProperty("platform", out var platformElement) && platformElement.ValueKind == JsonValueKind.String
                        ? platformElement.GetString() ?? "unbekannte Plattform" : "unbekannte Plattform";
                    var signingKey = payload.TryGetProperty("signingKey", out var keyElement) && keyElement.ValueKind == JsonValueKind.String
                        ? keyElement.GetString() ?? string.Empty : string.Empty;
                    var binding = payload.TryGetProperty("signingKeySignature", out var bindingElement) && bindingElement.ValueKind == JsonValueKind.String
                        ? bindingElement.GetString() ?? string.Empty : string.Empty;
                    var claimsOfficial = payload.TryGetProperty("official", out var officialElement) && officialElement.ValueKind == JsonValueKind.True;
                    var officialVersion = payload.TryGetProperty("officialVersion", out var versionElement) && versionElement.ValueKind == JsonValueKind.String
                        ? versionElement.GetString() ?? string.Empty : string.Empty;
                    var officialArtifact = payload.TryGetProperty("officialArtifactSha256", out var artifactElement) && artifactElement.ValueKind == JsonValueKind.String
                        ? artifactElement.GetString() ?? string.Empty : string.Empty;
                    var officialSignature = payload.TryGetProperty("officialSignature", out var signatureElement) && signatureElement.ValueKind == JsonValueKind.String
                        ? signatureElement.GetString() ?? string.Empty : string.Empty;
                    var bindingValid = !string.IsNullOrEmpty(validatedSender) &&
                        NativeNoise.VerifyDeviceAnnounce(validatedSender, signingKey, binding);
                    var officialValid = claimsOfficial && bindingValid &&
                        NativeNoise.VerifyOfficialClaim(platform, officialVersion, officialArtifact, officialSignature);
                    var reason = officialValid
                        ? $"Offizieller Build {officialVersion}"
                        : !bindingValid
                            ? "Geräteschlüssel-Bindung ungültig"
                            : claimsOfficial
                                ? "Build-Signatur ungültig"
                                : "Nicht signierter oder fremder Client";
                    HandlePeerAnnounce(validatedSender, deviceName, platform, signingKey, officialValid, reason);
                    break;
                }
                case "file.offer":
                case "file.start":
                {
                    var transferId = payload.GetProperty("transferId").GetString() ?? string.Empty;
                    var fileName = payload.GetProperty("fileName").GetString() ?? string.Empty;
                    var fileSize = payload.GetProperty("size").GetInt64();
                    var fileChunks = payload.GetProperty("chunks").GetInt64();
                    var fileSha256 = payload.GetProperty("sha256").GetString() ?? string.Empty;
                    var signer = payload.TryGetProperty("signer", out var signerElement) && signerElement.ValueKind == JsonValueKind.String
                        ? signerElement.GetString() ?? string.Empty : string.Empty;
                    var signature = payload.TryGetProperty("signature", out var signatureElement) && signatureElement.ValueKind == JsonValueKind.String
                        ? signatureElement.GetString() ?? string.Empty : string.Empty;
                    if (peerIsOfficial is null)
                        MarkUnannouncedPeer(validatedSender);
                    if (updateSettings.RequireOfficialClients && peerIsOfficial != true)
                    {
                        var reason = "Datei abgelehnt: Nur offizielle Clients sind zugelassen.";
                        fileTransfers?.RejectUntrustedOffer(transferId, fileName, fileSize, fileChunks, fileSha256, reason);
                        AddLog(reason);
                        SetStatus(reason);
                        _ = DisconnectAsync();
                        break;
                    }
                    var signatureError = VerifyIncomingOfferSignature(
                        validatedSender, transferId, fileName, (ulong)Math.Max(0, fileSize), (uint)Math.Max(0, fileChunks),
                        fileSha256, signer, signature);
                    if (signatureError is not null)
                    {
                        fileTransfers?.RejectUntrustedOffer(transferId, fileName, fileSize, fileChunks, fileSha256, signatureError);
                        AddLog(signatureError);
                        SetStatus(signatureError);
                        break;
                    }
                    fileTransfers?.HandleIncomingOffer(transferId, fileName, fileSize, fileChunks, fileSha256);
                    break;
                }
                case "file.accept":
                    fileTransfers?.HandleIncomingAccept(payload.GetProperty("transferId").GetString() ?? string.Empty);
                    break;
                case "file.reject":
                    fileTransfers?.HandleIncomingReject(payload.GetProperty("transferId").GetString() ?? string.Empty);
                    break;
                case "file.chunk":
                    fileTransfers?.HandleIncomingChunk(
                        payload.GetProperty("transferId").GetString() ?? string.Empty,
                        (uint)payload.GetProperty("index").GetInt64(),
                        payload.GetProperty("data").GetString() ?? string.Empty);
                    break;
                case "file.finish":
                    fileTransfers?.HandleIncomingFinish(
                        payload.GetProperty("transferId").GetString() ?? string.Empty,
                        payload.GetProperty("sha256").GetString() ?? string.Empty);
                    break;
                case "file.complete":
                    fileTransfers?.HandleIncomingComplete(
                        payload.GetProperty("transferId").GetString() ?? string.Empty,
                        payload.GetProperty("sha256").GetString() ?? string.Empty);
                    break;
                case "file.cancel":
                    fileTransfers?.HandleIncomingCancel(
                        payload.GetProperty("transferId").GetString() ?? string.Empty);
                    break;
                case "file.error":
                    fileTransfers?.HandleIncomingError(
                        payload.GetProperty("transferId").GetString() ?? string.Empty,
                        payload.TryGetProperty("message", out var errorMessage) ? errorMessage.GetString() : null);
                    break;
                case "file.ack":
                    // Flow-control acknowledgement from an iOS receiver. The legacy
                    // Windows sender streams chunks without waiting and ignores it.
                    break;
                case "video.start":
                case "video.frame":
                case "video.stop":
                    camera?.HandleVideoMessage(kind, payload);
                    break;
                case "video.request":
                    // Windows sends video.request to the iPhone; an inbound request is ignored.
                    break;
            }
        }
        catch (Exception ex)
        {
            // Fail closed: never display or log an envelope that cannot be rendered safely,
            // and never let a malformed envelope crash the UI thread.
            AddLog($"Authentifizierte Nachricht konnte nicht dargestellt werden ({ex.GetType().Name}).");
            SetStatus("Authentifizierte Nachricht konnte nicht dargestellt werden.");
        }
    }

    // ---------------------------------------------------------- continuity camera

    private void RefreshCameraDeviceList(IReadOnlyList<BluetoothDeviceInfo> devices)
    {
        cameraDevices = devices;
        var previousId = cameraSelectedDeviceId ?? (cameraDeviceCombo.SelectedItem as CameraDeviceItem)?.Device.Id;
        cameraDeviceCombo.BeginUpdate();
        try
        {
            cameraDeviceCombo.Items.Clear();
            var selectedIndex = -1;
            for (var index = 0; index < devices.Count; index++)
            {
                var device = devices[index];
                cameraDeviceCombo.Items.Add(new CameraDeviceItem(device));
                if (previousId is not null && string.Equals(device.Id, previousId, StringComparison.Ordinal))
                    selectedIndex = index;
            }
            if (selectedIndex >= 0)
                cameraDeviceCombo.SelectedIndex = selectedIndex;
            else if (cameraDeviceCombo.Items.Count > 0)
                cameraDeviceCombo.SelectedIndex = 0;
        }
        finally
        {
            cameraDeviceCombo.EndUpdate();
        }
        UpdateCameraUi();
    }

    private void SyncCameraPeer()
    {
        if (camera is null)
            return;
        var ready = transport.CanSendSecurePayload;
        var name = connectedName;
        if (ready)
        {
            cameraPeerAttached = true;
            camera.AttachPeer(name, true);
        }
        else
        {
            camera.AttachPeer(name, false);
            if (cameraPeerAttached)
            {
                cameraPeerAttached = false;
                camera.DetachPeer("Verbindung getrennt – die virtuelle Kamera zeigt ein schwarzes Bild.");
            }
        }
    }

    private async Task ConnectCameraDeviceAsync()
    {
        if (!IsUiAlive)
            return;
        var device = (cameraDeviceCombo.SelectedItem as CameraDeviceItem)?.Device;
        if (device is null)
            return;
        await ConnectAsync(device);
    }

    private async Task ToggleCameraAsync()
    {
        if (!IsUiAlive || camera is null)
            return;
        cameraToggleButton.Enabled = false;
        try
        {
            if (camera.State is ContinuityCameraState.Starting or ContinuityCameraState.Streaming)
                await camera.StopAsync(lifetime.Token);
            else
                await camera.StartAsync(lifetime.Token);
        }
        catch (OperationCanceledException) when (disposed || lifetime.IsCancellationRequested)
        {
            // Closing the window ends the stream cleanly.
        }
        catch (Exception ex)
        {
            AddLog($"Kamera: {ex.Message}");
        }
        finally
        {
            if (IsUiAlive)
                UpdateCameraUi();
        }
    }

    private void UpdateCameraUi()
    {
        if (disposed || !IsUiAlive)
            return;
        if (InvokeRequired)
        {
            PostToUi(UpdateCameraUi);
            return;
        }

        var secure = transport.CanSendSecurePayload;
        cameraConnectionLabel.Text = secure
            ? $"Sicher verbunden mit {connectedName ?? "Ecosys-Gerät"}"
            : transport.IsConnected
                ? "Verbindung wird aufgebaut … Noise-XX-Authentifizierung läuft."
                : cameraDevices.Count == 0
                    ? "Nicht verbunden · noch kein Gerät gefunden."
                    : "Nicht verbunden";

        var hasSelection = cameraDeviceCombo.SelectedItem is CameraDeviceItem;
        cameraConnectButton.Enabled = hasSelection && !IsAnyScanning;

        if (camera is null)
        {
            cameraToggleButton.Enabled = false;
            cameraPill.SetState("NICHT VERBUNDEN", StatusTone.Neutral);
            return;
        }

        var state = camera.State;
        string pillText;
        StatusTone tone;
        if (!secure)
        {
            pillText = state == ContinuityCameraState.Interrupted ? "UNTERBROCHEN" : "NICHT VERBUNDEN";
            tone = state == ContinuityCameraState.Interrupted ? StatusTone.Warning : StatusTone.Neutral;
        }
        else
        {
            (pillText, tone) = state switch
            {
                ContinuityCameraState.Starting => ("STARTET …", StatusTone.Warning),
                ContinuityCameraState.Streaming => ("LIVE", StatusTone.Success),
                ContinuityCameraState.Interrupted => ("UNTERBROCHEN", StatusTone.Warning),
                ContinuityCameraState.Error => ("FEHLER", StatusTone.Error),
                _ => ("BEREIT", StatusTone.Success)
            };
        }
        cameraPill.SetState(pillText, tone);

        var detail = camera.StatusDetail;
        if (!string.IsNullOrWhiteSpace(camera.LastError))
            detail = string.IsNullOrWhiteSpace(detail) ? camera.LastError! : $"{detail} {camera.LastError}";
        if (cameraDetailLabel.Text != detail)
        {
            cameraDetailLabel.Text = detail;
            toolTip.SetToolTip(cameraDetailLabel, detail);
        }

        var info = camera.StreamInfo;
        cameraStatsLabel.Text = info is null
            ? $"Frames: {camera.FramesReceived} · verworfen: {camera.FramesDropped}"
            : $"{info.Width}×{info.Height} · {info.Fps} fps · empfangen: {camera.FramesPerSecond:0} fps · Frames: {camera.FramesReceived} · verworfen: {camera.FramesDropped}";

        var busy = state is ContinuityCameraState.Starting or ContinuityCameraState.Streaming;
        var toggleText = busy ? "Übertragung stoppen" : "Übertragung starten";
        if (cameraToggleButton.Text != toggleText)
            cameraToggleButton.Text = toggleText;
        cameraToggleButton.Enabled = busy || camera.CanStart;

        cameraPreview.SetPlaceholder(busy
            ? "Warte auf das Kamerabild vom iPhone …"
            : "Kein Bild – Übertragung starten");

        string vcamState;
        string vcamDetail;
        StatusTone vcamTone;
        if (!camera.VirtualCameraSupported)
        {
            vcamState = "Nicht unterstützt";
            vcamDetail = "Die virtuelle Kamera benötigt Windows 11 mit Media Foundation Virtual Camera.";
            vcamTone = StatusTone.Error;
        }
        else if (!camera.VirtualCameraRegistered)
        {
            vcamState = "Nicht registriert";
            vcamDetail = "Die Medienquelle ist noch nicht als COM-Server registriert.";
            vcamTone = StatusTone.Warning;
        }
        else if (camera.VirtualCameraActive)
        {
            vcamState = "Aktiv";
            vcamDetail = "Andere Programme können die Ecosys-Kamera jetzt auswählen.";
            vcamTone = StatusTone.Success;
        }
        else
        {
            vcamState = "Bereit";
            vcamDetail = "Registriert. Sie erscheint, sobald die Übertragung gestartet wird.";
            vcamTone = StatusTone.Neutral;
        }
        cameraVirtualStateRow.SetContent("Status", Glyph.ShieldCheck, vcamDetail, vcamState, vcamTone, false);
        if (cameraVirtualHintLabel.Text != camera.VirtualCameraHint)
        {
            cameraVirtualHintLabel.Text = camera.VirtualCameraHint;
            toolTip.SetToolTip(cameraVirtualHintLabel, camera.VirtualCameraHint);
        }
    }

    // --------------------------------------------------------------- pairing

    private void InitializeNoiseIdentity()
    {
        nfcPairingService ??= new NfcPairingService();
        try
        {
            nativeNoise = new NativeNoise();
            noiseIdentityStore = new NoiseIdentityStore();
            noiseIdentity = noiseIdentityStore.LoadOrCreate(nativeNoise);
            transport.ConfigureNoise(nativeNoise, noiseIdentity, noiseIdentityStore, RequestNoisePairingApprovalAsync);
            noiseAvailable = true;
            noiseSecurityDetail.Text =
                "Noise-XX-Identität ist mit Windows DPAPI geschützt. Live-RFCOMM-, BLE- und WLAN-Pairing mit SAS-Bestätigung sind verfügbar. App-Frames bleiben gesperrt, bis die Sitzung authentifiziert ist.";
        }
        catch (Exception ex)
        {
            noiseAvailable = false;
            noiseSecurityDetail.Text =
                "Rust Noise oder DPAPI-Identität nicht verfügbar. Sichere Sitzungen bleiben gesperrt.";
            AddLog($"Noise-Identität nicht verfügbar: {ex.Message}");
        }
        UpdateAllState();
    }

    private Task<bool> RequestNoisePairingApprovalAsync(string pairingCode, CancellationToken cancellationToken)
    {
        var completion = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);

        void ShowPrompt()
        {
            try
            {
                if (IsDisposed || Disposing || cancellationToken.IsCancellationRequested)
                {
                    completion.TrySetResult(false);
                    return;
                }

                var localFingerprint = noiseIdentity is null ? null : NfcToken.FingerprintOf(noiseIdentity.PublicKey);
                using var dialog = new PairingDialog(pairingCode, cancellationToken, nfcPairingService, localFingerprint);
                var result = dialog.ShowDialog(this);
                completion.TrySetResult(result == DialogResult.Yes && !cancellationToken.IsCancellationRequested);
            }
            catch (Exception ex)
            {
                // A UI callback exception must neither crash the app nor leave the
                // pairing coordinator waiting; rejecting the prompt fails closed.
                AddLog($"Sicherheitsabfrage konnte nicht angezeigt werden: {ex.Message}");
                completion.TrySetResult(false);
            }
        }

        if (IsDisposed || Disposing)
            completion.TrySetResult(false);
        else if (InvokeRequired)
        {
            try
            {
                BeginInvoke((Action)ShowPrompt);
            }
            catch (Exception ex) when (ex is InvalidOperationException or ObjectDisposedException)
            {
                completion.TrySetResult(false);
            }
        }
        else
            ShowPrompt();

        return completion.Task;
    }

    // ------------------------------------------------------------ known peers

    private static string PeerStorePath() => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        "Ecosys",
        "peers.json");

    private void SavePeers()
    {
        if (!peers.Save())
            AddLog("Geräteliste konnte nicht gespeichert werden");
    }

    private void RefreshPeers()
    {
        peersCard.Refresh(NormalKnownPeers, null);
        if (pages.TryGetValue(PageId.Devices, out var devicesPage))
            devicesPage.Relayout();
        UpdateDeviceBar();
        RefreshDeviceSwitcherIfOpen();
    }

    private void TogglePeerTrust(string id)
    {
        var peer = peers.Find(id);
        if (peer is null)
            return;

        var trusted = !peer.Trusted;
        if (!peers.SetTrusted(id, trusted))
            return;

        SavePeers();
        AddLog(trusted
            ? $"{peer.Name} lokal freigegeben (keine kryptografische Bestätigung)"
            : $"Lokale Freigabe für {peer.Name} entzogen");
        SetStatus(trusted
            ? $"{peer.Name} lokal freigegeben"
            : $"Lokale Freigabe für {peer.Name} entzogen");

        RefreshPeers();
    }

    private void ClearPeerHistory()
    {
        var removed = peers.ForgetUntrusted();
        if (removed == 0)
        {
            SetStatus("Verlauf enthält nur lokal freigegebene Geräte");
            AddLog("Verlauf: nichts zu leeren");
            return;
        }

        SavePeers();
        RefreshPeers();
        var plural = removed == 1 ? "" : "e";
        SetStatus($"{removed} Gerät{plural} vergessen");
        AddLog($"Verlauf geleert · {removed} Gerät{plural}");
    }

    private void AddLog(string message)
    {
        activity.Insert(0, $"{DateTime.Now:HH:mm:ss}  {message}");
        if (activity.Count > 6)
            activity.RemoveAt(activity.Count - 1);
        RefreshActivity();
    }

    private void RefreshActivity()
    {
        if (!IsUiAlive)
            return;
        if (InvokeRequired)
        {
            PostToUi(RefreshActivity);
            return;
        }
        activityList.SetEntries(activity);
    }

    private bool IsUiAlive => !disposed && !IsDisposed && !Disposing;

    private void PostToUi(Action action)
    {
        if (!IsUiAlive || !IsHandleCreated)
            return;
        try
        {
            BeginInvoke(action);
        }
        catch (InvalidOperationException)
        {
            // The window closed between the check and the call (also covers ObjectDisposedException).
        }
    }

    private static void OpenSettings(string uri)
    {
        try
        {
            Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true });
        }
        catch
        {
            // Opening the Windows settings page is best effort only.
        }
    }

    // --------------------------------------------------------------- keyboard

    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        if (keyData == Keys.Escape && deviceSwitcher.Visible)
        {
            CloseDeviceSwitcher();
            deviceBar.Focus();
            return true;
        }

        foreach (var item in Navigation)
        {
            if (keyData == (Keys.Control | item.Shortcut))
            {
                ShowPage(item.Id);
                navButtons[item.Id].Focus();
                return true;
            }
        }

        if (keyData == Keys.F5)
        {
            // Discovery always needs an explicit path choice in the device overview.
            RevealDeviceSearch();
            return true;
        }

        if (keyData is Keys.Up or Keys.Down && ActiveControl is SidebarNavButton current)
        {
            var index = Array.FindIndex(Navigation, item => navButtons[item.Id] == current);
            if (index >= 0)
            {
                var next = keyData == Keys.Down
                    ? (index + 1) % Navigation.Length
                    : (index - 1 + Navigation.Length) % Navigation.Length;
                navButtons[Navigation[next].Id].Focus();
                return true;
            }
        }

        return base.ProcessCmdKey(ref msg, keyData);
    }

    // ---------------------------------------------------------------- window

    private void UpdateMaximizedBounds()
    {
        var screen = Screen.FromControl(this);
        MaximizedBounds = screen.WorkingArea;
    }

    private void ToggleMaximize()
    {
        UpdateMaximizedBounds();
        WindowState = WindowState == FormWindowState.Maximized
            ? FormWindowState.Normal
            : FormWindowState.Maximized;
    }

    private void DragWindow(object? sender, MouseEventArgs e)
    {
        if (e.Button != MouseButtons.Left)
            return;

        ReleaseCapture();
        SendMessage(Handle, 0xA1, 0x2, 0);
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        TryEnableRoundedCorners();
    }

    protected override CreateParams CreateParams
    {
        get
        {
            var parameters = base.CreateParams;
            parameters.ClassStyle |= 0x00020000; // CS_DROPSHADOW
            return parameters;
        }
    }

    private void TryEnableRoundedCorners()
    {
        try
        {
            var preference = 2; // DWMWCP_ROUND
            _ = DwmSetWindowAttribute(Handle, 33, ref preference, sizeof(int));
        }
        catch
        {
            // Windows 10 does not support rounded window corners.
        }
    }

    protected override void WndProc(ref Message m)
    {
        const int WmNcHitTest = 0x0084;
        const int HtClient = 1;

        base.WndProc(ref m);

        if (m.Msg != WmNcHitTest || (int)m.Result != HtClient || WindowState != FormWindowState.Normal)
            return;

        var cursor = PointToClient(Cursor.Position);
        var border = Math.Max(4, LogicalToDeviceUnits(6));
        var left = cursor.X <= border;
        var right = cursor.X >= ClientSize.Width - border;
        var top = cursor.Y <= border;
        var bottom = cursor.Y >= ClientSize.Height - border;

        if (top && left) m.Result = (IntPtr)13;        // HTTOPLEFT
        else if (top && right) m.Result = (IntPtr)14;  // HTTOPRIGHT
        else if (bottom && left) m.Result = (IntPtr)16; // HTBOTTOMLEFT
        else if (bottom && right) m.Result = (IntPtr)17; // HTBOTTOMRIGHT
        else if (left) m.Result = (IntPtr)10;           // HTLEFT
        else if (right) m.Result = (IntPtr)11;          // HTRIGHT
        else if (top) m.Result = (IntPtr)12;            // HTTOP
        else if (bottom) m.Result = (IntPtr)15;         // HTBOTTOM
    }

    [DllImport("user32.dll")]
    private static extern bool ReleaseCapture();

    [DllImport("user32.dll")]
    private static extern IntPtr SendMessage(IntPtr hWnd, int msg, int wParam, int lParam);

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
}


/// <summary>ComboBox item wrapper so the camera page keeps device IDs stable.</summary>
internal sealed record CameraDeviceItem(BluetoothDeviceInfo Device)
{
    public override string ToString() => $"{Device.Name} · {Device.Detail}";
}

/// <summary>Dark themed drop-down used by the Continuity Camera device picker.</summary>
internal sealed class ThemedComboBox : ComboBox
{
    public ThemedComboBox()
    {
        DropDownStyle = ComboBoxStyle.DropDownList;
        FlatStyle = FlatStyle.Flat;
        DrawMode = DrawMode.OwnerDrawFixed;
        BackColor = Theme.Input;
        ForeColor = Theme.Ink;
        ItemHeight = 28;
    }

    protected override void OnDrawItem(DrawItemEventArgs e)
    {
        if (e.Index < 0 || e.Index >= Items.Count)
            return;
        var selected = (e.State & DrawItemState.Selected) != 0 && (e.State & DrawItemState.ComboBoxEdit) == 0;
        using var background = new SolidBrush(selected ? Theme.SurfaceHover : Theme.Input);
        e.Graphics.FillRectangle(background, e.Bounds);
        var text = GetItemText(Items[e.Index]);
        TextRenderer.DrawText(
            e.Graphics,
            text,
            Theme.Body,
            new Rectangle(e.Bounds.X + 8, e.Bounds.Y, Math.Max(0, e.Bounds.Width - 12), e.Bounds.Height),
            Theme.Ink,
            TextFormatFlags.NoPrefix | TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.EndEllipsis);
    }
}

/// <summary>Dark preview panel that paints the latest decoded BGRA frame with aspect fit.</summary>
internal sealed class CameraPreviewPanel : Control
{
    private Bitmap? frame;
    private string placeholder = "Kein Bild – Übertragung starten";

    public CameraPreviewPanel()
    {
        SetStyle(
            ControlStyles.UserPaint |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Theme.Card;
        TabStop = false;
        AccessibleRole = AccessibleRole.Graphic;
    }

    public void SetPlaceholder(string text)
    {
        if (string.Equals(placeholder, text, StringComparison.Ordinal))
            return;
        placeholder = text;
        Invalidate();
    }

    /// <summary>Must be called on the UI thread with top-down BGRA32 pixels.</summary>
    public void SetFrame(byte[] bgra, int width, int height)
    {
        if (width <= 0 || height <= 0 || bgra.Length < width * height * 4)
            return;
        Bitmap bitmap;
        try
        {
            bitmap = new Bitmap(width, height, PixelFormat.Format32bppArgb);
            var data = bitmap.LockBits(new Rectangle(0, 0, width, height), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
            try
            {
                for (var y = 0; y < height; y++)
                {
                    Marshal.Copy(bgra, y * width * 4, data.Scan0 + y * data.Stride, width * 4);
                }
            }
            finally
            {
                bitmap.UnlockBits(data);
            }
        }
        catch
        {
            return;
        }
        var old = frame;
        frame = bitmap;
        old?.Dispose();
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.Clear(Theme.Card);
        var bounds = new RectangleF(0.5f, 0.5f, Math.Max(1, Width - 1f), Math.Max(1, Height - 1f));
        using (var path = Theme.RoundRect(bounds, Theme.RadiusInner))
        using (var fill = new SolidBrush(Theme.CardDeep))
        using (var border = new Pen(Theme.Line))
        {
            graphics.FillPath(fill, path);
            graphics.DrawPath(border, path);
        }

        var current = frame;
        if (current is null)
        {
            TextRenderer.DrawText(
                graphics,
                placeholder,
                Theme.BodySmall,
                new Rectangle(12, 0, Math.Max(0, Width - 24), Height),
                Theme.Faint,
                TextFormatFlags.NoPrefix | TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.WordBreak);
            return;
        }

        const int padding = 6;
        var availableWidth = Math.Max(1, Width - padding * 2);
        var availableHeight = Math.Max(1, Height - padding * 2);
        var scale = Math.Min((float)availableWidth / current.Width, (float)availableHeight / current.Height);
        var drawWidth = Math.Max(1, (int)Math.Round(current.Width * scale));
        var drawHeight = Math.Max(1, (int)Math.Round(current.Height * scale));
        var x = (Width - drawWidth) / 2;
        var y = (Height - drawHeight) / 2;
        graphics.InterpolationMode = InterpolationMode.HighQualityBilinear;
        graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
        graphics.DrawImage(current, new Rectangle(x, y, drawWidth, drawHeight));
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            frame?.Dispose();
            frame = null;
        }
        base.Dispose(disposing);
    }
}
