# Самогон: одноразовая загрузка redistributable-файлов из официального релиза AURA.
# Запускает пользователь сам. Без -Yes ничего не скачивается.
#   .\get-redist.ps1 -Yes [-Work D:\samogon-opt\redist-work] [-Out .\redist] [-Proxy http://host:port]
param(
    [switch]$Yes,
    [string]$Work = 'D:\samogon-opt\redist-work',
    [string]$Out = '.\redist',
    [string]$Proxy = '',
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
$expected = $null
foreach ($line in Get-Content -LiteralPath $sumsPath) {
    if ($line -match '^\s*([0-9A-Fa-f]{64})\s+\*?(.+?)\s*$' -and (Split-Path -Leaf $Matches[2]) -ieq (Split-Path -Leaf $zipPath)) { $expected = $Matches[1].ToLower(); break }
}
if (-not $expected) { Fail "в $sumsName нет строки для $(Split-Path -Leaf $zipPath)" }
$actual = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLower()
if ($actual -ne $expected) { Fail "SHA-256 не совпал: ожидалось $expected, получено $actual. Архив не распаковывается." }
Write-Host "SHA-256 совпал: $actual"

# Распаковка во временную папку (только Expand-Archive, ничего не запускается)
$tmp = Join-Path $Work ('extract-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
try {
Expand-Archive -LiteralPath $zipPath -DestinationPath $tmp -Force
$tmpFull = [IO.Path]::GetFullPath($tmp).TrimEnd('\') + '\'
$bad = @(Get-ChildItem -LiteralPath $tmp -Recurse -Force | Where-Object { -not $_.FullName.StartsWith($tmpFull, [StringComparison]::OrdinalIgnoreCase) })
if ($bad.Count -gt 0) { Fail 'в архиве есть пути за пределами папки распаковки' }

# bin может лежать в корне или внутри одной вложенной папки
$binDir = Get-ChildItem -LiteralPath $tmp -Recurse -Directory -Force | Where-Object { $_.Name -ieq 'bin' } | Sort-Object { $_.FullName.Length } | Select-Object -First 1
if (-not $binDir) { Fail 'в архиве нет папки bin' }

New-Item -ItemType Directory -Force -Path $Out | Out-Null
$copied = @(); $absent = @()
foreach ($n in $keep) {
    $src = Get-ChildItem -LiteralPath $binDir.FullName -Directory -Force | Where-Object { $_.Name -ieq $n } | Select-Object -First 1
    if (-not $src) { $absent += $n; continue }
    $dst = Join-Path $Out $n
    if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
    Copy-Item -LiteralPath $src.FullName -Destination $dst -Recurse -Force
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
