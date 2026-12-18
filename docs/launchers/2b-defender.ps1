# Optional Defender exclusion for the pipeline cache.
# Called by 2b-Optional-Defender-Exclusion-RunAsAdmin.bat (Run as administrator).
#
# The folder is read from LARP_PIPELINE_CACHE_DIR here, inside PowerShell, and never spliced
# into a command line. Quotes, ; & | ^ % and similar characters are refused, and the value
# is passed to Defender as one parameter. So a crafted value cannot run code.
#
# -Action Show    : print the folder that would be excluded. Exit 1 if the value is not allowed.
# -Action Add     : add the exclusion and check that Defender lists it.
# -Action Remove  : remove the exclusion, only if it is there.
# -DryRun         : validate and report, but do not change Defender.
param(
    [Parameter(Mandatory = $true)][ValidateSet('Show', 'Add', 'Remove')][string]$Action,
    [Parameter(Mandatory = $true)][string]$PackageRoot,
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'

function Test-CacheFolderAllowed([string]$full) {
    $allowedHelp = 'Разрешена только папка, имя которой содержит "cache" или "pipelines" (например D:\Games\larp\cache), ' +
        'либо папка внутри папки пакета. Не допускаются: диск целиком, Windows, Program Files, ProgramData, ' +
        'профиль пользователя, Рабочий стол, Документы, Загрузки, их родительские папки, ссылки (reparse point) ' +
        'и пути короче трёх уровней под диском.'
    $refuse = { param($why) throw ("Отказ: $why. $allowedHelp") }
    $root = [IO.Path]::GetPathRoot($full).TrimEnd('\')
    if ($full -eq $root) { & $refuse 'это корень диска' }
    $parts = @($full.Substring($root.Length).Split('\', [StringSplitOptions]::RemoveEmptyEntries))
    if ($parts.Count -lt 3) { & $refuse 'путь короче трёх уровней под диском' }

    $prof = $env:USERPROFILE
    $protectedList = @($env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, $env:SystemDrive + '\Users')
    if ($prof) {
        $protectedList += $prof
        foreach ($n in 'Desktop', 'Documents', 'Downloads') { $protectedList += (Join-Path $prof $n) }
    }
    foreach ($sf in 'Desktop', 'MyDocuments') {
        $p = [Environment]::GetFolderPath($sf)
        if ($p) { $protectedList += $p }
    }
    foreach ($q in $protectedList) {
        if ([string]::IsNullOrWhiteSpace($q)) { continue }
        $qq = [IO.Path]::GetFullPath($q).TrimEnd('\')
        if ($full -eq $qq -or $qq.StartsWith($full + '\', [StringComparison]::OrdinalIgnoreCase)) {
            & $refuse "папка совпадает с системной/пользовательской папкой или является её родителем ($qq)"
        }
    }
    # Inside Windows or Program Files is never allowed either.
    foreach ($q in @($env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if ([string]::IsNullOrWhiteSpace($q)) { continue }
        $qq = [IO.Path]::GetFullPath($q).TrimEnd('\')
        if ($full.StartsWith($qq + '\', [StringComparison]::OrdinalIgnoreCase)) { & $refuse "папка внутри $qq" }
    }
    # Reparse point on the folder or any existing parent below the drive.
    $cur = $full
    while ($cur -and $cur.Length -gt $root.Length + 1) {
        if (Test-Path -LiteralPath $cur) {
            $item = Get-Item -LiteralPath $cur -Force
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { & $refuse "$cur является ссылкой (reparse point)" }
        }
        $cur = Split-Path -Parent $cur
    }
    $last = $parts[$parts.Count - 1]
    $nameOk = $last -match '(?i)cache|pipelines'
    $pkg = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..')).TrimEnd('\')
    $inPkg = $full.StartsWith($pkg + '\', [StringComparison]::OrdinalIgnoreCase)
    if (-not ($nameOk -or $inPkg)) { & $refuse 'имя папки не похоже на кэш и она не внутри папки пакета' }
}

function Get-CacheFolder {
    $default = [IO.Path]::GetFullPath((Join-Path $PackageRoot 'cache\pipelines'))
    $raw = $env:LARP_PIPELINE_CACHE_DIR
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return [pscustomobject]@{ Path = $default.TrimEnd('\'); Source = 'default (cache\pipelines in the package)' }
    }
    $value = $raw.Trim()
    if ($value -match '[\x00-\x1F]') { throw 'LARP_PIPELINE_CACHE_DIR contains a control character.' }
    foreach ($bad in @('"', "'", '`', ';', '&', '|', '^', '%', '<', '>', '*', '?', '[', ']', '$')) {
        if ($value.Contains($bad)) {
            throw "LARP_PIPELINE_CACHE_DIR contains '$bad', which is not allowed in the cache folder path."
        }
    }
    if ($value -notmatch '^[A-Za-z]:\\') {
        throw 'LARP_PIPELINE_CACHE_DIR must be an absolute local path such as D:\folder (no network paths).'
    }
    $full = [IO.Path]::GetFullPath($value).TrimEnd('\')
    Test-CacheFolderAllowed $full
    return [pscustomobject]@{ Path = $full.TrimEnd('\'); Source = 'LARP_PIPELINE_CACHE_DIR' }
}

try {
    $cfg = Get-CacheFolder
} catch {
    Write-Host "  ERROR: $($_.Exception.Message)"
    exit 1
}

switch ($Action) {
    'Show' {
        Write-Host "  Folder: $($cfg.Path)"
        Write-Host "  Source: $($cfg.Source)"
        exit 0
    }
    'Add' {
        if ($DryRun) { Write-Host "  DRY RUN: would add $($cfg.Path)"; exit 0 }
        try {
            Add-MpPreference -ExclusionPath $cfg.Path
            $listed = (Get-MpPreference).ExclusionPath -contains $cfg.Path
        } catch {
            Write-Host "  ERROR: Defender refused the change: $($_.Exception.Message)"
            exit 1
        }
        if ($listed) { Write-Host "  Added: $($cfg.Path)"; exit 0 }
        Write-Host '  ERROR: Defender does not list the exclusion after the change.'
        exit 1
    }
    'Remove' {
        try {
            $existed = (Get-MpPreference).ExclusionPath -contains $cfg.Path
        } catch {
            Write-Host "  ERROR: cannot read Defender settings: $($_.Exception.Message)"
            exit 1
        }
        if (-not $existed) { Write-Host "  Not excluded, nothing to remove: $($cfg.Path)"; exit 0 }
        if ($DryRun) { Write-Host "  DRY RUN: would remove $($cfg.Path)"; exit 0 }
        try {
            Remove-MpPreference -ExclusionPath $cfg.Path
            $still = (Get-MpPreference).ExclusionPath -contains $cfg.Path
        } catch {
            Write-Host "  ERROR: Defender refused the change: $($_.Exception.Message)"
            exit 1
        }
        if (-not $still) { Write-Host "  Removed: $($cfg.Path)"; exit 0 }
        Write-Host '  ERROR: the exclusion is still listed.'
        exit 1
    }
}
