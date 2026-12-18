# Самогон: одноразовая загрузка redistributable-файлов из официального релиза AURA.
# Запускает пользователь сам. Без -Yes ничего не скачивается.
#   .\get-redist.ps1 -Yes [-Work D:\samogon-opt\redist-work] [-Out .\redist] [-Proxy http://host:port]
param(
    [switch]$Yes,
    [string]$Work = 'D:\samogon-opt\redist-work',
    [string]$Out = '.\redist',
    [string]$Proxy = '',
    # ожидаемый SHA-256 архива (hex); если задан, сверяется первым
    [string]$ExpectedSha256 = '',
    # скрытые тестовые параметры: взять готовые файлы вместо загрузки
    [string]$LocalZip = '',
    [string]$LocalSums = ''
)
$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

$repoName  = 'nogueiraaaabb/aura'
$tag       = 'v1.1.2'
$zipName   = 'AURA-v1.1.2-NVIDIA-windows.zip'
$sumsName  = 'SHA256SUMS.txt'
$base      = "https://github.com/$repoName/releases/download/$tag"
$zipUrl    = "$base/$zipName"
$sumsUrl   = "$base/$sumsName"
$keep      = 'fsr', 'D3D12', 'xess', 'dlss'
$test      = [bool]($LocalZip -or $LocalSums)

function Fail([string]$m) { Write-Host ('ОШИБКА: ' + $m) -ForegroundColor Red; exit 1 }

if (-not $test -and -not $Yes) {
    Write-Host 'Это скачает официальный релиз AURA и возьмёт из него только папки fsr, D3D12, xess, dlss.'
    Write-Host "  Откуда:  $zipUrl"
    Write-Host "  Сумма:   $sumsUrl"
    Write-Host '  Размер:  около 326 МБ'
    Write-Host "  Куда скачается: $Work"
    Write-Host "  Куда копируется: $Out"
    Write-Host 'Сеть не использовалась. Чтобы скачать, запустите с ключом -Yes.'
    exit 0
}
if ($test -and (-not $LocalZip -or -not $LocalSums)) { Fail 'для теста нужны оба параметра: -LocalZip и -LocalSums' }

New-Item -ItemType Directory -Force -Path $Work | Out-Null
$zipPath  = Join-Path $Work $zipName
$sumsPath = Join-Path $Work $sumsName

if ($test) {
    $zipPath = $LocalZip; $sumsPath = $LocalSums
    Write-Host 'Тестовый режим: загрузка пропущена.'
} else {
    $wr = @{ UseBasicParsing = $true }
    if ($Proxy) { $wr.Proxy = $Proxy }
    Write-Host "Скачиваю $sumsName ..."
    Invoke-WebRequest -Uri $sumsUrl -OutFile $sumsPath @wr
    Write-Host "Скачиваю $zipName (около 326 МБ), это может занять время ..."
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath @wr
}

# Проверка SHA-256
$actual = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLower()
if ($ExpectedSha256) {
    $e = $ExpectedSha256.Trim().ToLower()
    if ($e -notmatch '^[0-9a-f]{64}$') { Fail '-ExpectedSha256 должен быть 64 шестнадцатеричных символа' }
    if ($actual -ne $e) { Fail "SHA-256 не совпал с -ExpectedSha256: ожидалось $e, получено $actual. Архив не распаковывается." }
    Write-Host "SHA-256 совпал с -ExpectedSha256: $actual"
} else {
    Write-Host "SHA-256 архива: $actual"
    Write-Host 'Внимание: -ExpectedSha256 не задан. Сверка с SHA256SUMS.txt защищает только от повреждённой загрузки, но не от подмены релиза.' -ForegroundColor Yellow
}
$expected = $null
foreach ($line in Get-Content -LiteralPath $sumsPath) {
    if ($line -match '^\s*([0-9A-Fa-f]{64})\s+\*?(.+?)\s*$' -and (Split-Path -Leaf $Matches[2]) -ieq (Split-Path -Leaf $zipPath)) { $expected = $Matches[1].ToLower(); break }
}
if (-not $expected) { Fail "в $sumsName нет строки для $(Split-Path -Leaf $zipPath)" }
if ($actual -ne $expected) { Fail "SHA-256 не совпал с SHA256SUMS: ожидалось $expected, получено $actual. Архив не распаковывается." }
Write-Host 'SHA-256 совпал с SHA256SUMS.'

# Безопасная распаковка: только bin/{fsr,D3D12,xess,dlss}/..., запись по одному файлу
Add-Type -AssemblyName System.IO.Compression.FileSystem
$maxTotal = 1536MB; $maxFile = 500MB
$reserved = '^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])$'
function Test-UnsafeName([string]$n) {
    if ($n.Contains(':')) { return 'двоеточие (диск или альтернативный поток)' }
    $u = $n.Replace('\', '/')
    if ($u.StartsWith('/')) { return 'абсолютный путь' }
    foreach ($seg in $u.Split('/')) {
        if ($seg -eq '..') { return 'сегмент ..' }
        if ($seg -ne '' -and $seg -ne '.') {
            if ($seg -ne $seg.TrimEnd('.', ' ')) { return 'точка или пробел в конце имени' }
            if (($seg -split '\.')[0].TrimEnd(' ') -match $reserved) { return 'зарезервированное имя Windows' }
            if ($seg.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { return 'недопустимый символ' }
        }
    }
    return $null
}
$tmp = Join-Path $Work ('extract-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$tmpFull = [IO.Path]::GetFullPath($tmp).TrimEnd('\') + '\'
try {
$zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $entries = @($zip.Entries)
    foreach ($en in $entries) {
        $why = Test-UnsafeName $en.FullName
        if ($why) { Fail ("небезопасная запись в архиве '" + $en.FullName + "': $why. Архив отклонён, ничего не записано.") }
    }
    # общий верхний каталог (если весь архив лежит в одной папке, а не в bin)
    $tops = @($entries | ForEach-Object { ($_.FullName.Replace('\', '/').TrimStart('/') -split '/')[0] } | Sort-Object -Unique)
    $strip = ($tops.Count -eq 1 -and $tops[0] -ine 'bin' -and ($entries | Where-Object { $_.FullName.Replace('\', '/') -ne ($tops[0] + '/') -and $_.FullName.Replace('\', '/').Split('/').Count -lt 2 }).Count -eq 0)
    $total = [long]0; $n = 0; $skipped = 0
    foreach ($en in $entries) {
        $rel = $en.FullName.Replace('\', '/')
        if ($strip) { $rel = $rel.Substring($tops[0].Length).TrimStart('/') }
        if ($rel -eq '' -or $rel.EndsWith('/')) { continue }
        $okp = $false
        foreach ($k in 'bin/fsr/', 'bin/D3D12/', 'bin/xess/', 'bin/dlss/') { if ($rel.StartsWith($k, [StringComparison]::OrdinalIgnoreCase)) { $okp = $true } }
        if (-not $okp) { $skipped++; continue }
        if ($en.Length -gt $maxFile) { Fail "файл $rel больше 500 МБ" }
        $total += $en.Length
        if ($total -gt $maxTotal) { Fail 'распакованный объём больше 1,5 ГБ' }
        try {
        $dest = [IO.Path]::GetFullPath((Join-Path $tmp $rel.Replace('/', '\')))
        if (-not $dest.StartsWith($tmpFull, [StringComparison]::OrdinalIgnoreCase)) { Fail "путь $rel выходит за папку распаковки" }
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
        $in = $en.Open()
        try {
            $outS = [IO.File]::Open($dest, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
            try {
                $buf = New-Object byte[] 81920; $w = [long]0
                while (($r = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                    $w += $r
                    if ($w -gt $maxFile) { Fail "файл $rel больше 500 МБ при распаковке" }
                    $outS.Write($buf, 0, $r)
                }
            } finally { $outS.Dispose() }
        } finally { $in.Dispose() }
        } catch { Fail ("не удалось записать '$rel' из архива: " + $_.Exception.Message) }
        $n++
    }
    Write-Host "Распаковано файлов: $n, пропущено посторонних записей: $skipped."
} finally { $zip.Dispose() }

# bin может лежать в корне или внутри одной вложенной папки
$binDir = Get-ChildItem -LiteralPath $tmp -Recurse -Directory -Force | Where-Object { $_.Name -ieq 'bin' } | Sort-Object { $_.FullName.Length } | Select-Object -First 1
if (-not $binDir) { Fail 'в архиве нет папки bin' }

if ((Test-Path -LiteralPath $Out) -and ((Get-Item -LiteralPath $Out -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { Fail "Out является reparse point (ссылкой): $Out" }
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$copied = @(); $absent = @()
foreach ($n in $keep) {
    $src = Get-ChildItem -LiteralPath $binDir.FullName -Directory -Force | Where-Object { $_.Name -ieq $n } | Select-Object -First 1
    if (-not $src) { $absent += $n; continue }
    $dst = Join-Path $Out $n
    if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
    try { Copy-Item -LiteralPath $src.FullName -Destination $dst -Recurse -Force -ErrorAction Stop } catch { Fail ("не удалось скопировать '$n': " + $_.Exception.Message) }
    $cnt = (Get-ChildItem -LiteralPath $dst -Recurse -File -Force | Measure-Object).Count
    $copied += "$n ($cnt файлов)"
}
} finally {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host ('Скопировано в ' + (Resolve-Path -LiteralPath $Out).Path + ': ' + ($copied -join ', '))
if ($absent.Count) { Write-Host ('В архиве не нашлось: ' + ($absent -join ', ')) -ForegroundColor Yellow }
Write-Host 'aura.exe и скрипты из архива не копировались.'
exit 0
