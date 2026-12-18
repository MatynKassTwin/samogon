# Самогон: сборка готового пакета AURA из репозитория и собранного exe.
# Пример: .\make-package.ps1 -Exe D:\builds\aura.exe -Out D:\pkg -Redist D:\redist -ChanceScaleModel D:\m\chancescale_fast.csfr
# Проверка без записи: добавьте -WhatIf
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Redist = '',
    [string]$ChanceScaleModel = '',
    [string]$Cache = '',
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
# относительные пути -> абсолютные (по каталогу PowerShell, а не процесса .NET)
function Abs([string]$p) { if ($p) { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p) } else { $p } }
$Exe = Abs $Exe; $Out = Abs $Out; $Redist = Abs $Redist; $ChanceScaleModel = Abs $ChanceScaleModel; $Cache = Abs $Cache
$repo   = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$distro = Join-Path $repo 'distro\AURA'
$dry    = [bool]$WhatIfPreference

function Fail([string]$m) { Write-Host ('ОШИБКА: ' + $m) -ForegroundColor Red; exit 1 }
function Fmt([long]$b) { if ($b -ge 1MB) { '{0:N1} МБ' -f ($b / 1MB) } elseif ($b -ge 1KB) { '{0:N1} КБ' -f ($b / 1KB) } else { "$b Б" } }
function Test-Reparse([string]$p) { $i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue; [bool]($i -and ($i.Attributes -band [IO.FileAttributes]::ReparsePoint)) }
# копирование дерева без reparse points (символических ссылок и junction); возвращает число пропущенных
function Copy-Tree([string]$src, [string]$dst) {
    $skipped = 0
    New-Item -ItemType Directory -Force -Path $dst | Out-Null
    foreach ($i in Get-ChildItem -LiteralPath $src -Force) {
        if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { Write-Host "  пропущена ссылка (reparse point): $($i.FullName)" -ForegroundColor Yellow; $skipped++; continue }
        $t = Join-Path $dst $i.Name
        if ($i.PSIsContainer) { $skipped += Copy-Tree $i.FullName $t } else { Copy-Item -LiteralPath $i.FullName -Destination $t -Force }
    }
    return $skipped
}
function DirBytes([string]$p) { $m = Get-ChildItem -LiteralPath $p -Recurse -File -Force | Measure-Object Length -Sum; [long]$m.Sum }

# Проверка exe: 64-битный PE32+, не установщик
function Test-Exe([string]$p) {
    $fi = Get-Item -LiteralPath $p
    if ($fi.Length -lt 1MB) { return 'файл слишком мал для игрового exe (меньше 1 МБ)' }
    $b = [IO.File]::ReadAllBytes($p)
    if ($b.Length -lt 0x100 -or $b[0] -ne 0x4D -or $b[1] -ne 0x5A) { return 'это не исполняемый файл Windows (нет сигнатуры MZ)' }
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    if ($pe -le 0 -or $pe + 26 -gt $b.Length) { return 'повреждён заголовок PE' }
    if ($b[$pe] -ne 0x50 -or $b[$pe + 1] -ne 0x45 -or $b[$pe + 2] -ne 0 -or $b[$pe + 3] -ne 0) { return 'нет сигнатуры PE' }
    $machine = [BitConverter]::ToUInt16($b, $pe + 4)
    $magic   = [BitConverter]::ToUInt16($b, $pe + 24)
    if ($machine -ne 0x8664 -or $magic -ne 0x20B) { return ('exe не 64-битный (PE32+, x64): machine=0x{0:X}, magic=0x{1:X}' -f $machine, $magic) }
    $txt = [Text.Encoding]::GetEncoding(28591).GetString($b)
    foreach ($sig in 'Nullsoft Install System', 'Inno Setup Setup Data', 'WixBundle', 'This installation was built with Inno Setup') {
        if ($txt.Contains($sig)) { return "это установщик ($sig), а не сам aura.exe" }
    }
    return $null
}

if (-not (Test-Path -LiteralPath $distro)) { Fail "не найден $distro" }
if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { Fail "exe не найден: $Exe" }
$err = Test-Exe $Exe
if ($err) { Fail $err }
$Exe = [IO.Path]::GetFullPath($Exe)
if ($Redist -and -not (Test-Path -LiteralPath $Redist -PathType Container)) { Fail "папка Redist не найдена: $Redist" }
if ($ChanceScaleModel -and -not (Test-Path -LiteralPath $ChanceScaleModel -PathType Leaf)) { Fail "файл модели не найден: $ChanceScaleModel" }
if ($Cache -and -not (Test-Path -LiteralPath $Cache -PathType Container)) { Fail "папка кэша не найдена: $Cache" }

if (Test-Path -LiteralPath $Out) {
    $existing = @(Get-ChildItem -LiteralPath $Out -Force)
    if ($existing.Count -gt 0 -and -not $Force) { Fail "папка Out не пуста: $Out. Добавьте -Force, чтобы заменить пакет AURA внутри неё." }
}
$pkg = Join-Path $Out 'AURA'
$bin = Join-Path $pkg 'bin'

Write-Host "Пакет: $pkg"
if ($dry) { Write-Host 'Режим -WhatIf: ничего не записывается, только проверки.' -ForegroundColor Yellow }

if (-not $dry) {
    if ((Test-Path -LiteralPath $pkg) -and -not (Test-Path -LiteralPath (Join-Path $pkg 'BUILD.txt'))) {
        Fail "в $pkg нет BUILD.txt: это не пакет Самогона, удалять не буду. Укажите другой -Out."
    }
    if ((Test-Path -LiteralPath $pkg) -and ((Test-Reparse $pkg) -or (Test-Reparse $Out))) { Fail "$pkg или её родитель является reparse point (ссылкой): удалять не буду." }
    if (Test-Path -LiteralPath $pkg) { Remove-Item -LiteralPath $pkg -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $pkg | Out-Null
    Get-ChildItem -LiteralPath $distro -Force | Copy-Item -Destination $pkg -Recurse -Force
    New-Item -ItemType Directory -Force -Path $bin | Out-Null
    Copy-Item -LiteralPath $Exe -Destination (Join-Path $bin 'aura.exe') -Force
} else {
    Write-Host "  скопировал бы distro\AURA и $Exe -> bin\aura.exe"
}

# Redist: только эти четыре папки
$redistNames = [ordered]@{
    fsr    = 'масштабирование картинки FSR недоступно (в лаунчере пропадёт этот вариант апскейлера)'
    D3D12  = 'нет Agility SDK: возможны сбои или потеря скорости там, где нужны буферные представления (buffer views) нового D3D12'
    xess   = 'апскейлер Intel XeSS недоступен'
    dlss   = 'апскейлер DLSS недоступен (на видеокартах GTX 16xx он всё равно не работает, нужен RTX)'
}
$present = @(); $missing = @(); $script:linksSkipped = 0
if ($Redist -and (Test-Reparse $Redist)) { Fail "Redist является reparse point (ссылкой): $Redist. Укажите настоящую папку." }
if ($Cache -and (Test-Reparse $Cache)) { Fail "Cache является reparse point (ссылкой): $Cache. Укажите настоящую папку." }
foreach ($n in $redistNames.Keys) {
    $src = $null
    if ($Redist) {
        $src = Get-ChildItem -LiteralPath $Redist -Directory -Force | Where-Object { $_.Name -ieq $n } | Select-Object -First 1
    }
    if ($src -and (Test-Reparse $src.FullName)) { Write-Host "  пропущена ссылка (reparse point): $($src.FullName)" -ForegroundColor Yellow; $script:linksSkipped++; $src = $null }
    if ($src) {
        $present += $n
        if (-not $dry) { $script:linksSkipped += Copy-Tree $src.FullName (Join-Path $bin $n) }
        else { Write-Host "  скопировал бы Redist\$($src.Name) -> bin\$n" }
    } else { $missing += $n }
}

$modelNote = 'нет'
if ($ChanceScaleModel) {
    $modelNote = (Split-Path -Leaf $ChanceScaleModel) + ' (' + (Fmt (Get-Item -LiteralPath $ChanceScaleModel).Length) + ')'
    if (-not $dry) {
        $cs = Join-Path $bin 'chancescale'
        New-Item -ItemType Directory -Force -Path $cs | Out-Null
        Copy-Item -LiteralPath $ChanceScaleModel -Destination $cs -Force
    } else { Write-Host '  скопировал бы модель в bin\chancescale' }
}
$cacheNote = 'нет'
if ($Cache) {
    $cacheNote = 'засеян из кэша (' + (Split-Path -Leaf $Cache) + ')'
    if (-not $dry) {
        $cd = Join-Path $pkg 'cache'
        New-Item -ItemType Directory -Force -Path $cd | Out-Null
        $script:linksSkipped += Copy-Tree $Cache $cd
    } else { Write-Host '  скопировал бы кэш в cache' }
}

# BUILD.txt
$commit = 'неизвестен'
try { $c = (& git -C $repo rev-parse HEAD 2>$null); if ($LASTEXITCODE -eq 0 -and $c) { $commit = $c.Trim() } } catch {}
$fs = [IO.File]::OpenRead($Exe); try { $sha = ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($fs)) -replace '-','').ToLower() } finally { $fs.Dispose() }
$exeSize = (Get-Item -LiteralPath $Exe).Length
$L = New-Object Collections.Generic.List[string]
$L.Add('Самогон: пакет AURA')
$L.Add('Собран: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
$L.Add('Коммит репозитория (скрипты и данные пакета): ' + $commit)
$L.Add('aura.exe: исходный файл ' + (Split-Path -Leaf $Exe))
$L.Add('aura.exe SHA-256: ' + $sha)
$L.Add('aura.exe размер: ' + (Fmt $exeSize) + " ($exeSize байт)")
$L.Add('Модель ChanceScale: ' + $modelNote)
$L.Add('Кэш шейдеров: ' + $cacheNote)
$L.Add('')
$L.Add('Redistributable-файлы:')
foreach ($n in $present) { $L.Add("  есть: $n") }
foreach ($n in $missing) { $L.Add("  НЕТ:  $n. Без него: " + $redistNames[$n]) }
if ($missing.Count -gt 0) { $L.Add('  Скачать недостающее один раз: tools\package\get-redist.ps1 -Yes') }
if (-not $dry) {
    $total = DirBytes $pkg
    $L.Add('')
    $L.Add('Размер пакета: ' + (Fmt $total))
    [IO.File]::WriteAllText((Join-Path $pkg 'BUILD.txt'), (($L -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding($true)))
    Write-Host ('Готово. Размер пакета: ' + (Fmt $total))
} else {
    Write-Host 'BUILD.txt (предпросмотр):'; $L | ForEach-Object { Write-Host "  $_" }
}
if ($script:linksSkipped -gt 0) { Write-Host ("Пропущено ссылок (reparse points) при копировании Redist/Cache: $($script:linksSkipped)") -ForegroundColor Yellow }
if ($missing.Count -gt 0) { Write-Host ('Нет redistributable: ' + ($missing -join ', ')) -ForegroundColor Yellow }
exit 0
