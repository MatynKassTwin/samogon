# AURA diagnostics: writes one report and a zip that you can send to the maintainer.
# Read-only: it reads the package, the logs and the system. It changes nothing.
# Run it with diagnose.cmd in the package folder.
param(
    [string]$PackageRoot = (Split-Path -Parent $PSScriptRoot),
    [int]$TailLines = 400
)
$ErrorActionPreference = 'Continue'
$DiagVersion = '1'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$outDir = Join-Path $PackageRoot 'logs\diag'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$report = Join-Path $outDir "aura-diag-$stamp.txt"
$script:lines = New-Object System.Collections.Generic.List[string]
$script:hints = New-Object System.Collections.Generic.List[string]
$userProfile = $env:USERPROFILE

function Add-Line([string]$s) {
    # Hide the Windows user name and profile path: the report is meant to be sent to others.
    if ($userProfile) { $s = $s.Replace($userProfile, '%USERPROFILE%') }
    $script:lines.Add($s)
}
function Add-Section([string]$title) {
    Add-Line ''
    Add-Line ('=' * 72)
    Add-Line $title
    Add-Line ('=' * 72)
}
function Invoke-Safe([string]$name, [scriptblock]$block) {
    try { & $block } catch { Add-Line "[$name] failed: $($_.Exception.Message)" }
}
function Get-Sha256([string]$path) {
    (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash
}

Add-Line "AURA diagnostics, version $DiagVersion"
Add-Line "Created: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')"
Add-Line "Package: $PackageRoot"

# 1. System
Add-Section '1. System'
Invoke-Safe 'os' {
    $os = Get-CimInstance Win32_OperatingSystem
    Add-Line "OS: $($os.Caption) build $($os.BuildNumber) ($($os.OSArchitecture))"
    Add-Line "Last boot: $($os.LastBootUpTime)"
    $ramTotal = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
    $ramFree = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
    Add-Line "RAM: $ramFree GB free of $ramTotal GB"
    if ($ramTotal -lt 16) { $script:hints.Add("RAM is $ramTotal GB. The launcher expects at least 16 GB plus a large page file.") }
}
Invoke-Safe 'pagefile' {
    Get-CimInstance Win32_PageFileUsage | ForEach-Object {
        Add-Line "Page file: $($_.Name) size $($_.AllocatedBaseSize) MB, in use $($_.CurrentUsage) MB"
    }
}
Invoke-Safe 'cpu' {
    Get-CimInstance Win32_Processor | ForEach-Object {
        Add-Line "CPU: $($_.Name), $($_.NumberOfCores) cores, $($_.NumberOfLogicalProcessors) threads"
    }
    Add-Line 'AVX2 support is not checked here (needs a native tool); the game needs it.'
}
Add-Line "PowerShell: $($PSVersionTable.PSVersion)"

# 2. GPU
Add-Section '2. GPU'
Invoke-Safe 'video' {
    Get-CimInstance Win32_VideoController | ForEach-Object {
        Add-Line "Adapter: $($_.Name) | driver $($_.DriverVersion) ($($_.DriverDate))"
    }
}
$smi = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
if ($smi) {
    Invoke-Safe 'nvidia-smi' {
        $q = & $smi.Source --query-gpu=name,driver_version,memory.total,memory.used,utilization.gpu,temperature.gpu,clocks.sm,clocks.max.sm,power.draw,power.limit,pstate --format=csv,noheader,nounits 2>&1
        Add-Line "nvidia-smi (name, driver, vram MB total, vram MB used, util %, temp C, sm MHz, max sm MHz, power W, power limit W, pstate):"
        foreach ($row in $q) {
            Add-Line "  $row"
            $f = $row -split ',\s*'
            if ($f.Count -ge 11) {
                $total = [double]$f[2]; $used = [double]$f[3]; $temp = [double]$f[5]
                if ($total -gt 0 -and ($used / $total) -gt 0.9) {
                    $script:hints.Add("VRAM is $([math]::Round(100 * $used / $total))% used. Lower stream_budget in options.ini and try again.")
                }
                if ($temp -ge 83) { $script:hints.Add("GPU temperature is $temp C. Check cooling; throttling lowers fps.") }
            }
        }
        $full = Join-Path $outDir "aura-diag-$stamp-nvidia-smi.txt"
        # The full dump has serial numbers and UUIDs: drop those lines before the file is zipped.
        & $smi.Source -q 2>&1 | Where-Object { $_ -notmatch 'Serial|UUID|Board ID|Module ID|Device Id|Ident' } |
            Out-File -Encoding utf8 -FilePath $full
    }
} else {
    Add-Line 'nvidia-smi not found: no NVIDIA driver tool, or not an NVIDIA card.'
}

# 3. Package files and integrity
Add-Section '3. Package'
Invoke-Safe 'files' {
    Get-ChildItem -LiteralPath $PackageRoot -Recurse -File -Depth 2 -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\(cache|logs|data\\.*saves)\\' } |
        Select-Object -First 300 |
        ForEach-Object {
            $rel = $_.FullName.Substring($PackageRoot.Length).TrimStart('\')
            Add-Line ('{0,12:N0}  {1:yyyy-MM-dd}  {2}' -f $_.Length, $_.LastWriteTime, $rel)
        }
}
foreach ($rel in @('bin\aura.exe', 'bin\launch-aura.ps1', 'aura.cmd')) {
    $p = Join-Path $PackageRoot $rel
    if (Test-Path -LiteralPath $p) {
        Invoke-Safe 'sha' { Add-Line "SHA-256 $rel = $(Get-Sha256 $p)" }
    } else {
        Add-Line "MISSING: $rel"
    }
}

# 4. Configuration
Add-Section '4. Configuration'
foreach ($rel in @('options.ini', 'bin\game-dir.txt', 'data\7952987A\settings.ini')) {
    $p = Join-Path $PackageRoot $rel
    Add-Line "--- $rel"
    if (Test-Path -LiteralPath $p) {
        Invoke-Safe 'cfg' { Get-Content -LiteralPath $p -TotalCount 300 | ForEach-Object { Add-Line "  $_" } }
    } else { Add-Line '  (missing)' }
}
Invoke-Safe 'game' {
    $gameDir = (Get-Content -LiteralPath (Join-Path $PackageRoot 'bin\game-dir.txt') -TotalCount 1 -ErrorAction Stop).Trim()
    $exe = Join-Path $gameDir 'game_scarlett_master.exe'
    if (Test-Path -LiteralPath $exe) {
        $fi = Get-Item -LiteralPath $exe
        Add-Line "Game exe: found, $($fi.Length) bytes, $($fi.LastWriteTime)"
    } else {
        Add-Line 'Game exe: NOT FOUND at the path in game-dir.txt'
        $script:hints.Add('game_scarlett_master.exe was not found. Run configure.cmd again.')
    }
}

# 5. Cache and disk
Add-Section '5. Cache and disk'
Invoke-Safe 'cache' {
    $cache = Join-Path $PackageRoot 'cache'
    if (Test-Path -LiteralPath $cache) {
        $files = Get-ChildItem -LiteralPath $cache -Recurse -File -ErrorAction SilentlyContinue
        $mb = [math]::Round((($files | Measure-Object Length -Sum).Sum) / 1MB, 1)
        Add-Line "Cache: $($files.Count) files, $mb MB"
        $drive = (Get-Item -LiteralPath $cache).PSDrive
        if ($drive) { Add-Line ("Free on {0}: {1} GB" -f $drive.Name, [math]::Round($drive.Free / 1GB, 1)) }
    } else { Add-Line 'Cache: not created yet (first start builds it)' }
}

# 6. Game log
Add-Section '6. Game log (logs\play.log)'
$play = Join-Path $PackageRoot 'logs\play.log'
$errorPatterns = @(
    @{ Pattern = '0x887A0005|DEVICE_REMOVED'; Hint = 'GPU device was removed (0x887A0005). Run fix-nvidia-crash-ADMIN.cmd as administrator, update the NVIDIA driver, keep frame generation off.' },
    @{ Pattern = '0x80000003'; Hint = 'Out-of-memory in streaming (0x80000003). Lower stream_budget in options.ini.' },
    @{ Pattern = 'E_OUTOFMEMORY|0x8007000E'; Hint = 'The driver ran out of memory (E_OUTOFMEMORY). Lower the budget values and check the shader heap (nv-profile).' },
    @{ Pattern = 'unsupported|not supported'; Hint = 'The log says the card or build is not supported. Check the card list in the README.' },
    @{ Pattern = 'watchdog|hang'; Hint = 'The log mentions a watchdog or a hang. Send this report and the zip to the maintainer.' }
)
if (Test-Path -LiteralPath $play) {
    $pl = Get-Item -LiteralPath $play
    Add-Line "play.log: $($pl.Length) bytes, last write $($pl.LastWriteTime)"
    $all = Get-Content -LiteralPath $play -ErrorAction SilentlyContinue
    Add-Line "Lines: $($all.Count)"
    $errLines = @($all | Select-String -Pattern 'error|fail|exception|0x[0-9A-Fa-f]{8}' -SimpleMatch:$false)
    Add-Line "Lines with error-like text: $($errLines.Count)"
    foreach ($ep in $errorPatterns) {
        if ($all | Select-String -Pattern $ep.Pattern) { $script:hints.Add($ep.Hint) }
    }
    Add-Line "--- last $TailLines lines"
    $all | Select-Object -Last $TailLines | ForEach-Object { Add-Line "  $_" }
} else {
    Add-Line 'play.log not found: the game has not run yet, or it runs from another folder.'
}
$oldDir = Join-Path $PackageRoot 'logs\old'
if (Test-Path -LiteralPath $oldDir) {
    Add-Line "Previous runs: $((Get-ChildItem -LiteralPath $oldDir -File).Count) logs in logs\old"
}

# 7. Hints (rule-based, read them as hints, not as facts)
Add-Section '7. Hints from this report (rule-based)'
if ($script:hints.Count -eq 0) { Add-Line 'No problems found by the rules in this script.' }
foreach ($h in ($script:hints | Select-Object -Unique)) { Add-Line "- $h" }

# Write and zip
[System.IO.File]::WriteAllLines($report, $script:lines, (New-Object System.Text.UTF8Encoding($false)))
$zip = Join-Path $outDir "aura-diag-$stamp.zip"
$parts = @($report)
$nv = Join-Path $outDir "aura-diag-$stamp-nvidia-smi.txt"
if (Test-Path -LiteralPath $nv) { $parts += $nv }
if (Test-Path -LiteralPath $play) {
    $tailCopy = Join-Path $outDir "aura-diag-$stamp-play-tail.log"
    Get-Content -LiteralPath $play -Tail 2000 | Set-Content -Encoding utf8 -LiteralPath $tailCopy
    $parts += $tailCopy
}
Compress-Archive -LiteralPath $parts -DestinationPath $zip -Force
foreach ($p in $parts) { if ($p -ne $report) { Remove-Item -LiteralPath $p -Force } }
Write-Host "Report: $report"
Write-Host "Send this file to the maintainer: $zip"
