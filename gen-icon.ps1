# gen-icon.ps1 - build a 256x256 PNG-based .ico for LABISTA WARP Auto-Rotate
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$size = 256
$bmp = New-Object System.Drawing.Bitmap $size, $size
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.Clear([System.Drawing.Color]::Transparent)

function New-RoundRect {
    param([single]$x, [single]$y, [single]$w, [single]$h, [single]$r)
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}

# background tile
$bgPath = New-RoundRect 8 8 240 240 48
$bgBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
    (New-Object System.Drawing.Point 0, 0), (New-Object System.Drawing.Point 256, 256),
    [System.Drawing.Color]::FromArgb(255, 13, 28, 44), [System.Drawing.Color]::FromArgb(255, 5, 10, 17))
$g.FillPath($bgBrush, $bgPath)

# outer border
$penEdge = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(255, 26, 52, 78)), 4
$g.DrawPath($penEdge, $bgPath)

# outer diamond
$c1 = New-Object System.Drawing.PointF 128, 38
$c2 = New-Object System.Drawing.PointF 218, 128
$c3 = New-Object System.Drawing.PointF 128, 218
$c4 = New-Object System.Drawing.PointF 38, 128
$penCyan = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(255, 69, 227, 255)), 11
$penCyan.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
$g.DrawPolygon($penCyan, @($c1, $c2, $c3, $c4))

# inner diamond
$i1 = New-Object System.Drawing.PointF 128, 76
$i2 = New-Object System.Drawing.PointF 180, 128
$i3 = New-Object System.Drawing.PointF 128, 180
$i4 = New-Object System.Drawing.PointF 76, 128
$penBlue = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(190, 42, 166, 255)), 4
$g.DrawPolygon($penBlue, @($i1, $i2, $i3, $i4))

# core dot
$dotBrush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 69, 227, 255))
$g.FillEllipse($dotBrush, 114, 114, 28, 28)

$g.Dispose()
$ms = New-Object System.IO.MemoryStream
$bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
$png = $ms.ToArray()
$bmp.Dispose()

# ICO container: ICONDIR + one ICONDIRENTRY (PNG payload) + PNG bytes
$out = New-Object System.IO.MemoryStream
$bw = New-Object System.IO.BinaryWriter $out
$bw.Write([uint16]0)       # reserved
$bw.Write([uint16]1)       # type icon
$bw.Write([uint16]1)       # count
$bw.Write([byte]0)         # width 256 encoded as 0
$bw.Write([byte]0)         # height 256 encoded as 0
$bw.Write([byte]0)         # palette
$bw.Write([byte]0)         # reserved
$bw.Write([uint16]1)       # planes
$bw.Write([uint16]32)      # bpp
$bw.Write([uint32]$png.Length)
$bw.Write([uint32]22)      # offset
$bw.Write($png)
$bw.Flush()
$dest = Join-Path $PSScriptRoot 'src\warp.ico'
[IO.File]::WriteAllBytes($dest, $out.ToArray())
Write-Output ("wrote {0} ({1} bytes)" -f $dest, (Get-Item $dest).Length)
