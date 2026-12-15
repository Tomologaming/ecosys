$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Drawing

$assetDir = Join-Path $PSScriptRoot "assets"
New-Item -ItemType Directory -Force -Path $assetDir | Out-Null

# Prefer the current green Ecosys app icon; fall back to the packaged Windows icon.
$logoCandidates = @(
    (Join-Path $PSScriptRoot "..\icon\ecosys-appicon-1024.png"),
    (Join-Path $PSScriptRoot "..\windows\Ecosys.Windows\Assets\ecosys.png")
)
$logoPath = $logoCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $logoPath) { throw "Ecosys logo not found: $($logoCandidates -join ', ')" }

function New-Canvas {
    param([int]$Width, [int]$Height)
    $bitmap = [System.Drawing.Bitmap]::new($Width, $Height, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $graphics.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    return @{ Bitmap = $bitmap; Graphics = $graphics }
}

function Get-RoundedPath {
    param([float]$X, [float]$Y, [float]$Width, [float]$Height, [float]$Radius)
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $diameter = $Radius * 2
    $path.AddArc($X, $Y, $diameter, $diameter, 180, 90)
    $path.AddArc($X + $Width - $diameter, $Y, $diameter, $diameter, 270, 90)
    $path.AddArc($X + $Width - $diameter, $Y + $Height - $diameter, $diameter, $diameter, 0, 90)
    $path.AddArc($X, $Y + $Height - $diameter, $diameter, $diameter, 90, 90)
    $path.CloseFigure()
    return $path
}

$canvas = New-Canvas -Width 164 -Height 314
$bitmap = $canvas.Bitmap; $g = $canvas.Graphics
$rect = [System.Drawing.Rectangle]::new(0, 0, 164, 314)
$gradient = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
    $rect,
    [System.Drawing.Color]::FromArgb(7, 20, 15),
    [System.Drawing.Color]::FromArgb(26, 74, 54),
    35)
$g.FillRectangle($gradient, $rect); $gradient.Dispose()

# Soft liquid-glass light reflections.
$glowTop = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(38, 143, 227, 166))
$g.FillEllipse($glowTop, 86, -70, 170, 170); $glowTop.Dispose()
$glowBottom = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(30, 47, 174, 120))
$g.FillEllipse($glowBottom, -70, 210, 190, 190); $glowBottom.Dispose()

$accent = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(143, 227, 166))
$g.FillRectangle($accent, 0, 0, 4, 314); $accent.Dispose()

# Rounded app mark.
$logo = [System.Drawing.Image]::FromFile($logoPath)
$logoRect = Get-RoundedPath -X 38 -Y 42 -Width 88 -Height 88 -Radius 22
$g.SetClip($logoRect)
$g.DrawImage($logo, 38, 42, 88, 88)
$g.ResetClip()
$logoRect.Dispose()
$logo.Dispose()

$glassPen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(64, 255, 255, 255), 1)
$glassPath = Get-RoundedPath -X 38.5 -Y 42.5 -Width 87 -Height 87 -Radius 22
$g.DrawPath($glassPen, $glassPath)
$glassPath.Dispose(); $glassPen.Dispose()

$white = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(234, 246, 239))
$muted = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(169, 191, 180))
$accentText = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(143, 227, 166))
$heading = [System.Drawing.Font]::new("Segoe UI Semibold", 17, [System.Drawing.FontStyle]::Bold)
$body = [System.Drawing.Font]::new("Segoe UI", 8.5, [System.Drawing.FontStyle]::Regular)
$small = [System.Drawing.Font]::new("Segoe UI Semibold", 6.8, [System.Drawing.FontStyle]::Bold)
$format = [System.Drawing.StringFormat]::new(); $format.Alignment = [System.Drawing.StringAlignment]::Center
$g.DrawString("Ecosys", $heading, $white, [System.Drawing.RectangleF]::new(8, 148, 148, 32), $format)
$g.DrawString(("DEINE GERÄTE." + [Environment]::NewLine + "EINE VERBINDUNG."), $body, $muted, [System.Drawing.RectangleF]::new(10, 188, 144, 42), $format)
$g.DrawString("PRIVAT  |  DIREKT  |  SICHER", $small, $accentText, [System.Drawing.RectangleF]::new(7, 276, 150, 18), $format)
$bitmap.Save((Join-Path $assetDir "wizard-sidebar.bmp"), [System.Drawing.Imaging.ImageFormat]::Bmp)
$format.Dispose(); $heading.Dispose(); $body.Dispose(); $small.Dispose()
$white.Dispose(); $muted.Dispose(); $accentText.Dispose(); $g.Dispose(); $bitmap.Dispose()

$smallCanvas = New-Canvas -Width 55 -Height 55
$smallBitmap = $smallCanvas.Bitmap; $smallGraphics = $smallCanvas.Graphics
$smallGraphics.Clear([System.Drawing.Color]::FromArgb(7, 20, 15))
$smallLogo = [System.Drawing.Image]::FromFile($logoPath)
$smallRect = Get-RoundedPath -X 4 -Y 4 -Width 47 -Height 47 -Radius 12
$smallGraphics.SetClip($smallRect)
$smallGraphics.DrawImage($smallLogo, 4, 4, 47, 47)
$smallGraphics.ResetClip()
$smallRect.Dispose(); $smallLogo.Dispose()
$smallBitmap.Save((Join-Path $assetDir "wizard-small.bmp"), [System.Drawing.Imaging.ImageFormat]::Bmp)
$smallGraphics.Dispose(); $smallBitmap.Dispose()
Write-Host "Generated branded Ecosys installer artwork in $assetDir"
