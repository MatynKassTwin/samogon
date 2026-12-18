param(
    [Parameter(Mandatory=$true)][string]$OutDir,
    [switch]$Preview
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationCore, PresentationFramework, WindowsBase
$out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
[void][System.IO.Directory]::CreateDirectory($out)
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Still.xaml'))
$art = [Windows.Markup.XamlReader]::Parse($source)
if ($art -isnot [Windows.Media.DrawingImage] -or $art.Width -ne 256 -or $art.Height -ne 256) {
    throw 'Still.xaml must be a square DrawingImage with 256 design units.'
}
$art.Freeze()

function Get-SamogonIconFrame([int]$Size) {
    $visual = [Windows.Media.DrawingVisual]::new()
    $dc = $visual.RenderOpen()
    try { $dc.DrawImage($art, [Windows.Rect]::new(0,0,$Size,$Size)) }
    finally { $dc.Close() }
    $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new($Size,$Size,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($visual)
    $png = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $mem = [IO.MemoryStream]::new()
    try {
        $png.Save($mem)
        return ,$mem.ToArray()
    } finally { $mem.Dispose() }
}

$sizes = @(16,24,32,48,64,128,256)
$frames = @{}
$ico = [IO.MemoryStream]::new()
$writer = [IO.BinaryWriter]::new($ico)
try {
    $writer.Write([uint16]0)
    $writer.Write([uint16]1)
    $writer.Write([uint16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    foreach ($size in $sizes) {
        [byte[]]$frame = Get-SamogonIconFrame $size
        $frames[$size] = $frame
        if ($Preview) { [IO.File]::WriteAllBytes((Join-Path $out "Samogon-$size.png"), $frame) }
        # Width and height use 0 for 256. All payloads are complete RGBA PNGs.
        $writer.Write([byte]($size % 256))
        $writer.Write([byte]($size % 256))
        $writer.Write([uint16]0)
        $writer.Write([uint16]1)
        $writer.Write([uint16]32)
        $writer.Write([uint32]$frame.Length)
        $writer.Write([uint32]$offset)
        $offset += $frame.Length
    }
    foreach ($size in $sizes) { $writer.Write([byte[]]$frames[$size]) }
    $writer.Flush()
    if ($ico.Length -ne $offset) { throw 'Incorrect icon length.' }
    [IO.File]::WriteAllBytes((Join-Path $out 'Samogon.ico'), $ico.ToArray())
} finally {
    $writer.Dispose()
    $ico.Dispose()
}
