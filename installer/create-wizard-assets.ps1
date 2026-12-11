$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Drawing

$assetDir = Join-Path $PSScriptRoot "assets"
New-Item -ItemType Directory -Force -Path $assetDir | Out-Null
$logoPath = Join-Path $PSScriptRoot "..\windows\Ecosys.Windows\Assets\ecosys.png"
if (-not (Test-Path -LiteralPath $logoPath)) { throw "Ecosys logo not found: $logoPath" }

function New-Canvas {
    param([int]$Width, [int]$Height)
    $bitmap = [System.Drawing.Bitmap]::new($Width, $Height, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $graphics.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    return @{ Bitmap = $bitmap; Graphics = $graphics }
}

$canvas = New-Canvas -Width 164 -Height 314
$bitmap = $canvas.Bitmap; $g = $canvas.Graphics
$rect = [System.Drawing.Rectangle]::new(0, 0, 164, 314)
$gradient = [System.Drawing.Drawing2D.LinearGradientBrush]::new($rect, [System.Drawing.Color]::FromArgb(10,20,38), [System.Drawing.Color]::FromArgb(18,75,91), 35)
$g.FillRectangle($gradient, $rect); $gradient.Dispose()
$accent = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(34,211,190))
$g.FillRectangle($accent, 0, 0, 5, 314); $accent.Dispose()
$logo = [System.Drawing.Image]::FromFile($logoPath)
$g.DrawImage($logo, 38, 46, 88, 88); $logo.Dispose()
$white = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::White)
$muted = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(190,218,228))
$heading = [System.Drawing.Font]::new("Segoe UI Semibold", 17, [System.Drawing.FontStyle]::Bold)
$body = [System.Drawing.Font]::new("Segoe UI", 8.5, [System.Drawing.FontStyle]::Regular)
$small = [System.Drawing.Font]::new("Segoe UI", 7, [System.Drawing.FontStyle]::Regular)
$format = [System.Drawing.StringFormat]::new(); $format.Alignment = [System.Drawing.StringAlignment]::Center
$g.DrawString("ECOSYS", $heading, $white, [System.Drawing.RectangleF]::new(8,151,148,32), $format)
$g.DrawString(("YOUR DEVICES." + [Environment]::NewLine + "YOUR CONNECTION."), $body, $muted, [System.Drawing.RectangleF]::new(12,190,140,42), $format)
$g.DrawString("DIRECT  |  PRIVATE  |  SECURE", $small, $muted, [System.Drawing.RectangleF]::new(7,276,150,18), $format)
$bitmap.Save((Join-Path $assetDir "wizard-sidebar.bmp"), [System.Drawing.Imaging.ImageFormat]::Bmp)
$format.Dispose(); $heading.Dispose(); $body.Dispose(); $small.Dispose(); $white.Dispose(); $muted.Dispose(); $g.Dispose(); $bitmap.Dispose()

$smallCanvas = New-Canvas -Width 55 -Height 55
$smallBitmap = $smallCanvas.Bitmap; $smallGraphics = $smallCanvas.Graphics
$smallGraphics.Clear([System.Drawing.Color]::White)
$smallLogo = [System.Drawing.Image]::FromFile($logoPath)
$smallGraphics.DrawImage($smallLogo, 5, 5, 45, 45); $smallLogo.Dispose()
$smallBitmap.Save((Join-Path $assetDir "wizard-small.bmp"), [System.Drawing.Imaging.ImageFormat]::Bmp)
$smallGraphics.Dispose(); $smallBitmap.Dispose()
Write-Host "Generated branded Ecosys installer artwork in $assetDir"