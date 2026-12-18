# AURA diagnostics: writes one report and a zip that you can send to the maintainer.
# Read-only: it reads the package, the logs and the system. It changes nothing.
# Run it with diagnose.cmd in the package folder.
param(
    [string]$PackageRoot = (Split-Path -Parent $PSScriptRoot),
    [int]$TailLines = 400
)
$ErrorActionPreference = 'Continue'
$DiagVersion = '2'
[Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::InvariantCulture
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$outDir = Join-Path $PackageRoot 'logs\diag'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$report = Join-Path $outDir "aura-diag-$stamp.txt"
$script:lines = New-Object System.Collections.Generic.List[string]
$script:hints = New-Object System.Collections.Generic.List[string]
$userProfile = $env:USERPROFILE

# ---- Redaction: the report and the zip are meant to be sent to others ----
# Every text that enters the report or the zip goes through Redact-Text (case-insensitive, also
# forward-slash, doubled-backslash, UNC and 8.3 short forms).
$script:redactRules = New-Object System.Collections.Generic.List[object]
$script:forbidden = New-Object System.Collections.Generic.List[string]
function Add-RedactToken([string]$tok, [string]$rep, [bool]$forbid = $true) {
    if ([string]::IsNullOrWhiteSpace($tok)) { return }
    $t = $tok.Trim().Trim('"', "'").Trim().TrimEnd('\', '/')
    if ($t.Length -lt 3) {
        if ($t.Length -gt 0 -and $rep -in '<user>', '<computer>', '<domain>') { Write-Warning "Name '$rep' is shorter than 3 characters and cannot be redacted safely; check the report before sending." }
        return
    }
    $forms = New-Object System.Collections.Generic.List[string]
    $forms.Add($t); $forms.Add($t.Replace('\', '/')); $forms.Add($t.Replace('/', '\'))
    $b = $t.Replace('/', '\')
    $forms.Add($b.Replace('\', '\\'))
    if ($b -match '^([A-Za-z]):\\(.*)$') {
        $d = $Matches[1]; $r = $Matches[2]
        foreach ($h in @($env:COMPUTERNAME, 'localhost', '127.0.0.1')) {
            if ($h) {
                $forms.Add('\\' + $h + '\' + $d + '$\' + $r)
                $forms.Add('//' + $h + '/' + $d + '$/' + $r.Replace('\', '/'))
            }
        }
    }
    foreach ($f in ($forms | Select-Object -Unique)) {
        $script:redactRules.Add([pscustomobject]@{ Re = (New-Object System.Text.RegularExpressions.Regex([regex]::Escape($f), 'IgnoreCase')); Rep = $rep; Len = $f.Length })
    }
    if ($forbid) { $script:forbidden.Add($t) }
}
function Get-ShortPath([string]$p) {
    try {
        $fso = New-Object -ComObject Scripting.FileSystemObject
        if (Test-Path -LiteralPath $p -PathType Container) { return $fso.GetFolder($p).ShortPath }
    } catch { }
    return $null
}
# The game's executable name is taken at run time from bin\launch-aura.ps1.
$script:gameExeNames = New-Object System.Collections.Generic.List[string]
try {
    $launchSrc = Get-Content -LiteralPath (Join-Path $PackageRoot 'bin\launch-aura.ps1') -Raw -ErrorAction Stop
    foreach ($m in [regex]::Matches($launchSrc, 'game_[A-Za-z0-9_]+\.exe')) { if (-not $script:gameExeNames.Contains($m.Value)) { $script:gameExeNames.Add($m.Value) } }
} catch { }
$script:gameDirRaw = $null
try { $script:gameDirRaw = (Get-Content -LiteralPath (Join-Path $PackageRoot 'bin\game-dir.txt') -TotalCount 1 -ErrorAction Stop).Trim() } catch { }
if ($script:gameDirRaw) {
    $script:gameDirRaw = $script:gameDirRaw.Trim().Trim('"', "'").Trim()
    Add-RedactToken $script:gameDirRaw '<game-folder>'
    $gsp = Get-ShortPath $script:gameDirRaw
    if ($gsp) { Add-RedactToken $gsp '<game-folder>' }
    # every path component (parents too), except the drive letter and generic folder names
    $generic = @('users','program files','program files (x86)','programdata','games','steam','steamapps','common','windows','appdata','local','roaming','temp','desktop','documents','downloads')
    foreach ($comp in ($script:gameDirRaw -split '[\\/]+')) {
        $c = $comp.Trim()
        if ($c.Length -ge 3 -and $c -notmatch '^[A-Za-z]:$' -and ($generic -notcontains $c.ToLowerInvariant())) { Add-RedactToken $c '<game-folder>' }
    }
}
foreach ($n in $script:gameExeNames) {
    Add-RedactToken $n '<game>'
    Add-RedactToken ([IO.Path]::GetFileNameWithoutExtension($n)) '<game>'
}
if ($userProfile) {
    Add-RedactToken $userProfile '%USERPROFILE%'
    $sp = Get-ShortPath $userProfile
    if ($sp) { Add-RedactToken $sp '%USERPROFILE%'; Add-RedactToken (Split-Path -Leaf $sp) '<user>' }
    Add-RedactToken (Split-Path -Leaf $userProfile) '<user>'
}
Add-RedactToken $env:USERNAME '<user>'
Add-RedactToken $env:COMPUTERNAME '<computer>'
Add-RedactToken $env:USERDOMAIN '<domain>'
$script:redactRules = New-Object System.Collections.Generic.List[object](, @($script:redactRules | Sort-Object Len -Descending))
# generic fallback: any game_*.exe name
$script:gameExeRe = [regex]'game_[A-Za-z0-9_]+\.exe'
function Redact-Text([string]$s) {
    if ($null -eq $s) { return $s }
    foreach ($r in $script:redactRules) { $s = $r.Re.Replace($s, $r.Rep) }
    return $script:gameExeRe.Replace($s, '<game>')
}
function Add-Line([string]$s) { $script:lines.Add((Redact-Text $s)) }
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

Add-Line "Самогон diagnostics (основан на AURA), version $DiagVersion"
Add-Line "Created: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')"
Add-Line "Package folder: $(Split-Path -Leaf $PackageRoot.TrimEnd('\', '/', '.')) (full path hidden)"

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
        # The full dump has serial numbers, UUIDs and process paths: drop the Processes section and
        # identifier lines; the rest is redacted again when the zip is built.
        $dump = @(& $smi.Source -q 2>&1 | ForEach-Object { "$_" })
        $keep = New-Object System.Collections.Generic.List[string]
        $skipIndent = -1
        foreach ($ln in $dump) {
            $indent = $ln.Length - $ln.TrimStart().Length
            if ($skipIndent -ge 0) {
                if ($ln.Trim() -eq '' -or $indent -gt $skipIndent) { continue }
                $skipIndent = -1
            }
            if ($ln -match '^\s*Processes\b') { $skipIndent = $indent; continue }
            if ($ln -match 'Serial|UUID|Board ID|Module ID|Device Id|Ident|GPU Part Number|Part Number|PCI Bus Id|Bus Id|Process Name|Image Version|Inforom|OEM Object') { continue }
            $keep.Add($ln)
        }
        $script:nvText = $keep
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
    if ($rel -like '*game-dir.txt') {
        # never print the folder or exe path: only existence, drive letter, exe present
        if (Test-Path -LiteralPath $p) {
            Invoke-Safe 'gd' {
                $gd = $script:gameDirRaw
                $drv = if ($gd -match '^([A-Za-z]):') { $Matches[1].ToUpper() } elseif ($gd -like '\\*') { 'network (UNC)' } else { '?' }
                $dirOk = $false; $exeOk = $false
                if ($gd) {
                    $dirOk = Test-Path -LiteralPath $gd -PathType Container
                    foreach ($n in $script:gameExeNames) { if (Test-Path -LiteralPath (Join-Path $gd $n)) { $exeOk = $true } }
                }
                Add-Line '  game-dir.txt: exists (path hidden)'
                Add-Line "  drive: $drv; folder exists: $dirOk; game exe exists: $exeOk"
            }
        } else { Add-Line '  game-dir.txt: (missing)' }
        continue
    }
    if (Test-Path -LiteralPath $p) {
        Invoke-Safe 'cfg' { Get-Content -LiteralPath $p -TotalCount 300 | ForEach-Object { Add-Line "  $_" } }
    } else { Add-Line '  (missing)' }
}
Invoke-Safe 'game' {
    $gameDir = (Get-Content -LiteralPath (Join-Path $PackageRoot 'bin\game-dir.txt') -TotalCount 1 -ErrorAction Stop).Trim()
    $fi = Get-ChildItem -LiteralPath $gameDir -Filter 'game_*.exe' -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($fi) {
        Add-Line "Game exe: found, $($fi.Length) bytes, $($fi.LastWriteTime)"
    } else {
        Add-Line 'Game exe: NOT FOUND at the path in game-dir.txt'
        $script:hints.Add('The game executable was not found. Run configure.cmd again.')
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

# 7. Frame and start analysis (logs\play.log and the newest logs\old\*.log)
Add-Section '7. Анализ кадров и запуска'
function Get-Percentile([double[]]$sorted, [double]$p) {
    # nearest rank: the value at position ceil(p*n) of the sorted list
    if ($sorted.Count -eq 0) { return $null }
    $i = [int][math]::Ceiling($p * $sorted.Count) - 1
    if ($i -lt 0) { $i = 0 }
    return $sorted[$i]
}
function Get-Median([double[]]$sorted) {
    $n = $sorted.Count
    if ($n -eq 0) { return $null }
    if ($n % 2 -eq 1) { return $sorted[($n - 1) / 2] }
    return ($sorted[$n / 2 - 1] + $sorted[$n / 2]) / 2
}
function Format-Num($v, [string]$f = '0.0') { if ($null -eq $v) { '-' } else { ([double]$v).ToString($f, [Globalization.CultureInfo]::InvariantCulture) } }
function Read-LogLines([string]$path) {
    # Reads the whole log without locking it, tolerates a truncated last line; strips colour codes.
    $res = New-Object System.Collections.Generic.List[string]
    $fs = $null
    try {
        $fs = New-Object System.IO.FileStream($path, 'Open', 'Read', 'ReadWrite')
        $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
        while (($ln = $sr.ReadLine()) -ne $null) { $res.Add(($ln -replace "\x1b\[[0-9;]*m", '')) }
    } catch { Add-Line "(could not read $path completely: $($_.Exception.Message))" }
    finally { if ($fs) { $fs.Dispose() } }
    return ,$res
}
function ConvertTo-LocalTime([string]$iso) {
    $d = [datetime]::MinValue
    if ([datetime]::TryParse($iso, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$d)) {
        return $d.ToLocalTime()
    }
    return $null
}
function Add-LogAnalysis([string]$path, [string]$label) {
    Add-Line ''
    Add-Line "### $label"
    if (-not (Test-Path -LiteralPath $path)) { Add-Line '(no such log)'; return }
    $log = Read-LogLines $path
    Add-Line "Lines read: $($log.Count)"
    $fpsRe = [regex]'(?<t>\d{4}-\d\d-\d\dT[\d:.]+Z)\s+INFO\s+larp_gpu::host:\s+(?<fps>[\d.]+) fps, (?<ms>[\d.]+) ms/frame.*?(?<draws>\d+) draws/frame; dropped per frame: (?<d>\d+) without a host pipeline \((?<m>\d+) being made\).*?the card about (?<p>\d+)% busy'
    $samples = New-Object System.Collections.Generic.List[object]
    $listed = $null; $queued = $null; $tQueue = $null; $tDone = $null; $doneLine = $null; $notFinished = $false
    $refusedLines = 0; $hashes = @{}; $launch = $null; $settingsLine = $null
    $hasFsrMissing = $false; $hasNoCore = $false; $hasDxr10 = $false; $badUpscaler = $null
    foreach ($ln in $log) {
        if ($ln.Contains(' fps, ') -and $ln.Contains('larp_gpu::host')) {
            $m = $fpsRe.Match($ln)
            if ($m.Success) {
                $samples.Add([pscustomobject]@{
                    T = ConvertTo-LocalTime $m.Groups['t'].Value
                    Fps = [double]$m.Groups['fps'].Value
                    Dropped = [int]$m.Groups['d'].Value
                    Making = [int]$m.Groups['m'].Value
                    Busy = [int]$m.Groups['p'].Value })
            }
            continue
        }
        if ($ln.Contains('host pipeline: refused')) {
            $refusedLines++
            foreach ($h in [regex]::Matches($ln, '(?<![0-9a-f])[0-9a-f]{16}(?![0-9a-f])')) { $hashes[$h.Value] = 1 }
            continue
        }
        if ($null -eq $tQueue -and $ln -match '(?<t>\d{4}-\d\d-\d\dT[\d:.]+Z).*listed=(?<l>\d+) queued=(?<q>\d+)') {
            $tQueue = ConvertTo-LocalTime $Matches['t']; $listed = $Matches['l']; $queued = $Matches['q']
        }
        if ($null -eq $tDone -and $ln.Contains('every queued one is made')) {
            if ($ln -match '(?<t>\d{4}-\d\d-\d\dT[\d:.]+Z)') { $tDone = ConvertTo-LocalTime $Matches['t'] }
            $doneLine = $ln
        }
        if ($ln.Contains('every queued') -and $ln.Contains('not finished')) { $notFinished = $true }
        if ($null -eq $launch -and $ln -match '^launch\s') { $launch = $ln }
        if ($null -eq $settingsLine -and $ln -match '^settings\s.*settings\.ini:') { $settingsLine = $ln }
        if ($ln.Contains('FSR not there')) { $hasFsrMissing = $true }
        if ($ln.Contains('no D3D12\D3D12Core.dll')) { $hasNoCore = $true }
        if ($ln.Contains('DXR tier 1.0')) { $hasDxr10 = $true }
        if ($null -eq $badUpscaler -and $ln -match 'LARP_UPSCALER=(?<v>\S+) is not a value this option takes') { $badUpscaler = $Matches['v'] }
    }
    # --- frames
    Add-Line ''
    Add-Line '-- fps samples (every ~5 s, lines of larp_gpu::host); times are local'
    $n = $samples.Count
    $busyMedian = $null; $fpsMedian = $null; $fpsRule = $null; $busyRule = $null; $manyMaking = $false
    if ($n -eq 0) { Add-Line 'No fps samples in this log.' } else {
        $fps = [double[]]@($samples | ForEach-Object { $_.Fps } | Sort-Object)
        $busy = [double[]]@($samples | ForEach-Object { $_.Busy } | Sort-Object)
        $fpsMedian = Get-Median $fps; $busyMedian = Get-Median $busy
        $fpsRule = $fpsMedian; $busyRule = $busyMedian
        $post = @($samples | Where-Object { $_.Making -eq 0 })
        $fpsPostMedian = $null
        if ($post.Count -ge 5) {
            $fpsPostMedian = Get-Median ([double[]]@($post | ForEach-Object { $_.Fps } | Sort-Object))
            $fpsRule = $fpsPostMedian
            $busyRule = Get-Median ([double[]]@($post | ForEach-Object { $_.Busy } | Sort-Object))
        }
        $lt30 = @($samples | Where-Object { $_.Fps -lt 30 }).Count
        $lt10 = @($samples | Where-Object { $_.Fps -lt 10 }).Count
        $dropS = @($samples | Where-Object { $_.Dropped -gt 0 })
        $dropMax = ($samples | Measure-Object Dropped -Maximum).Maximum
        $makeBig = @($samples | Where-Object { $_.Making -gt 100 }).Count
        $manyMaking = ($makeBig -ge 6)
        $first = $samples[0].T; $last = $samples[$n - 1].T
        Add-Line "Samples: $n, first $(if ($first) { $first.ToString('yyyy-MM-dd HH:mm:ss') } else { '?' }), last $(if ($last) { $last.ToString('yyyy-MM-dd HH:mm:ss') } else { '?' })"
        Add-Line ("fps: min {0}, p1 {1}, p5 {2}, медиана по всем замерам {3}, p95 {4}  (percentile = nearest rank)" -f (Format-Num $fps[0]), (Format-Num (Get-Percentile $fps 0.01)), (Format-Num (Get-Percentile $fps 0.05)), (Format-Num $fpsMedian), (Format-Num (Get-Percentile $fps 0.95)))
        Add-Line ("медиана по всем замерам: {0} fps ({1} замеров)" -f (Format-Num $fpsMedian), $n)
        Add-Line ("медиана после сборки шейдеров (замеры с 0 в очереди): {0} fps ({1} замеров{2})" -f $(if ($null -ne $fpsPostMedian) { Format-Num $fpsPostMedian } else { '-' }), $post.Count, $(if ($null -eq $fpsPostMedian) { '; меньше 5, не считаем' } else { '' }))
        Add-Line "Samples below 30 fps: $lt30, below 10 fps: $lt10"
        Add-Line ("GPU busy %: median {0}, p90 {1}, max {2}" -f (Format-Num $busyMedian), (Format-Num (Get-Percentile $busy 0.90)), (Format-Num $busy[$busy.Count - 1]))
        Add-Line "Samples with dropped draws (without a host pipeline): $($dropS.Count), max dropped per frame: $dropMax"
        Add-Line "Samples with more than 100 pipelines being made: $makeBig"
        if ($last) {
            Add-Line ''
            Add-Line '-- per minute, last 30 minutes (min fps / median fps / pipelines being made at the end of the minute)'
            $from = $last.AddMinutes(-30)
            $groups = $samples | Where-Object { $_.T -and $_.T -ge $from } | Group-Object { $_.T.ToString('yyyy-MM-dd HH:mm') }
            foreach ($g in $groups) {
                $f = [double[]]@($g.Group | ForEach-Object { $_.Fps } | Sort-Object)
                Add-Line ("{0}   min {1,6}   median {2,6}   being made {3}" -f $g.Name, (Format-Num $f[0]), (Format-Num (Get-Median $f)), $g.Group[$g.Group.Count - 1].Making)
            }
        }
    }
    # --- pipelines
    Add-Line ''
    Add-Line '-- pipeline timeline'
    if ($null -ne $queued) { Add-Line "Queue at start: listed=$listed, queued=$queued" } else { Add-Line 'No queue line (listed=/queued=) in this log.' }
    if ($doneLine) {
        $secs = if ($tQueue -and $tDone) { [math]::Round(($tDone - $tQueue).TotalSeconds) } else { $null }
        Add-Line "Line 'every queued one is made' found, seconds since the queue line: $(if ($null -ne $secs) { $secs } else { '?' })"
        foreach ($k in 'made', 'created_without_blob', 'loaded_with_blob') {
            if ($doneLine -match "(?<![A-Za-z_])$k=(\d+)") { Add-Line "  $k = $($Matches[1])" }
        }
    } elseif ($notFinished) { Add-Line "The queue is 'not finished' in this log (the run ended before the queue was made)." }
    else { Add-Line "No 'every queued one is made' line: the queue was not finished before the log ended." }
    Add-Line "'host pipeline: refused' lines: $refusedLines, distinct shader hashes: $($hashes.Count)"
    # --- configuration
    Add-Line ''
    Add-Line '-- active configuration'
    $cfg = @{}
    if ($launch) { foreach ($m in [regex]::Matches($launch, 'LARP_(?<k>[A-Z0-9_]+)=(?<v>\S+)')) { $cfg[$m.Groups['k'].Value] = $m.Groups['v'].Value } }
    if ($launch) {
        foreach ($k in 'UPSCALER', 'UPSCALER_SCALE', 'RESOLUTION', 'FRAME_GENERATION', 'FRAME_GENERATOR', 'FRAME_RATE', 'DISPLAY_MODE', 'SOFT_RT', 'SOFT_RT_MISS', 'PERF_OVERLAY', 'PIPELINE_WAIT_MS', 'DYN_LOD') {
            Add-Line ("LARP_{0} = {1}" -f $k, $(if ($cfg.ContainsKey($k)) { $cfg[$k] } else { '(not set)' }))
        }
        Add-Line "LARP_SHADER_REPLACE present: $(if ($cfg.ContainsKey('SHADER_REPLACE')) { 'yes' } else { 'no' })"
    } else { Add-Line 'No launch line in this log.' }
    if ($settingsLine) {
        $keep = New-Object System.Collections.Generic.List[string]
        $settingsFirst = ($settingsLine -split ';')[0]
        foreach ($m in [regex]::Matches($settingsFirst, '(?<![A-Za-z_])(?<k>resolution|upscaler|upscaler_mode|frame_generation|frame_generator|frame_rate|[a-z_]*quality)=(?<v>[^,\s]+)')) { $keep.Add("$($m.Groups['k'].Value)=$($m.Groups['v'].Value)") }
        Add-Line "settings.ini (as the game read it): $($keep -join ', ')"
    } else { Add-Line 'No settings.ini line in this log.' }
    # --- findings
    Add-Line ''
    Add-Line '-- findings for this log'
    $found = New-Object System.Collections.Generic.List[string]
    if ($hasFsrMissing) { $found.Add('Апскейлер недоступен: нет bin\fsr (FSR not there). Положите библиотеки FSR в bin\fsr или выберите другой апскейлер.') }
    if ($hasNoCore) { $found.Add('Нет Agility SDK: нет D3D12\D3D12Core.dll рядом с exe. Без него используется версия Windows, часть возможностей может не работать.') }
    if ($hasDxr10) { $found.Add('Аппаратной трассировки нет: карта даёт DXR tier 1.0, нужен 1.1. Непрямой свет будет тёмным без программной трассировки.') }
    if ($refusedLines -gt 0 -and -not $cfg.ContainsKey('SOFT_RT') -and $cfg.ContainsKey('SHADER_REPLACE')) { $found.Add("Свет, возможно, сломан: $refusedLines отказов 'host pipeline: refused' (разных шейдеров: $($hashes.Count)), LARP_SOFT_RT не задан при включённой замене шейдеров. Причина логом не доказана: отказы могут быть браком самих замен. Можно попробовать программную трассировку (LARP_SOFT_RT).") }
    if ($badUpscaler) { $found.Add("Апскейлер '$badUpscaler' не поддерживается этой сборкой (LARP_UPSCALER=$badUpscaler is not a value this option takes). Выберите другое значение.") }
    if ($n -gt 0 -and $fpsRule -lt 30 -and $busyRule -gt 85) { $found.Add("Упор в видеокарту: медиана fps после сборки шейдеров $(Format-Num $fpsRule), видеокарта занята около $(Format-Num $busyRule)%. Снизьте разрешение, масштаб апскейлера или качество.") }
    if ($n -gt 0 -and $fpsRule -lt 30 -and $busyRule -lt 60) { $found.Add("Упор в процессор или в загрузку: медиана fps после сборки шейдеров $(Format-Num $fpsRule), видеокарта занята только около $(Format-Num $busyRule)%. Проверьте сборку шейдеров, LOD, нагрузку на процессор.") }
    if ($manyMaking) { $found.Add('Идёт сборка шейдеров: во многих замерах больше 100 конвейеров в очереди. Дождитесь окончания сборки, потом fps выровняется.') }
    if ($found.Count -eq 0) { Add-Line 'Nothing matched the rules.' }
    foreach ($f in $found) { Add-Line "- $f"; $script:hints.Add("[$label] $f") }
}
Invoke-Safe 'analysis-play' { Add-LogAnalysis $play 'logs\play.log' }
Invoke-Safe 'analysis-old' {
    $newestOld = $null
    if (Test-Path -LiteralPath $oldDir) {
        $newestOld = Get-ChildItem -LiteralPath $oldDir -File -Filter '*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    }
    if ($newestOld) { Add-LogAnalysis $newestOld.FullName "logs\old\$($newestOld.Name) (the newest previous run)" }
    else { Add-Line ''; Add-Line '### logs\old: no previous logs' }
}

# 8. Hints (rule-based, read them as hints, not as facts)
Add-Section '8. Hints from this report (rule-based)'
if ($script:hints.Count -eq 0) { Add-Line 'No problems found by the rules in this script.' }
foreach ($h in ($script:hints | Select-Object -Unique)) { Add-Line "- $h" }

# Write and zip
$zip = Join-Path $outDir "aura-diag-$stamp.zip"
$parts = New-Object System.Collections.Generic.List[string]
$texts = [ordered]@{}   # file path -> string[] lines (all redacted, then self-scanned)
$texts[$report] = [string[]]@($script:lines)
if ($script:nvText) { $texts[(Join-Path $outDir "aura-diag-$stamp-nvidia-smi.txt")] = [string[]]@($script:nvText | ForEach-Object { Redact-Text $_ }) }
if (Test-Path -LiteralPath $play) {
    Invoke-Safe 'tail' {
        $tailText = @(Get-Content -LiteralPath $play -Tail 2000 -ErrorAction SilentlyContinue | ForEach-Object { Redact-Text $_ })
        $texts[(Join-Path $outDir "aura-diag-$stamp-play-tail.log")] = [string[]]$tailText
    }
}
# Final self-scan: nothing forbidden may remain in any file that goes into the zip.
$leftovers = 0
$scanParts = @($script:forbidden | Where-Object { $_ } | Select-Object -Unique | ForEach-Object { [regex]::Escape($_) })
if ($script:gameExeNames.Count -eq 0) { $scanParts += 'game_[A-Za-z0-9_]+\.exe' }
$scanRe = $null
if ($scanParts.Count -gt 0) { $scanRe = New-Object System.Text.RegularExpressions.Regex(($scanParts -join '|'), 'IgnoreCase') }
foreach ($k in @($texts.Keys)) {
    if (-not $scanRe) { break }
    $arr = $texts[$k]
    for ($i = 0; $i -lt $arr.Count; $i++) {
        $c = $scanRe.Matches($arr[$i]).Count
        if ($c -gt 0) { $leftovers += $c; $arr[$i] = $scanRe.Replace($arr[$i], '<redacted>') }
    }
    $texts[$k] = $arr
}
$k0 = $report
$rl = New-Object System.Collections.Generic.List[string]
$rl.AddRange([string[]]$texts[$k0])
$rl.Add('')
$rl.Add("Final self-scan: redacted $leftovers leftovers")
$texts[$k0] = [string[]]@($rl)
foreach ($k in $texts.Keys) {
    [System.IO.File]::WriteAllLines($k, [string[]]$texts[$k], (New-Object System.Text.UTF8Encoding($false)))
    $parts.Add($k)
}
Compress-Archive -LiteralPath @($parts) -DestinationPath $zip -Force
foreach ($p in $parts) { if ($p -ne $report) { Remove-Item -LiteralPath $p -Force } }
Write-Host "Report: $report"
Write-Host "Self-scan: redacted $leftovers leftovers"
Write-Host "Send this file to the maintainer: $zip"
