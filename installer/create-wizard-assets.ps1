$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Drawing

$assetDir = Join-Path $PSScriptRoot "assets"
New-Item -ItemType Directory -Force -Path $assetDir | Out-Null
$logoPath = Join-Path $PSScriptRoot "..\windows\Ecosys.Windows\Assets\ecosys.png"
if (-not (Test-Path -LiteralPath $logoPath)) { throw "Ecosys logo not found: $logoPath" }

# Inno Setup 7 scales the background to the wizard client area. The artwork is
# rendered at 150% of the 1192x864 design surface so high-DPI screens stay sharp.
$W = 1788
$H = 1296

$ink = [System.Drawing.Color]::FromArgb(241, 250, 246)
$muted = [System.Drawing.Color]::FromArgb(177, 203, 192)
$faint = [System.Drawing.Color]::FromArgb(139, 169, 157)
$accent = [System.Drawing.Color]::FromArgb(182, 255, 122)
$accentSoft = [System.Drawing.Color]::FromArgb(27, 72, 54)

function New-RoundedPath {
    param([single]$X, [single]$Y, [single]$Width, [single]$Height, [single]$Radius)
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $diameter = [single]($Radius * 2)
    $path.AddArc($X, $Y, $diameter, $diameter, 180, 90)
    $path.AddArc($X + $Width - $diameter, $Y, $diameter, $diameter, 270, 90)
    $path.AddArc($X + $Width - $diameter, $Y + $Height - $diameter, $diameter, $diameter, 0, 90)
    $path.AddArc($X, $Y + $Height - $diameter, $diameter, $diameter, 90, 90)
    $path.CloseFigure()
    return $path
}

function Add-RoundedFill {
    param(
        [System.Drawing.Graphics]$Graphics,
        [System.Drawing.Brush]$Brush,
        [single]$X, [single]$Y, [single]$Width, [single]$Height, [single]$Radius)
    $path = New-RoundedPath $X $Y $Width $Height $Radius
    $Graphics.FillPath($Brush, $path)
    $path.Dispose()
}

function Add-RoundedStroke {
    param(
        [System.Drawing.Graphics]$Graphics,
        [single]$X, [single]$Y, [single]$Width, [single]$Height, [single]$Radius,
        [System.Drawing.Color]$Color, [single]$StrokeWidth = 1)
    $path = New-RoundedPath $X $Y $Width $Height $Radius
    $pen = [System.Drawing.Pen]::new($Color, $StrokeWidth)
    $Graphics.DrawPath($pen, $path)
    $pen.Dispose()
    $path.Dispose()
}

function Add-GlassCard {
    param(
        [System.Drawing.Graphics]$Graphics,
        [single]$X, [single]$Y, [single]$Width, [single]$Height, [single]$Radius,
        [int]$Alpha = 150)
    $path = New-RoundedPath $X $Y $Width $Height $Radius
    $rect = [System.Drawing.RectangleF]::new($X, $Y, $Width, $Height)
    $brush = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
        $rect,
        [System.Drawing.Color]::FromArgb($Alpha, 12, 38, 30),
        [System.Drawing.Color]::FromArgb([int]($Alpha * 0.55), 5, 20, 15),
        90)
    $Graphics.FillPath($brush, $path)
    $brush.Dispose()

    $border = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(48, 182, 255, 122), [single]1.5)
    $Graphics.DrawPath($border, $path)
    $border.Dispose()

    $highlight = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(58, 255, 255, 255), [single]1)
    $Graphics.DrawLine($highlight, $X + $Radius, $Y + 1, $X + $Width - $Radius, $Y + 1)
    $highlight.Dispose()
    $path.Dispose()
}

function Add-Glow {
    param(
        [System.Drawing.Graphics]$Graphics,
        [single]$X, [single]$Y, [single]$Radius,
        [System.Drawing.Color]$Color)
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $path.AddEllipse($X - $Radius, $Y - $Radius, $Radius * 2, $Radius * 2)
    $brush = [System.Drawing.Drawing2D.PathGradientBrush]::new($path)
    $brush.CenterColor = $Color
    $brush.SurroundColors = [System.Drawing.Color[]]@(
        [System.Drawing.Color]::FromArgb(0, $Color.R, $Color.G, $Color.B))
    $Graphics.FillPath($brush, $path)
    $brush.Dispose()
    $path.Dispose()
}

function Add-Grid {
    param([System.Drawing.Graphics]$Graphics)
    $pen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(7, 182, 255, 122), [single]1)
    for ($x = 0; $x -le $W; $x += 64) {
        $Graphics.DrawLine($pen, $x, 0, $x, $H)
    }
    for ($y = 0; $y -le $H; $y += 64) {
        $Graphics.DrawLine($pen, 0, $y, $W, $y)
    }
    $pen.Dispose()
}

function Add-LeftPanel {
    param([System.Drawing.Graphics]$Graphics)
    $rect = [System.Drawing.RectangleF]::new(0, 0, 980, $H)
    $brush = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
        $rect,
        [System.Drawing.Color]::FromArgb(178, 4, 18, 13),
        [System.Drawing.Color]::FromArgb(0, 4, 18, 13),
        0)
    $Graphics.FillRectangle($brush, $rect)
    $brush.Dispose()
    Add-Line $Graphics 80 140 80 1120 ([System.Drawing.Color]::FromArgb(45, 182, 255, 122)) 2
}

function Add-Text {
    param(
        [System.Drawing.Graphics]$Graphics,
        [string]$Text,
        [single]$X, [single]$Y, [single]$Size,
        [System.Drawing.Color]$Color,
        [System.Drawing.FontStyle]$Style = [System.Drawing.FontStyle]::Regular)
    $font = [System.Drawing.Font]::new("Segoe UI", $Size, $Style, [System.Drawing.GraphicsUnit]::Pixel)
    $brush = [System.Drawing.SolidBrush]::new($Color)
    $Graphics.DrawString($Text, $font, $brush, $X, $Y)
    $brush.Dispose()
    $font.Dispose()
}

function Add-Line {
    param(
        [System.Drawing.Graphics]$Graphics,
        [single]$X1, [single]$Y1, [single]$X2, [single]$Y2,
        [System.Drawing.Color]$Color, [single]$Width = 1)
    $pen = [System.Drawing.Pen]::new($Color, $Width)
    $Graphics.DrawLine($pen, $X1, $Y1, $X2, $Y2)
    $pen.Dispose()
}

function Add-Logo {
    param([System.Drawing.Graphics]$Graphics, [single]$X, [single]$Y, [single]$Size)
    $logo = [System.Drawing.Image]::FromFile($logoPath)
    $Graphics.DrawImage($logo, $X, $Y, $Size, $Size)
    $logo.Dispose()
}

function Add-DeviceArt {
    param([System.Drawing.Graphics]$Graphics, [single]$X, [single]$Y, [single]$Scale)

    $glass = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(112, 10, 34, 27))
    $screen = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(165, 4, 18, 13))
    $border = [System.Drawing.Color]::FromArgb(132, 182, 255, 122)
    $softBorder = [System.Drawing.Color]::FromArgb(92, 177, 203, 192)
    $uiLine = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(90, 182, 255, 122))

    # Soft halo behind the device group.
    Add-Glow $Graphics ($X + 210 * $Scale) ($Y + 230 * $Scale) (300 * $Scale) ([System.Drawing.Color]::FromArgb(22, 182, 255, 122))
    $ring = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(28, 182, 255, 122), [single](1.5 * $Scale))
    $Graphics.DrawEllipse($ring, $X - 40 * $Scale, $Y - 20 * $Scale, 520 * $Scale, 520 * $Scale)
    $ring.Dispose()

    # Phone
    $px = $X
    $py = $Y + 80 * $Scale
    $pw = 120 * $Scale
    $ph = 220 * $Scale
    Add-RoundedFill $Graphics $glass $px $py $pw $ph (24 * $Scale)
    Add-RoundedStroke $Graphics $px $py $pw $ph (24 * $Scale) $border (1.5 * $Scale)
    Add-RoundedFill $Graphics $screen ($px + 10 * $Scale) ($py + 22 * $Scale) ($pw - 20 * $Scale) ($ph - 44 * $Scale) (16 * $Scale)
    Add-RoundedFill $Graphics $glass ($px + 48 * $Scale) ($py + 9 * $Scale) (24 * $Scale) (4 * $Scale) (2 * $Scale)
    Add-RoundedFill $Graphics $uiLine ($px + 26 * $Scale) ($py + 62 * $Scale) (66 * $Scale) (5 * $Scale) (2 * $Scale)
    Add-RoundedFill $Graphics $uiLine ($px + 26 * $Scale) ($py + 78 * $Scale) (48 * $Scale) (5 * $Scale) (2 * $Scale)
    Add-RoundedFill $Graphics $uiLine ($px + 26 * $Scale) ($py + 94 * $Scale) (56 * $Scale) (5 * $Scale) (2 * $Scale)

    # Tablet
    $tx = $X + 150 * $Scale
    $ty = $Y + 20 * $Scale
    $tw = 220 * $Scale
    $th = 160 * $Scale
    Add-RoundedFill $Graphics $glass $tx $ty $tw $th (18 * $Scale)
    Add-RoundedStroke $Graphics $tx $ty $tw $th (18 * $Scale) $softBorder (1.5 * $Scale)
    Add-RoundedFill $Graphics $screen ($tx + 12 * $Scale) ($ty + 12 * $Scale) ($tw - 24 * $Scale) ($th - 24 * $Scale) (10 * $Scale)
    Add-RoundedFill $Graphics $uiLine ($tx + 28 * $Scale) ($ty + 40 * $Scale) (120 * $Scale) (6 * $Scale) (3 * $Scale)
    Add-RoundedFill $Graphics $uiLine ($tx + 28 * $Scale) ($ty + 58 * $Scale) (86 * $Scale) (6 * $Scale) (3 * $Scale)
    Add-RoundedFill $Graphics $uiLine ($tx + 28 * $Scale) ($ty + 76 * $Scale) (104 * $Scale) (6 * $Scale) (3 * $Scale)

    # Laptop
    $lx = $X + 120 * $Scale
    $ly = $Y + 250 * $Scale
    $lw = 300 * $Scale
    $lh = 180 * $Scale
    Add-RoundedFill $Graphics $glass $lx $ly $lw $lh (14 * $Scale)
    Add-RoundedStroke $Graphics $lx $ly $lw $lh (14 * $Scale) $softBorder (1.5 * $Scale)
    Add-RoundedFill $Graphics $screen ($lx + 12 * $Scale) ($ly + 12 * $Scale) ($lw - 24 * $Scale) ($lh - 38 * $Scale) (8 * $Scale)
    Add-RoundedFill $Graphics $uiLine ($lx + 30 * $Scale) ($ly + 42 * $Scale) (150 * $Scale) (7 * $Scale) (3 * $Scale)
    Add-RoundedFill $Graphics $uiLine ($lx + 30 * $Scale) ($ly + 62 * $Scale) (110 * $Scale) (7 * $Scale) (3 * $Scale)
    Add-RoundedFill $Graphics $uiLine ($lx + 30 * $Scale) ($ly + 82 * $Scale) (132 * $Scale) (7 * $Scale) (3 * $Scale)
    Add-RoundedFill $Graphics $glass ($lx - 24 * $Scale) ($ly + $lh - 16 * $Scale) ($lw + 48 * $Scale) (12 * $Scale) (6 * $Scale)

    # Sync arcs and connection points
    $arcPen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(190, 182, 255, 122), [single](2.2 * $Scale))
    $arcPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $arcPen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $Graphics.DrawArc($arcPen, $X + 20 * $Scale, $Y + 40 * $Scale, 360 * $Scale, 360 * $Scale, 198, 74)
    $Graphics.DrawArc($arcPen, $X + 20 * $Scale, $Y + 40 * $Scale, 360 * $Scale, 360 * $Scale, 18, 74)
    $Graphics.DrawArc($arcPen, $X + 20 * $Scale, $Y + 40 * $Scale, 360 * $Scale, 360 * $Scale, 108, 54)
    $arcPen.Dispose()

    $dot = [System.Drawing.SolidBrush]::new($accent)
    $Graphics.FillEllipse($dot, $X + 38 * $Scale, $Y + 178 * $Scale, 8 * $Scale, 8 * $Scale)
    $Graphics.FillEllipse($dot, $X + 354 * $Scale, $Y + 178 * $Scale, 8 * $Scale, 8 * $Scale)
    $Graphics.FillEllipse($dot, $X + 196 * $Scale, $Y + 34 * $Scale, 8 * $Scale, 8 * $Scale)
    $dot.Dispose()

    $glass.Dispose()
    $screen.Dispose()
    $uiLine.Dispose()
}

function Add-Vignette {
    param([System.Drawing.Graphics]$Graphics)
    $rect = [System.Drawing.Rectangle]::new(0, 0, $W, $H)
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $path.AddRectangle($rect)
    $brush = [System.Drawing.Drawing2D.PathGradientBrush]::new($path)
    $brush.CenterColor = [System.Drawing.Color]::FromArgb(0, 0, 0, 0)
    $brush.SurroundColors = [System.Drawing.Color[]]@([System.Drawing.Color]::FromArgb(135, 0, 0, 0))
    $Graphics.FillRectangle($brush, $rect)
    $brush.Dispose()
    $path.Dispose()
}

function New-Background {
    param([string]$FileName, [scriptblock]$Content)

    $bitmap = [System.Drawing.Bitmap]::new($W, $H, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $graphics.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit

    $rect = [System.Drawing.Rectangle]::new(0, 0, $W, $H)
    $background = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
        $rect,
        [System.Drawing.Color]::FromArgb(255, 4, 18, 13),
        [System.Drawing.Color]::FromArgb(255, 10, 42, 32),
        35)
    $graphics.FillRectangle($background, $rect)
    $background.Dispose()

    Add-Grid $graphics
    Add-Glow $graphics 1450 260 520 ([System.Drawing.Color]::FromArgb(34, 182, 255, 122))
    Add-Glow $graphics 1180 1040 620 ([System.Drawing.Color]::FromArgb(24, 38, 170, 132))
    Add-Glow $graphics 260 980 420 ([System.Drawing.Color]::FromArgb(18, 182, 255, 122))

    & $Content $graphics
    Add-Vignette $graphics

    $bitmap.Save((Join-Path $assetDir $FileName), [System.Drawing.Imaging.ImageFormat]::Png)
    $graphics.Dispose()
    $bitmap.Dispose()
}

New-Background "wizard-welcome.png" {
    param($g)
    Add-LeftPanel $g
    Add-Logo $g 160 200 112
    Add-Text $g "ECOSYS" 296 218 42 $ink ([System.Drawing.FontStyle]::Bold)
    Add-Text $g "SECURE DEVICE SYNC" 298 270 15 $muted
    Add-Text $g "PRIVATE." 160 400 54 $ink ([System.Drawing.FontStyle]::Bold)
    Add-Text $g "DIRECT." 160 464 54 $ink ([System.Drawing.FontStyle]::Bold)
    Add-Text $g "SECURE." 160 528 54 $accent ([System.Drawing.FontStyle]::Bold)
    Add-Line $g 160 640 280 640 ([System.Drawing.Color]::FromArgb(120, 182, 255, 122)) 3
    Add-Text $g "YOUR DEVICES. YOUR CONNECTION." 160 670 18 $muted
    Add-Text $g "PRIVATE  ·  DIRECT  ·  SECURE" 160 1120 14 $faint
    Add-DeviceArt $g 1050 260 1.6
}

New-Background "wizard-options.png" {
    param($g)
    Add-LeftPanel $g
    Add-GlassCard $g 50 80 820 420 32 135
    Add-Text $g "PRIVATE  ·  DIRECT  ·  SECURE" 120 1120 14 $faint
    Add-DeviceArt $g 1050 260 1.35
}

New-Background "wizard-install.png" {
    param($g)
    Add-LeftPanel $g
    Add-GlassCard $g 50 80 820 420 32 135
    Add-Text $g "PRIVATE  ·  DIRECT  ·  SECURE" 120 1120 14 $faint
    Add-DeviceArt $g 1050 300 1.4
}

New-Background "wizard-finish.png" {
    param($g)
    Add-LeftPanel $g
    Add-Logo $g 160 200 112
    Add-Text $g "ECOSYS" 296 218 42 $ink ([System.Drawing.FontStyle]::Bold)
    Add-Text $g "SECURE DEVICE SYNC" 298 270 15 $muted
    Add-Text $g "READY." 160 400 54 $ink ([System.Drawing.FontStyle]::Bold)
    Add-Text $g "TO CONNECT." 160 464 54 $accent ([System.Drawing.FontStyle]::Bold)
    Add-Line $g 160 566 280 566 ([System.Drawing.Color]::FromArgb(120, 182, 255, 122)) 3
    Add-Text $g "YOUR DEVICES. YOUR CONNECTION." 160 596 18 $muted
    Add-Text $g "PRIVATE  ·  DIRECT  ·  SECURE" 160 1120 14 $faint
    Add-DeviceArt $g 1050 260 1.6

    $checkRing = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(120, 182, 255, 122), [single]2)
    $g.DrawEllipse($checkRing, 1470, 640, 110, 110)
    $checkRing.Dispose()
    $checkPen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(220, 182, 255, 122), [single]5)
    $checkPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $checkPen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $g.DrawLines($checkPen, [System.Drawing.PointF[]]@(
        [System.Drawing.PointF]::new(1494, 696),
        [System.Drawing.PointF]::new(1516, 718),
        [System.Drawing.PointF]::new(1558, 670)))
    $checkPen.Dispose()
}

# Small header mark for inner pages. PNG keeps the rounded logo transparent.
$smallBitmap = [System.Drawing.Bitmap]::new(110, 110, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$smallGraphics = [System.Drawing.Graphics]::FromImage($smallBitmap)
$smallGraphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$smallGraphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
$smallGraphics.Clear([System.Drawing.Color]::Transparent)
Add-Glow $smallGraphics 55 55 52 ([System.Drawing.Color]::FromArgb(55, 182, 255, 122))
Add-Logo $smallGraphics 8 8 94
$smallBitmap.Save((Join-Path $assetDir "wizard-small.png"), [System.Drawing.Imaging.ImageFormat]::Png)
$smallGraphics.Dispose()
$smallBitmap.Dispose()

Write-Host "Generated branded Ecosys installer artwork in $assetDir"
