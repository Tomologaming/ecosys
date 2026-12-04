using System.Security.Cryptography;
using System.Diagnostics;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Text.Json;
using Ecosys.Windows.Protocol;
using Ecosys.Windows.Security;
using Ecosys.Windows.Sync;
using Ecosys.Windows.Transport;

namespace Ecosys.Windows.UI;

internal sealed class EcosysForm : Form
{
    private const int DefaultCardWidth = 560;
    private const int TitleBarHeight = 46;
    private const int HeroHeight = 190;

    private readonly BluetoothTransport transport = new();
    private readonly CardStack content = new();
    private readonly Panel titleBar = new();
    private readonly Panel hero = new GradientHeader();
    private readonly Panel statusRule = new();
    private readonly Label statusLabel = new();
    private readonly Dot statusDot = new();
    private readonly Label countLabel = new();
    private readonly Label connectionTitle = new();
    private readonly Label connectionDetail = new();
    private readonly Label activityLabel = new();
    private readonly DeviceListPanel deviceList = new();
    private readonly RoundedButton scanButton = new();
    private readonly RoundedButton sendButton = new();
    private readonly RoundedButton disconnectButton = new();
    private readonly List<string> activity = new();
    private readonly Label localIdLabel = new();
    private readonly Label clipboardDetail = new();
    private readonly RoundedButton clipboardToggle = new();
    private readonly RoundedButton clipboardSendButton = new();
    private readonly KnownPeersCard peersCard = new();
    private readonly Label noiseSecurityDetail = new();

    private KnownPeers peers = new();
    private DeviceIdentity? identity;
    private NativeNoise? nativeNoise;
    private NoiseIdentityStore? noiseIdentityStore;
    private NoiseIdentityMaterial? noiseIdentity;

    public EcosysForm()
    {
        Text = "Ecosys";
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(700, 840);
        MinimumSize = new Size(560, 620);
        BackColor = Theme.Page;
        DoubleBuffered = true;
        AutoScaleMode = AutoScaleMode.Dpi;
        Icon = LogoArt.AppIcon;
        KeyPreview = true;

        peers = KnownPeers.Open(PeerStorePath());
        BuildUi();
        WireEvents();
        InitializeNoiseIdentity();

        AddLog("Ecosys gestartet");
        Shown += async (_, _) =>
        {
            UpdateMaximizedBounds();
            LayoutChrome();
            await ScanAsync();
        };
        Resize += (_, _) => LayoutChrome();
        FormClosed += async (_, _) =>
        {
            identity?.Dispose();
            noiseIdentity?.Dispose();
            await transport.DisposeAsync();
        };
    }

    private void BuildUi()
    {
        var root = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            RowCount = 3,
            BackColor = Theme.Page
        };
        root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, TitleBarHeight));
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, HeroHeight));
        root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        Controls.Add(root);

        BuildTitleBar();
        BuildHero();
        root.Controls.Add(titleBar, 0, 0);
        root.Controls.Add(hero, 0, 1);
        root.Controls.Add(content, 0, 2);

        content.Dock = DockStyle.Fill;
        content.Padding = new Padding(26, 16, 26, 24);
        BuildContent();
        content.Resize += (_, _) => content.Relayout();
    }

    private void BuildTitleBar()
    {
        titleBar.Dock = DockStyle.Fill;
        titleBar.BackColor = Theme.Page;

        var mark = new PictureBox
        {
            Image = LogoArt.Image,
            SizeMode = PictureBoxSizeMode.Zoom,
            Size = new Size(22, 22),
            Location = new Point(24, 12),
            BackColor = Theme.Page
        };
        var wordmark = new Label
        {
            Text = "Ecosys",
            Font = Theme.Semibold,
            ForeColor = Theme.Ink,
            AutoSize = true,
            Location = new Point(54, 13),
            BackColor = Theme.Page
        };
        var border = new Panel { Dock = DockStyle.Bottom, Height = 1, BackColor = Theme.Line };

        titleBar.Controls.Add(mark);
        titleBar.Controls.Add(wordmark);
        titleBar.Controls.Add(border);

        mark.MouseDown += DragWindow;
        mark.MouseDoubleClick += (_, _) => ToggleMaximize();
        wordmark.MouseDown += DragWindow;
        wordmark.MouseDoubleClick += (_, _) => ToggleMaximize();
        titleBar.MouseDown += DragWindow;
        titleBar.MouseDoubleClick += (_, _) => ToggleMaximize();

        titleBar.Controls.Add(ChromeButton("—", false, () => WindowState = FormWindowState.Minimized));
        titleBar.Controls.Add(ChromeButton("▢", false, ToggleMaximize));
        titleBar.Controls.Add(ChromeButton("✕", true, Close));
    }

    private Button ChromeButton(string text, bool close, Action action)
    {
        var button = new RoundedButton
        {
            Text = text,
            Size = new Size(42, 30),
            Radius = 8,
            FillColor = Theme.Page,
            HoverColor = close ? Color.FromArgb(232, 74, 78) : Color.FromArgb(226, 232, 236),
            PressedColor = close ? Color.FromArgb(208, 58, 62) : Color.FromArgb(214, 222, 227),
            TextColor = close ? Theme.Muted : Theme.Muted,
            HoverTextColor = close ? Color.White : Theme.Ink,
            Font = new Font("Segoe UI", 9.5f),
            BackColor = Theme.Page,
            TabStop = false
        };
        button.Click += (_, _) => action();
        return button;
    }

    private void BuildHero()
    {
        hero.Dock = DockStyle.Fill;

        var logo = new PictureBox
        {
            Image = LogoArt.Image,
            SizeMode = PictureBoxSizeMode.Zoom,
            Size = new Size(64, 64),
            Location = new Point(26, 24),
            BackColor = Color.Transparent
        };
        var title = new Label
        {
            Text = "Ecosys",
            Font = Theme.Hero,
            ForeColor = Color.White,
            AutoSize = true,
            Location = new Point(104, 22),
            BackColor = Color.Transparent
        };
        var tagline = new Label
        {
            Text = "P R I V A T .   D I R E K T .   D E I N S .",
            Font = Theme.Section,
            ForeColor = Color.FromArgb(158, 214, 195),
            AutoSize = true,
            Location = new Point(106, 66),
            BackColor = Color.Transparent
        };
        var subtitle = new Label
        {
            Text = "Geräte verbinden sich direkt – ohne Cloud, ohne Konto.",
            Font = Theme.HeroSub,
            ForeColor = Color.FromArgb(206, 222, 228),
            AutoSize = true,
            Location = new Point(106, 88),
            BackColor = Color.Transparent
        };

        statusRule.BackColor = Color.FromArgb(52, 84, 96);
        statusRule.Size = new Size(DefaultCardWidth, 1);
        statusRule.Location = new Point(26, 134);
        statusRule.Anchor = AnchorStyles.Bottom | AnchorStyles.Left | AnchorStyles.Right;

        statusDot.Size = new Size(9, 9);
        statusDot.Fill = Color.FromArgb(132, 150, 160);
        statusDot.BackColor = Color.Transparent;
        statusDot.Anchor = AnchorStyles.Bottom | AnchorStyles.Left;

        statusLabel.Text = "Bluetooth wird geprüft …";
        statusLabel.Font = Theme.Semibold;
        statusLabel.ForeColor = Color.FromArgb(214, 228, 233);
        statusLabel.AutoSize = false;
        statusLabel.AutoEllipsis = true;
        statusLabel.BackColor = Color.Transparent;
        statusLabel.Anchor = AnchorStyles.Bottom | AnchorStyles.Left | AnchorStyles.Right;

        hero.Controls.Add(logo);
        hero.Controls.Add(title);
        hero.Controls.Add(tagline);
        hero.Controls.Add(subtitle);
        hero.Controls.Add(statusRule);
        hero.Controls.Add(statusDot);
        hero.Controls.Add(statusLabel);
    }

    private void BuildContent()
    {
        var identityCard = BuildIdentityCard();
        content.AddItem(identityCard, 12);
        content.AddItem(BuildNoiseSecurityCard(), 16);

        content.AddItem(BuildNearbyHeader(), 6);

        deviceList.EmptyTitle = "Noch nicht gesucht";
        deviceList.EmptyDetail = "Tippe auf „Suchen“, um Ecosys-Geräte in der Nähe zu finden.";
        content.AddItem(deviceList, 12);

        var hint = BuildHintCard();
        content.AddItem(hint, 20);

        content.AddItem(Section("VERBINDUNG"), 6);
        content.AddItem(BuildConnectionCard(), 18);

        content.AddItem(Section("ZWISCHENABLAGE"), 6);
        content.AddItem(BuildClipboardCard(), 18);

        content.AddItem(Section("BEKANNTE GERÄTE"), 6);
        content.AddItem(peersCard, 18);

        content.AddItem(Section("AKTIVITÄT"), 6);
        activityLabel.Font = Theme.Mono;
        activityLabel.ForeColor = Theme.Muted;
        activityLabel.BackColor = Color.Transparent;
        activityLabel.Dock = DockStyle.Fill;
        activityLabel.TextAlign = ContentAlignment.TopLeft;
        activityLabel.AutoSize = false;

        var activityCard = CreateCard(112);
        activityCard.Padding = new Padding(16, 12, 16, 12);
        activityCard.Controls.Add(activityLabel);
        content.AddItem(activityCard, 12);

        var footer = new Label
        {
            Text = "Direkt zwischen deinen Geräten · keine Cloud · keine Server",
            Font = Theme.BodyTiny,
            ForeColor = Theme.Faint,
            TextAlign = ContentAlignment.MiddleCenter,
            AutoSize = false,
            Height = 26,
            BackColor = Theme.Page
        };
        content.AddItem(footer, 12);

        RefreshActivity();
        RefreshPeers();
    }

    private RoundedPanel BuildIdentityCard()
    {
        var card = CreateCard(80);
        card.Controls.Add(new IconTile(40, 12) { Location = new Point(16, 20) });

        var name = new Label
        {
            Text = Environment.MachineName,
            Font = Theme.CardTitle,
            ForeColor = Theme.Ink,
            AutoSize = true,
            Location = new Point(68, 18),
            BackColor = Color.Transparent
        };
        var platform = new Label
        {
            Text = "Windows · Ecosys Bluetooth",
            Font = Theme.BodySmall,
            ForeColor = Theme.Muted,
            AutoSize = true,
            Location = new Point(68, 40),
            BackColor = Color.Transparent
        };

        var idCaption = new Label
        {
            Text = "GERÄTE-ID · LEGACY",
            Font = Theme.Section,
            ForeColor = Theme.Faint,
            AutoSize = true,
            Location = new Point(236, 18),
            BackColor = Color.Transparent
        };
        localIdLabel.Text = "wird geladen";
        localIdLabel.Font = Theme.Mono;
        localIdLabel.ForeColor = Theme.Muted;
        localIdLabel.AutoSize = true;
        localIdLabel.Location = new Point(236, 36);
        localIdLabel.BackColor = Color.Transparent;

        var settings = new RoundedButton
        {
            Text = "Bluetooth-Einstellungen",
            Size = new Size(176, 34),
            Location = new Point(DefaultCardWidth - 176 - 16, 23),
            Anchor = AnchorStyles.Top | AnchorStyles.Right,
            FillColor = Color.FromArgb(232, 238, 242),
            HoverColor = Color.FromArgb(219, 229, 235),
            PressedColor = Color.FromArgb(208, 219, 226),
            TextColor = Theme.Ink,
            HoverTextColor = Theme.Ink,
            Radius = 9,
            Font = Theme.Semibold
        };
        settings.Click += (_, _) => OpenSettings("ms-settings:bluetooth");

        card.Controls.Add(name);
        card.Controls.Add(platform);
        card.Controls.Add(idCaption);
        card.Controls.Add(localIdLabel);
        card.Controls.Add(settings);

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

    private RoundedPanel BuildNoiseSecurityCard()
    {
        var card = CreateCard(76);
        var title = new Label
        {
            Text = "RUST NOISE XX · WINDOWS",
            Font = Theme.Section,
            ForeColor = Theme.Faint,
            AutoSize = true,
            Location = new Point(16, 12),
            BackColor = Color.Transparent
        };
        noiseSecurityDetail.Text = "Rust-Sicherheitskern wird initialisiert …";
        noiseSecurityDetail.Font = Theme.BodySmall;
        noiseSecurityDetail.ForeColor = Theme.Muted;
        noiseSecurityDetail.AutoSize = false;
        noiseSecurityDetail.AutoEllipsis = true;
        noiseSecurityDetail.Location = new Point(16, 34);
        noiseSecurityDetail.Size = new Size(DefaultCardWidth - 32, 30);
        noiseSecurityDetail.BackColor = Color.Transparent;
        card.Controls.Add(title);
        card.Controls.Add(noiseSecurityDetail);
        return card;
    }

    private void InitializeNoiseIdentity()
    {
        try
        {
            nativeNoise = new NativeNoise();
            noiseIdentityStore = new NoiseIdentityStore();
            noiseIdentity = noiseIdentityStore.LoadOrCreate(nativeNoise);
            transport.ConfigureNoise(nativeNoise, noiseIdentity, noiseIdentityStore, RequestNoisePairingApprovalAsync);
            noiseSecurityDetail.Text =
                "Noise-Identität mit Windows DPAPI geschützt. Live-RFCOMM- und BLE-Pairing mit SAS-Bestätigung verfügbar; App-Frames bleiben gesperrt.";
        }
        catch (Exception ex)
        {
            noiseSecurityDetail.Text =
                "Rust Noise oder DPAPI-Identität nicht verfügbar. Sichere Sitzung bleibt gesperrt.";
            AddLog($"Noise-Identität nicht verfügbar: {ex.Message}");
        }
    }

    private Task<bool> RequestNoisePairingApprovalAsync(string pairingCode, CancellationToken cancellationToken)
    {
        var completion = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);

        void ShowPrompt()
        {
            if (IsDisposed || Disposing || cancellationToken.IsCancellationRequested)
            {
                completion.TrySetResult(false);
                return;
            }

            using var dialog = new Form
            {
                Text = "Sicheres Gerät koppeln",
                FormBorderStyle = FormBorderStyle.FixedDialog,
                StartPosition = FormStartPosition.CenterParent,
                MinimizeBox = false,
                MaximizeBox = false,
                ShowInTaskbar = false,
                ClientSize = new Size(440, 250),
                BackColor = Theme.Page,
                Font = Theme.Body
            };

            var explanation = new Label
            {
                Text = "Vergleiche den folgenden Sicherheitscode mit dem anderen Gerät. Nur fortfahren, wenn beide Geräte exakt denselben Code anzeigen.",
                Location = new Point(22, 20),
                Size = new Size(396, 58),
                ForeColor = Theme.Ink,
                BackColor = Theme.Page
            };
            var code = new Label
            {
                Text = pairingCode,
                Location = new Point(22, 92),
                Size = new Size(396, 48),
                TextAlign = ContentAlignment.MiddleCenter,
                Font = new Font("Consolas", 24, FontStyle.Bold),
                ForeColor = Theme.Blue,
                BackColor = Theme.Page
            };
            var reject = new Button
            {
                Text = "Ablehnen",
                DialogResult = DialogResult.No,
                Location = new Point(214, 174),
                Size = new Size(96, 38)
            };
            var approve = new Button
            {
                Text = "Code stimmt überein",
                DialogResult = DialogResult.Yes,
                Location = new Point(316, 174),
                Size = new Size(108, 38)
            };
            dialog.Controls.AddRange([explanation, code, reject, approve]);
            dialog.CancelButton = reject;
            dialog.AcceptButton = reject;

            _ = dialog.Handle; // Ensure cancellation can close the modal prompt immediately.
            using var registration = cancellationToken.Register(() =>
            {
                if (!dialog.IsDisposed && dialog.IsHandleCreated)
                {
                    try { dialog.BeginInvoke((Action)dialog.Close); }
                    catch (InvalidOperationException) { }
                }
            });

            var result = dialog.ShowDialog(this);
            completion.TrySetResult(result == DialogResult.Yes && !cancellationToken.IsCancellationRequested);
        }

        if (IsDisposed || Disposing)
            completion.TrySetResult(false);
        else if (InvokeRequired)
            BeginInvoke((Action)ShowPrompt);
        else
            ShowPrompt();

        return completion.Task;
    }

    private Control BuildNearbyHeader()
    {
        var host = new Panel { Height = 46, Width = DefaultCardWidth, BackColor = Theme.Page };

        var title = new Label
        {
            Text = "ECOSYS-GERÄTE IN DER NÄHE",
            Font = Theme.Section,
            ForeColor = Theme.Ink,
            AutoSize = true,
            Location = new Point(2, 2),
            BackColor = Theme.Page
        };

        countLabel.Text = "Noch nicht gesucht";
        countLabel.Font = Theme.BodySmall;
        countLabel.ForeColor = Theme.Muted;
        countLabel.AutoSize = true;
        countLabel.Location = new Point(2, 21);
        countLabel.BackColor = Theme.Page;

        scanButton.Text = "Suchen";
        scanButton.Size = new Size(104, 32);
        scanButton.FillColor = Theme.Blue;
        scanButton.HoverColor = Theme.BlueHover;
        scanButton.PressedColor = Theme.BlueHover;
        scanButton.TextColor = Color.White;
        scanButton.Font = Theme.Semibold;
        scanButton.BackColor = Theme.Page;
        scanButton.Radius = 9;
        scanButton.Location = new Point(DefaultCardWidth - 104, 3);
        scanButton.Anchor = AnchorStyles.Top | AnchorStyles.Right;
        scanButton.Click += async (_, _) => await ScanAsync();

        host.Controls.Add(title);
        host.Controls.Add(countLabel);
        host.Controls.Add(scanButton);
        host.Resize += (_, _) => scanButton.Location = new Point(host.Width - scanButton.Width, 3);
        return host;
    }

    private static Panel Section(string text, Control? right = null)
    {
        var host = new Panel { Height = right is null ? 24 : 32, Width = DefaultCardWidth, BackColor = Theme.Page };
        var label = new Label
        {
            Text = text,
            Font = Theme.Section,
            ForeColor = Theme.Ink,
            AutoSize = true,
            BackColor = Theme.Page
        };
        label.Location = new Point(2, right is null ? 6 : 10);
        host.Controls.Add(label);

        if (right is not null)
        {
            right.Dock = DockStyle.None;
            right.Location = new Point(DefaultCardWidth - right.Width, 0);
            right.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            host.Controls.Add(right);
        }

        return host;
    }

    private RoundedPanel BuildHintCard()
    {
        var card = new RoundedPanel
        {
            Height = 62,
            Fill = Theme.MintTint,
            BorderColor = Theme.MintLine,
            Radius = 12
        };
        var title = new Label
        {
            Text = "Beide Geräte brauchen Bluetooth",
            Font = Theme.Semibold,
            ForeColor = Color.FromArgb(32, 78, 62),
            AutoSize = true,
            Location = new Point(16, 10),
            BackColor = Color.Transparent
        };
        var detail = new Label
        {
            Text = "Beim ersten Verbinden kann Windows eine Kopplung bestätigen lassen.",
            Font = Theme.BodySmall,
            ForeColor = Color.FromArgb(72, 108, 92),
            AutoSize = true,
            Location = new Point(16, 32),
            BackColor = Color.Transparent
        };
        card.Controls.Add(title);
        card.Controls.Add(detail);
        return card;
    }

    private RoundedPanel BuildConnectionCard()
    {
        var card = CreateCard(112);

        connectionTitle.Text = "Kein Gerät verbunden";
        connectionTitle.Font = Theme.CardTitle;
        connectionTitle.ForeColor = Theme.Ink;
        connectionTitle.AutoSize = true;
        connectionTitle.Location = new Point(16, 14);
        connectionTitle.BackColor = Color.Transparent;

        connectionDetail.Text = "Wähle oben ein Gerät aus, um eine Verbindung aufzubauen.";
        connectionDetail.Font = Theme.BodySmall;
        connectionDetail.ForeColor = Theme.Muted;
        connectionDetail.AutoSize = true;
        connectionDetail.Location = new Point(16, 38);
        connectionDetail.BackColor = Color.Transparent;

        sendButton.Text = "Text senden";
        sendButton.Size = new Size(132, 36);
        sendButton.Location = new Point(16, 62);
        sendButton.FillColor = Theme.Green;
        sendButton.HoverColor = Theme.GreenHover;
        sendButton.PressedColor = Theme.GreenHover;
        sendButton.TextColor = Color.White;
        sendButton.Radius = 9;
        sendButton.Enabled = false;
        sendButton.Click += async (_, _) => await SendHelloAsync();

        disconnectButton.Text = "Trennen";
        disconnectButton.Size = new Size(96, 36);
        disconnectButton.Location = new Point(156, 62);
        disconnectButton.FillColor = Theme.Card;
        disconnectButton.HoverColor = Color.FromArgb(246, 248, 249);
        disconnectButton.PressedColor = Color.FromArgb(238, 242, 244);
        disconnectButton.TextColor = Theme.Muted;
        disconnectButton.HoverTextColor = Theme.Ink;
        disconnectButton.OutlineColor = Theme.Line;
        disconnectButton.Radius = 9;
        disconnectButton.Enabled = false;
        disconnectButton.Click += async (_, _) => await DisconnectAsync();

        card.Controls.Add(connectionTitle);
        card.Controls.Add(connectionDetail);
        card.Controls.Add(sendButton);
        card.Controls.Add(disconnectButton);
        return card;
    }

    private RoundedPanel BuildClipboardCard()
    {
        var card = CreateCard(126);

        var title = new Label
        {
            Text = "Text zwischen den Geräten teilen",
            Font = Theme.CardTitle,
            ForeColor = Theme.Ink,
            AutoSize = true,
            Location = new Point(16, 14),
            BackColor = Color.Transparent
        };

        clipboardDetail.Text = "Verbinde zuerst ein Gerät.";
        clipboardDetail.Font = Theme.BodySmall;
        clipboardDetail.ForeColor = Theme.Muted;
        clipboardDetail.AutoSize = false;
        clipboardDetail.AutoEllipsis = true;
        clipboardDetail.Location = new Point(16, 38);
        clipboardDetail.Size = new Size(DefaultCardWidth - 32, 30);
        clipboardDetail.BackColor = Color.Transparent;

        clipboardToggle.Text = "Sicheres Teilen";
        clipboardToggle.Size = new Size(150, 34);
        clipboardToggle.Location = new Point(16, 78);
        clipboardToggle.FillColor = Color.FromArgb(232, 238, 242);
        clipboardToggle.HoverColor = Color.FromArgb(219, 229, 235);
        clipboardToggle.PressedColor = Color.FromArgb(208, 219, 226);
        clipboardToggle.TextColor = Theme.Ink;
        clipboardToggle.HoverTextColor = Theme.Ink;
        clipboardToggle.Radius = 9;
        clipboardToggle.Font = Theme.Semibold;
        clipboardToggle.Enabled = false;
        clipboardToggle.Click += async (_, _) => await ToggleClipboardSharingAsync();

        clipboardSendButton.Text = "Noch nicht verfügbar";
        clipboardSendButton.Size = new Size(112, 34);
        clipboardSendButton.Location = new Point(176, 78);
        clipboardSendButton.FillColor = Theme.Green;
        clipboardSendButton.HoverColor = Theme.GreenHover;
        clipboardSendButton.PressedColor = Theme.GreenHover;
        clipboardSendButton.TextColor = Color.White;
        clipboardSendButton.Radius = 9;
        clipboardSendButton.Enabled = false;
        clipboardSendButton.Click += async (_, _) => await ShareClipboardAsync(force: true);

        card.Controls.Add(title);
        card.Controls.Add(clipboardDetail);
        card.Controls.Add(clipboardToggle);
        card.Controls.Add(clipboardSendButton);
        return card;
    }

    private static RoundedPanel CreateCard(int height) => new()
    {
        Height = height,
        Width = DefaultCardWidth,
        Radius = 14
    };

    private void WireEvents()
    {
        transport.StatusChanged += (_, message) => SetStatus(message);
        transport.DevicesChanged += (_, devices) => ShowDevices(devices);
        transport.MessageReceived += (_, message) => OnMessage(message);

        deviceList.ConnectRequested += async (_, device) => await ConnectAsync(device);
        peersCard.TrustToggled += (_, id) => TogglePeerTrust(id);
        peersCard.ClearRequested += (_, _) => ClearPeerHistory();
    }

    private async Task ScanAsync()
    {
        scanButton.Enabled = false;
        scanButton.Text = "Suche …";
        try
        {
            AddLog("Suche nach Ecosys-Geräten");
            await transport.ScanAsync();
        }
        catch (Exception ex)
        {
            SetStatus("Bluetooth-Suche fehlgeschlagen");
            AddLog($"Suche fehlgeschlagen: {ex.Message}");
            MessageBox.Show(this, ex.Message, "Ecosys Bluetooth",
                MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
        finally
        {
            scanButton.Enabled = true;
            scanButton.Text = "Suchen";
        }
    }

    private void ShowDevices(IReadOnlyList<BluetoothDeviceInfo> devices)
    {
        if (InvokeRequired)
        {
            BeginInvoke(() => ShowDevices(devices));
            return;
        }

        deviceList.EmptyTitle = devices.Count == 0
            ? "Keine Ecosys-Geräte gefunden"
            : "Noch nicht gesucht";
        deviceList.EmptyDetail = "Aktiviere Bluetooth auf dem anderen Gerät und öffne dort Ecosys.";
        deviceList.SetDevices(devices);
        content.Relayout();
        countLabel.Text = devices.Count == 0
            ? "Keine Ecosys-Geräte gefunden"
            : $"{devices.Count} Gerät{(devices.Count == 1 ? "" : "e")} gefunden";
    }

    private async Task ConnectAsync(BluetoothDeviceInfo device)
    {
        SetConnection(device.Name, "Verbindung wird aufgebaut …");
        try
        {
            AddLog($"Verbinde mit {device.Name}");
            await transport.ConnectAsync(device);
            SetConnection(device.Name, $"Bluetooth verbunden über {device.Detail} · Nutzdaten bis zum Live-Noise-Handshake und zur Frame-Integration gesperrt");
            AddLog($"Verbunden mit {device.Name}");
        }
        catch (Exception ex)
        {
            SetConnection(null, "Verbindung fehlgeschlagen");
            AddLog($"Verbindung fehlgeschlagen: {ex.Message}");
            MessageBox.Show(this, ex.Message, "Ecosys Bluetooth",
                MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }

    private async Task SendHelloAsync()
    {
        if (!transport.CanSendSecurePayload || noiseIdentity is null)
        {
            SetStatus(SecureSessionGate.BlockedReason);
            return;
        }

        using var prompt = new Form
        {
            Text = "Sichere Textnachricht",
            StartPosition = FormStartPosition.CenterParent,
            FormBorderStyle = FormBorderStyle.FixedDialog,
            MinimizeBox = false,
            MaximizeBox = false,
            ClientSize = new Size(420, 190)
        };
        var editor = new TextBox
        {
            Multiline = true,
            AcceptsReturn = true,
            ScrollBars = ScrollBars.Vertical,
            MaxLength = 16 * 1024,
            Location = new Point(14, 14),
            Size = new Size(392, 112),
            PlaceholderText = "Nachricht eingeben …"
        };
        var send = new Button { Text = "Verschlüsselt senden", DialogResult = DialogResult.OK, Location = new Point(250, 145), Size = new Size(156, 32) };
        var cancel = new Button { Text = "Abbrechen", DialogResult = DialogResult.Cancel, Location = new Point(150, 145), Size = new Size(90, 32) };
        prompt.Controls.AddRange([editor, cancel, send]);
        prompt.AcceptButton = send;
        prompt.CancelButton = cancel;
        if (prompt.ShowDialog(this) != DialogResult.OK) return;

        var body = editor.Text.Trim();
        if (string.IsNullOrEmpty(body)) return;
        var messageId = Guid.NewGuid().ToString("N");
        byte[]? envelope = null;
        try
        {
            envelope = NativeNoise.EncodeTextMessage(
                noiseIdentity.PublicKey, messageId, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), body);
            if (envelope.Length + 18 > transport.MaximumSecurePayloadBytes)
                throw new InvalidDataException("Die Nachricht überschreitet das sichere Nutzdatenlimit des aktuellen Bluetooth-Transports.");
            await transport.SendSecureTextAsync(envelope, messageId);
            AddLog("Sichere Nachricht gesendet · warte auf Zustellbestätigung");
            SetStatus("Textnachricht verschlüsselt gesendet");
        }
        catch (Exception ex)
        {
            AddLog($"Sicherer Versand fehlgeschlagen: {ex.Message}");
            SetStatus("Sicherer Versand fehlgeschlagen");
        }
        finally
        {
            if (envelope is not null) CryptographicOperations.ZeroMemory(envelope);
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
                noiseIdentity.PublicKey, receiptId, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), receivedId);
            await transport.SendSecurePayloadAsync(envelope);
        }
        catch (Exception ex)
        {
            AddLog($"Zustellbestätigung konnte nicht gesendet werden: {ex.Message}");
        }
        finally
        {
            if (envelope is not null) CryptographicOperations.ZeroMemory(envelope);
        }
    }

    private async Task DisconnectAsync()
    {
        try
        {
            await transport.DisconnectAsync();
            SetConnection(null, "Verbindung getrennt");
            AddLog("Verbindung getrennt");
        }
        catch (Exception ex)
        {
            AddLog($"Trennen fehlgeschlagen: {ex.Message}");
        }
    }

    private void OnMessage(string raw)
    {
        if (InvokeRequired)
        {
            BeginInvoke(() => OnMessage(raw));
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
            switch (kind)
            {
                case "hello":
                {
                    var name = payload.GetProperty("deviceName").GetString() ?? "Ecosys-Gerät";
                    var platform = payload.GetProperty("platform").GetString() ?? "unbekannte Plattform";
                    connectionTitle.Text = name;
                    connectionDetail.Text = $"{name} ({platform}) · Noise-authentifizierter Peer";
                    AddLog($"Sicheres Hello von {name} ({platform})");
                    SetStatus($"{name} ist sicher verbunden");
                    break;
                }
                case "text":
                {
                    AddLog($"Sichere Nachricht: {payload.GetProperty("text").GetString()}");
                    var receivedId = root.GetProperty("messageId").GetString();
                    if (!string.IsNullOrWhiteSpace(receivedId)) _ = SendDeliveryReceiptAsync(receivedId);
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
            }
        }
        catch (Exception ex) when (ex is JsonException or KeyNotFoundException or InvalidOperationException)
        {
            // Fail closed: never display or log an envelope that cannot be rendered safely.
            SetStatus("Authentifizierte Nachricht konnte nicht dargestellt werden.");
        }
    }

    private void SetStatus(string message)
    {
        if (InvokeRequired)
        {
            BeginInvoke(() => SetStatus(message));
            return;
        }

        statusLabel.Text = message;
        var connected = transport.IsConnected;
        statusDot.Fill = connected ? Theme.Green : Color.FromArgb(120, 138, 148);
        sendButton.Enabled = transport.CanSendSecurePayload;
        disconnectButton.Enabled = connected;
        UpdateClipboardUi();
    }

    private void SetConnection(string? deviceName, string detail)
    {
        if (InvokeRequired)
        {
            BeginInvoke(() => SetConnection(deviceName, detail));
            return;
        }

        var connected = transport.IsConnected;
        connectionTitle.Text = deviceName is null ? "Kein Gerät verbunden" : deviceName;
        connectionDetail.Text = detail;
        sendButton.Enabled = transport.CanSendSecurePayload;
        disconnectButton.Enabled = connected;
        statusDot.Fill = connected ? Theme.Green : Color.FromArgb(120, 138, 148);

        if (!connected)
        {
            RefreshPeers();
        }

        UpdateClipboardUi();
    }

    // ---------------------------------------------------------- clipboard

    private void UpdateClipboardUi()
    {
        var connected = transport.IsConnected;
        clipboardToggle.Text = "Sicheres Teilen (in Vorbereitung)";
        clipboardToggle.Enabled = false;
        clipboardSendButton.Enabled = false;
        clipboardDetail.Text = !connected
            ? "Verbinde zuerst ein Gerät."
            : transport.SecurityState == SecureSessionGate.SessionState.Authenticated
                ? SecureSessionGate.FramesNotReadyReason
                : SecureSessionGate.BlockedReason;
    }

    private Task ShareClipboardAsync(bool force = false)
    {
        if (force)
        {
            SetStatus(SecureSessionGate.BlockedReason);
            AddLog("Zwischenablage blockiert: kein authentifizierter Noise-XX-Kanal");
        }
        return Task.CompletedTask;
    }

    private Task ToggleClipboardSharingAsync()
    {
        SetStatus(SecureSessionGate.BlockedReason);
        AddLog("Zwischenablage kann erst nach sicherer Kopplung aktiviert werden");
        return Task.CompletedTask;
    }

    // ------------------------------------------------------- known peers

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
        peersCard.Refresh(peers.List, null);
        content.Relayout();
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
        UpdateClipboardUi();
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
        if (InvokeRequired)
        {
            BeginInvoke(RefreshActivity);
            return;
        }

        activityLabel.Text = activity.Count == 0
            ? "Noch keine Aktivität."
            : string.Join(Environment.NewLine, activity);
    }

    private static string Truncate(string value, int length) =>
        value.Length <= length ? value : value[..(length - 1)] + "…";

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

    private void LayoutChrome()
    {
        if (titleBar.Controls.Count < 3)
            return;

        // Window buttons were added in minimize, maximize, close order.
        var order = titleBar.Controls.OfType<RoundedButton>().ToList();
        var x = titleBar.ClientSize.Width - 12;
        for (var index = order.Count - 1; index >= 0; index--)
        {
            var button = order[index];
            x -= button.Width;
            button.Location = new Point(x, 8);
            x -= 4;
        }

        var ruleWidth = Math.Max(200, hero.ClientSize.Width - 52);
        statusRule.SetBounds(26, hero.ClientSize.Height - 58, ruleWidth, 1);
        statusDot.Location = new Point(28, hero.ClientSize.Height - 38);
        statusLabel.SetBounds(48, hero.ClientSize.Height - 46, Math.Max(120, ruleWidth - 30), 20);
    }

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
        const int WM_NCHITTEST = 0x0084;
        const int HTCLIENT = 1;

        base.WndProc(ref m);

        if (m.Msg != WM_NCHITTEST || (int)m.Result != HTCLIENT || WindowState != FormWindowState.Normal)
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
