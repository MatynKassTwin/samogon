# Самогон: простой лаунчер AURA. Файл игры, три режима, большая кнопка «Запустить».
# Все тексты интерфейса собраны в блоке $S ниже. Запуск: Samogon.cmd (в папке пакета).
# Self-test без окна-диалога: -SelfTest -ScreenshotPath <файл.png>
param(
    [switch]$SelfTest,
    [string]$ScreenshotPath = ''
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ============================================================================
# ВСЕ ТЕКСТЫ / ALL TEXT (меняйте здесь, интерфейс читает отсюда)
# ============================================================================
$S = @{
    Title        = 'Самогон'
    Subtitle     = 'Запуск AURA в одно нажатие: укажите файл игры, выберите режим и нажмите «Запустить».'
    Step1        = '1. Файл игры'
    PickFile     = 'Выбрать...'
    FilePick     = 'Выберите exe-файл игры'
    FileFilter   = 'Исполняемый файл игры (*.exe)|*.exe|Все файлы (*.*)|*.*'
    NoFile       = 'Укажите файл игры: нажмите «Выбрать...» и найдите exe-файл игры.'
    NotExe       = 'Файл не найден или это не .exe. Выберите exe-файл игры.'
    NameWarn     = 'Имя файла не похоже на exe игры из пакета. Проверьте, что выбран нужный файл. Запуск всё равно возможен.'
    Step2        = '2. Режим'
    ModeBal      = 'Сбалансировано'
    ModeBalDesc  = 'Хорошая картинка и плавность. Рекомендуется.'
    ModeQual     = 'Качество'
    ModeQualDesc = 'Самая красивая картинка, FPS ниже.'
    ModeMax      = 'Максимум FPS'
    ModeMaxDesc  = 'Самая плавная картинка, картинка проще.'
    AdvShow      = 'Расширенные настройки  ▼'
    AdvHide      = 'Расширенные настройки  ▲'
    LblFps       = 'Целевой FPS'
    LblScale     = 'Масштаб рендера'
    LblUp        = 'Апскейлер'
    LblFg        = 'Генерация кадров'
    LblRt        = 'Трассировка лучей программно (медленно; для GTX 16xx; по умолчанию выключена)'
    FgNote       = 'Генератор AURA и FSR-генерация работают с апскейлером FSR.'
    ScaleLabels  = @('Нативный (1.0, самый тяжёлый)', '0.77 (ультра качество)', '0.67 (качество)', '0.58 (баланс)', '0.5 (производительность, по умолчанию)')
    UpLabels     = @('Выключен', 'FSR', 'ChanceScale (нужна модель)')
    FgLabels     = @('Выключена', 'Генератор AURA (MVFG)', 'XeSS (нужны файлы в bin\xess)')
    RunBtn       = 'Запустить'
    Starting     = 'Запускаю игру... Первый запуск может долго перегонять шейдеры.'
    Compiling    = 'Перегонка шейдеров... {0}%'
    Running      = 'Игра работает. Окно игры открыто, лаунчер можно не закрывать.'
    Done         = 'Игра закрыта. Журнал сохранён в logs\old.'
    ErrShort     = 'Игра не запустилась. Причина и что делать — в окне сообщения.'
    ExitCodeMsg  = 'Игра закрылась с ошибкой (код {0}). Нажмите «Собрать отчёт» и отправьте архив автору.'
    DiagBtn      = 'Собрать отчёт'
    LogsBtn      = 'Открыть логи'
    HelpBtn      = 'Справка'
    FixBtn       = 'Исправить NVIDIA (администратор)'
    FixConfirm   = 'Программа попросит права администратора и поднимет лимит памяти шейдеров NVIDIA до 1024 МБ (один раз). Продолжить?'
    FixFail      = 'Не удалось запустить исправление: {0}. Щёлкните правой кнопкой по fix-nvidia-crash-ADMIN.cmd и выберите «Запуск от имени администратора».'
    DiagMissing  = 'Скрипт отчёта (aura-diag.ps1) не найден в пакете. Возьмите пакет с новой версией.'
    DiagWait     = 'Собираю отчёт в отдельном окне...'
    DiagDone     = 'Отчёт готов: открыта папка с архивом.'
    DiagNoZip    = 'Отчёт собран, но архив не найден. Откройте папку logs.'
    HelpMissing  = 'README.txt не найден в пакете.'
    MissingAura  = 'Не найден aura.exe в папке bin. Распакуйте пакет целиком и запустите Samogon.cmd снова.'
    HeapWarn     = 'Драйвер NVIDIA: память для шейдеров 512 МБ, из-за этого возможен вылет 0x887A0005. Нажмите «Исправить NVIDIA (администратор)» один раз.'
    MemWarn      = 'Память: ОЗУ + файл подкачки = {0} ГБ, а нужно 32 ГБ или больше (40 рекомендуется). Увеличьте файл подкачки: Система > Дополнительные параметры > Память.'
    WarnFgFsr    = 'Генерация кадров работает вместе с апскейлером FSR: выберите FSR.'
    WarnChance   = 'ChanceScale работает с масштабом 0.77 — 0.5; при нативном масштабе картинка будет растянута.'
    KnownBuild   = 'Версия игры не поддерживается: AURA работает только с версией игры b99f876b. Возьмите файлы игры этой версии и выберите exe заново.'
    KnownAmd     = 'Это версия для NVIDIA, а у вас видеокарта AMD. Нужна версия «AURA AMD» (RX 6000 и новее) или «AURA RX 580» (RX 580 / RX 570). RX 5000 и Vega не работают.'
    KnownNv      = 'Ваша видеокарта NVIDIA не поддерживается. Нужна GTX 16xx или RTX. Если карта подходит, обновите драйвер NVIDIA. GTX 10xx и старше не работают.'
    KnownDevice  = 'Видеокарта перестала отвечать (0x887A0005). Нажмите «Исправить NVIDIA (администратор)», обновите драйвер, выключите генерацию кадров. Если повторится, уменьшите stream_budget в options.ini (например, 1800).'
    KnownTitle   = 'Игра не запустилась'
    LaunchFail   = 'Не удалось запустить игру: {0}. Подробности записаны в logs\launcher.log.'
    ProblemTitle = 'Самогон'
}

# Цвета / colours
$cBg     = [Drawing.Color]::FromArgb(34, 21, 12)
$cPanel  = [Drawing.Color]::FromArgb(50, 32, 18)
$cAmber  = [Drawing.Color]::FromArgb(232, 160, 48)
$cCream  = [Drawing.Color]::FromArgb(246, 230, 200)
$cMuted  = [Drawing.Color]::FromArgb(200, 170, 130)
$cWarn   = [Drawing.Color]::FromArgb(255, 170, 90)
$cErr    = [Drawing.Color]::FromArgb(255, 110, 90)
$cOk     = [Drawing.Color]::FromArgb(160, 215, 130)

# Пути пакета / package paths (папка пакета = на уровень выше bin)
$bin        = $PSScriptRoot
$here       = Split-Path -Parent $bin
$logsDir    = Join-Path $here 'logs'
$oldDir     = Join-Path $logsDir 'old'
$playLog    = Join-Path $logsDir 'play.log'
$launcherLog = Join-Path $logsDir 'launcher.log'
$gameFile   = Join-Path $here 'game-dir.txt'
$iniFile    = Join-Path $here 'options.ini'
$auraExe    = Join-Path $bin 'aura.exe'
$diagScript = Join-Path $bin 'aura-diag.ps1'
$fixCmd     = Join-Path $here 'fix-nvidia-crash-ADMIN.cmd'
$readmeFile = Join-Path $here 'README.txt'

# Варианты для списков (значение и подпись стоят в одном порядке)
$FpsValues   = @('30', '40', '60')
$ScaleValues = @('native', '0.77', '0.67', '0.58', '0.5')
$UpValues    = @('off', 'fsr', 'chancescale')
$FgValues    = @('off', 'mvfg', 'xess')

# Пресеты: значения расширенных настроек / preset values
$Presets = @{
    balanced = @{ Fps = '40'; Scale = '0.58'; Upscaler = 'fsr'; FrameGen = 'off'; SoftRt = $false }
    quality  = @{ Fps = '30'; Scale = '0.77'; Upscaler = 'fsr'; FrameGen = 'off'; SoftRt = $false }
    max      = @{ Fps = '60'; Scale = '0.5';  Upscaler = 'fsr'; FrameGen = 'off'; SoftRt = $false }
}

$script:Proc = $null
$script:GamePid = 0
$script:DiagProc = $null
$script:Busy = $false
$script:AdvOpen = $false
$script:Phase = 0.0
$script:PackageOk = (Test-Path -LiteralPath $auraExe)
$script:Expected = $null
$ui = @{}

# ============================================================================
# Служебные функции / helpers
# ============================================================================
function Write-LauncherLog([string]$msg) {
    try {
        if (-not (Test-Path -LiteralPath $logsDir)) { New-Item -ItemType Directory -Force -Path $logsDir | Out-Null }
        $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $msg + "`r`n"
        [IO.File]::AppendAllText($launcherLog, $line, (New-Object Text.UTF8Encoding($false)))
    } catch { }
}

function Show-Message([string]$text, [string]$caption, [string]$icon) {
    $ic = [Windows.Forms.MessageBoxIcon]::Information
    if ($icon -eq 'warn') { $ic = [Windows.Forms.MessageBoxIcon]::Warning }
    if ($icon -eq 'err') { $ic = [Windows.Forms.MessageBoxIcon]::Error }
    [void][Windows.Forms.MessageBox]::Show($text, $caption, [Windows.Forms.MessageBoxButtons]::OK, $ic)
}

function Set-Status([string]$text, [string]$kind) {
    $ui.Status.Text = $text
    $ui.Status.ForeColor = $cCream
    if ($kind -eq 'err') { $ui.Status.ForeColor = $cErr }
    if ($kind -eq 'ok') { $ui.Status.ForeColor = $cOk }
    if ($kind -eq 'warn') { $ui.Status.ForeColor = $cWarn }
}

function Test-ExeFile([string]$p) {
    if (-not $p) { return $false }
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
    return ([IO.Path]::GetExtension($p) -ieq '.exe')
}

function Get-ExpectedExeName {
    # Имя exe берём из скрипта запуска пакета, сами имя в тексте не пишем.
    try {
        $src = Get-Content -LiteralPath (Join-Path $bin 'launch-aura.ps1') -Raw
        $m = [regex]::Match($src, '\$title\s*=\s*Join-Path\s+\$gameDir\s+''([^'']+)''')
        if ($m.Success) { return $m.Groups[1].Value }
    } catch { }
    return $null
}

function Read-SavedGame {
    $res = @{ Folder = ''; Exe = '' }
    if (Test-Path -LiteralPath $gameFile) {
        $lines = @(Get-Content -LiteralPath $gameFile | Where-Object { $_.Trim() -ne '' })
        if ($lines.Count -ge 1) { $res.Folder = $lines[0].Trim() }
        if ($lines.Count -ge 2) { $res.Exe = $lines[1].Trim() }
    }
    return $res
}

function Save-SavedGame([string]$exePath) {
    # Строка 1 — папка игры (её читает старый запуск), строка 2 — полный путь к exe.
    $folder = Split-Path -Parent $exePath
    [IO.File]::WriteAllText($gameFile, ($folder + "`r`n" + $exePath + "`r`n"), (New-Object Text.UTF8Encoding($false)))
}

function Get-StreamBudget {
    $val = 'default'
    if (Test-Path -LiteralPath $iniFile) {
        foreach ($line in Get-Content -LiteralPath $iniFile) {
            $t = ($line -replace '[;#].*$', '').Trim()
            if ($t -match '^stream_budget\s*=\s*(.+)$') { $val = $Matches[1].Trim().ToLowerInvariant() }
        }
    }
    if ($val -notmatch '^(default|[1-9][0-9]{0,6})$') { $val = 'default' }
    return $val
}

function Test-ShaderHeap {
    try {
        $out = (& $auraExe nv-profile 2>$null | Out-String)
        if ($out -match 'aura\.exe: in no profile|aura\.exe: [^\r\n]*512 MiB') { return $S.HeapWarn }
    } catch { Write-LauncherLog ('heap check: ' + $_.Exception.Message) }
    return $null
}

function Test-Memory {
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        $commitGb = [math]::Round($os.TotalVirtualMemorySize / 1MB)
        if ($commitGb -lt 32) { return ($S.MemWarn -f $commitGb) }
    } catch { }
    return $null
}

# ============================================================================
# Выбор режима и сборка команды / choices -> env and command
# ============================================================================
function Get-Choices {
    $c = @{}
    $c.Fps      = $FpsValues[$ui.Fps.SelectedIndex]
    $c.Scale    = $ScaleValues[$ui.Scale.SelectedIndex]
    $c.Upscaler = $UpValues[$ui.Up.SelectedIndex]
    $c.FrameGen = $FgValues[$ui.Fg.SelectedIndex]
    $c.SoftRt   = [bool]$ui.Rt.Checked
    return $c
}

function Set-Choices([hashtable]$c) {
    $ui.Fps.SelectedIndex = [Math]::Max(0, [array]::IndexOf($FpsValues, $c.Fps))
    $ui.Scale.SelectedIndex = [Math]::Max(0, [array]::IndexOf($ScaleValues, $c.Scale))
    $ui.Up.SelectedIndex = [Math]::Max(0, [array]::IndexOf($UpValues, $c.Upscaler))
    $ui.Fg.SelectedIndex = [Math]::Max(0, [array]::IndexOf($FgValues, $c.FrameGen))
    $ui.Rt.Checked = [bool]$c.SoftRt
}

function New-LaunchPlan([string]$gameExe, [hashtable]$c) {
    $e = [ordered]@{}
    $e['LARP_CACHE_DIR'] = Join-Path $here 'cache'
    $e['LARP_DATA_DIR'] = Join-Path $here 'data'
    $e['LARP_FRAME_RATE'] = $c.Fps
    $e['LARP_DLSS_PATH'] = Join-Path $bin 'dlss'
    $e['LARP_FSR_PATH'] = Join-Path $bin 'fsr'
    $e['LARP_DS_TRIGGERS'] = '1'
    $e['LARP_PROMPTS'] = 'auto'
    $e['LARP_TRAINER'] = '1'
    $e['LARP_UPSCALER'] = $c.Upscaler
    $e['LARP_UPSCALER_SCALE'] = $c.Scale
    if ($c.FrameGen -eq 'mvfg') {
        $e['LARP_FRAME_GENERATION'] = '2x'
        $e['LARP_FRAME_GENERATOR'] = 'mvfg'
    } else {
        $e['LARP_FRAME_GENERATION'] = 'off'
    }
    if ($c.FrameGen -eq 'xess') { $e['LARP_XESS_FG'] = '2' }
    if ($c.SoftRt) {
        $e['LARP_SOFT_RT'] = '1'
        $e['LARP_SOFT_RT_MISS'] = '1'
    }
    # Освещение интерьеров без RT (как в пакете)
    $e['LARP_RDNA1_AMBIENT'] = '0.85'
    $e['LARP_RDNA1_AMBIENT_SHADE'] = '0.85,0.35'
    $e['LARP_RDNA1_AMBIENT_REFLECT'] = '1.0'
    # CPU: инструкции AMD консоли
    $e['LARP_SSE4A_PATCH'] = '1'
    $e['LARP_CLZERO_PATCH'] = '1'
    $e['LARP_CLZERO_PTR_LOOP'] = '1'
    $e['LARP_MWAITX_PATCH'] = '1'
    # Потоки и шейдеры
    $e['LARP_WAIT_SPIN_US'] = '50'
    $e['LARP_FRAME_THREAD_PRIORITY'] = '1'
    $e['LARP_AUDIO_DECODE_THREAD'] = '1'
    $e['LARP_PIPELINE_WAIT_MS'] = '12'
    $e['LARP_XESS_PATH'] = Join-Path $bin 'xess'
    $e['LARP_DYN_LOD'] = '15,19,0.5,0.75'
    $e['LARP_ALLOW_NO_RT'] = '1'
    $e['LARP_SHADER_REPLACE'] = Join-Path $bin 'shader-replace-softrt'

    # Команда та же, что у пакета: aura.exe run <exe> --execute --console series-s ... -- -skipToIIS
    $budget = Get-StreamBudget
    $argList = @('run', ('"' + $gameExe + '"'), '--execute', '--console', 'series-s')
    if ($budget -ne 'default') { $argList += @('--stream-budget', $budget) }
    $argList += @('--', '-skipToIIS')
    $line = '"' + $auraExe + '" ' + ($argList -join ' ') + ' > "' + $playLog + '" 2>&1'
    return @{ Env = $e; Line = $line; Game = $gameExe }
}

function Set-GameEnv($envMap) {
    foreach ($item in @(Get-ChildItem env:)) {
        if ($item.Name -like 'LARP_*') { [Environment]::SetEnvironmentVariable($item.Name, $null, 'Process') }
    }
    foreach ($k in $envMap.Keys) { [Environment]::SetEnvironmentVariable($k, [string]$envMap[$k], 'Process') }
}

# ============================================================================
# Понятные причины ошибок / known problems, in plain Russian
# ============================================================================
function Get-KnownProblem([string]$text, [int]$code) {
    if ($text -match '(?m)^build\s+unknown \(') { return $S.KnownBuild }
    if ($text -match '(?m)^gpu\s+[^\r\n]*vendor 0x1002' -or ($text -notmatch '(?m)^gpu\s' -and $text -match 'vendor=0x1002')) { return $S.KnownAmd }
    if ($text -match 'enhanced barriers|host device: unsupported GPU' -or $code -eq 78) { return $S.KnownNv }
    if ($text -match '0x887A0005|device removed') { return $S.KnownDevice }
    return $null
}

# ============================================================================
# Рисунок: самогонный аппарат / the still (GDI+), units in a 100 x 100 box
# ============================================================================
function Draw-Still($g, [double]$x0, [double]$y0, [double]$w, [double]$h, [double]$phase, [bool]$busy) {
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $sx = $w / 100.0
    $sy = $h / 100.0
    $k = [Math]::Min($sx, $sy)
    function Pt([double]$a, [double]$b) { [Drawing.PointF]::new([single]($x0 + $a * $sx), [single]($y0 + $b * $sy)) }
    function Rc([double]$a, [double]$b, [double]$c, [double]$d) { [Drawing.RectangleF]::new([single]($x0 + $a * $sx), [single]($y0 + $b * $sy), [single]($c * $sx), [single]($d * $sy)) }

    $flick = 0.85
    if ($busy) { $flick = 0.8 + 0.2 * [Math]::Sin($phase * 7.0) }
    $brFire  = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(230, 120, 40))
    $brFire2 = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(255, 200, 80))
    $brCopper = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(184, 110, 58))
    $brHi    = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(225, 160, 100))
    $brGlass = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(110, 175, 200, 205))
    $brAmber = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(240, 170, 60))
    $brLiquid = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(205, 135, 45))
    $penDark = [Drawing.Pen]::new([Drawing.Color]::FromArgb(90, 50, 25), [single](1.6 * $k))
    $penTube = [Drawing.Pen]::new([Drawing.Color]::FromArgb(215, 225, 205), [single](2.6 * $k))
    $dropBrushes = @()

    # огонь под аппаратом
    $g.FillEllipse($brFire, (Rc 30 88 40 (9 * $flick)))
    $g.FillEllipse($brFire2, (Rc 40 90 20 (4 * $flick)))
    # куб (кастрюля)
    $g.FillEllipse($brCopper, (Rc 22 50 46 42))
    $g.DrawEllipse($penDark, (Rc 22 50 46 42))
    $g.FillEllipse($brHi, (Rc 30 60 12 7))
    # шея и шлем
    $g.FillPolygon($brCopper, [Drawing.PointF[]]@((Pt 34 56), (Pt 58 56), (Pt 52 38), (Pt 40 38)))
    $g.FillEllipse($brCopper, (Rc 37 30 18 13))
    $g.DrawEllipse($penDark, (Rc 37 30 18 13))
    # трубка (змеевик) к холодильнику
    $g.DrawLines($penTube, [Drawing.PointF[]]@((Pt 46 33), (Pt 62 24), (Pt 78 24), (Pt 80 36)))
    $rBarrel = Rc 72 36 16 28
    $g.FillRectangle($brGlass, $rBarrel)
    $g.DrawRectangle($penTube, $rBarrel.X, $rBarrel.Y, $rBarrel.Width, $rBarrel.Height)
    # носик и приёмная ёмкость (линия капель)
    $g.DrawLine($penTube, (Pt 80 64), (Pt 80 70))
    $rJar = Rc 73 80 14 12
    $g.FillRectangle($brGlass, $rJar)
    $g.FillRectangle($brLiquid, (Rc 73 86 14 6))
    $g.DrawRectangle($penTube, $rJar.X, $rJar.Y, $rJar.Width, $rJar.Height)
    # капли: падают при работе, одна висит в покое
    if ($busy) {
        for ($i = 0; $i -lt 3; $i++) {
            $t = (($phase * 0.6) + ($i / 3.0)) % 1.0
            $alpha = [int](255 * (1.0 - $t * 0.5))
            $br = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb($alpha, 240, 170, 60))
            $dropBrushes += $br
            $g.FillEllipse($br, (Rc 79.5 (70 + $t * 10) 3 4.5))
        }
    } else {
        $g.FillEllipse($brAmber, (Rc 79.5 72 3 4.5))
    }

    foreach ($o in @($brFire, $brFire2, $brCopper, $brHi, $brGlass, $brAmber, $brLiquid, $penDark, $penTube) + $dropBrushes) { $o.Dispose() }
}

# ============================================================================
# Прогресс из журнала / progress from the log
# ============================================================================
function Read-LogPercent {
    if (-not (Test-Path -LiteralPath $playLog)) { return $null }
    $lines = @()
    try { $lines = @(Get-Content -LiteralPath $playLog -Tail 80 -ErrorAction Stop) } catch { return $null }
    $pct = $null
    foreach ($ln in $lines) {
        $clean = $ln -replace '\x1b\[[0-9;]*m', ''
        foreach ($mm in [regex]::Matches($clean, '(\d{1,3}(?:[.,]\d)?)\s?%')) {
            $v = [double]($mm.Groups[1].Value -replace ',', '.')
            if ($v -ge 0 -and $v -le 100) { $pct = $v }
        }
    }
    return $pct
}

function Set-BusyState([bool]$on) {
    $script:Busy = $on
    $ui.Run.Enabled = ((-not $on) -and $script:PackageOk -and (Test-ExeFile (Get-ExePath)))
    $ui.Pick.Enabled = (-not $on)
}

function Get-ExePath {
    return $ui.File.Text.Trim().Trim('"')
}

function Update-Warnings {
    $msgs = @()
    $exe = Get-ExePath
    $okFile = Test-ExeFile $exe
    if (-not $okFile) {
        if ($exe -eq '') { $msgs += $S.NoFile } else { $msgs += $S.NotExe }
    } elseif ($script:Expected -and ([IO.Path]::GetFileName($exe) -ine $script:Expected)) {
        $msgs += $S.NameWarn
    }
    $c = Get-Choices
    if ($c.FrameGen -ne 'off' -and $c.Upscaler -ne 'fsr' -and $c.FrameGen -ne 'xess') { $msgs += $S.WarnFgFsr }
    if ($c.Upscaler -eq 'chancescale' -and $c.Scale -eq 'native') { $msgs += $S.WarnChance }
    $ui.Warn.Text = ($msgs -join ' ')
    $ui.Warn.ForeColor = $cWarn
    $ui.Run.Enabled = ($okFile -and (-not $script:Busy) -and $script:PackageOk)
}

function Set-Preset([string]$name) {
    $p = $Presets[$name]
    $c = @{ Fps = $p.Fps; Scale = $p.Scale; Upscaler = $p.Upscaler; FrameGen = $p.FrameGen; SoftRt = $p.SoftRt }
    Set-Choices $c
    Update-Warnings
}

function Update-Layout {
    $expanded = $script:AdvOpen
    $shift = 0
    if (-not $expanded) { $shift = -210 }
    foreach ($ctl in $ui.Lower) { $ctl.Top = [int]$ctl.Tag + $shift }
    if ($expanded) { $ui.Adv.Text = $S.AdvHide } else { $ui.Adv.Text = $S.AdvShow }
    $h = 800
    if (-not $expanded) { $h = 590 }
    $ui.Form.ClientSize = [Drawing.Size]::new(900, $h)
}

# ============================================================================
# Запуск и завершение / start and finish
# ============================================================================
function Start-Game {
    $exe = Get-ExePath
    if (-not (Test-ExeFile $exe)) { Set-Status $S.NotExe 'err'; return }
    if (-not $script:PackageOk) { Set-Status $S.MissingAura 'err'; return }
    Save-SavedGame $exe
    $heap = Test-ShaderHeap
    $mem = Test-Memory
    $c = Get-Choices
    $plan = New-LaunchPlan $exe $c
    if (-not (Test-Path -LiteralPath $oldDir)) { New-Item -ItemType Directory -Force -Path $oldDir | Out-Null }
    Set-GameEnv $plan.Env
    Write-LauncherLog ('start: ' + $plan.Line)
    try {
        $script:Proc = Start-Process -FilePath $env:ComSpec -ArgumentList ('/d /s /c "' + $plan.Line + '"') -NoNewWindow -PassThru
        # Без обращения к Handle код выхода потом не читается (PowerShell 5.1)
        $null = $script:Proc.Handle
    } catch {
        Write-LauncherLog ('start failed: ' + $_.Exception.Message)
        Show-Message ($S.LaunchFail -f $_.Exception.Message) $S.ProblemTitle 'err'
        return
    }
    $script:GamePid = 0
    $warn = @()
    if ($heap) { $warn += $heap }
    if ($mem) { $warn += $mem }
    $ui.Warn.Text = ($warn -join ' ')
    $ui.Warn.ForeColor = $cWarn
    $ui.Progress.Style = [Windows.Forms.ProgressBarStyle]::Marquee
    Set-Status $S.Starting 'info'
    Set-BusyState $true
}

function Finish-Game {
    $code = $script:Proc.ExitCode
    $script:Proc = $null
    $script:GamePid = 0
    $kept = Join-Path $oldDir ('play-samogon-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
    $text = ''
    try {
        if (Test-Path -LiteralPath $playLog) {
            Copy-Item -LiteralPath $playLog -Destination $kept
            $text = [IO.File]::ReadAllText($kept)
            $text = $text -replace '\x1b\[[0-9;]*m', ''
        }
    } catch { Write-LauncherLog ('log copy: ' + $_.Exception.Message) }
    Write-LauncherLog ('exit ' + $code + ', log ' + $kept)
    $problem = Get-KnownProblem $text $code
    $ui.Progress.Style = [Windows.Forms.ProgressBarStyle]::Continuous
    $ui.Progress.Value = 0
    Set-BusyState $false
    if ($problem) {
        Set-Status $S.ErrShort 'err'
        Show-Message $problem $S.KnownTitle 'err'
    } elseif ($code -ne 0) {
        Set-Status ($S.ExitCodeMsg -f $code) 'err'
        Show-Message ($S.ExitCodeMsg -f $code) $S.ProblemTitle 'err'
    } else {
        Set-Status $S.Done 'ok'
    }
}

function Update-Progress {
    if ($script:Proc) {
        if ($script:Proc.HasExited) {
            Finish-Game
        } else {
            if ($script:GamePid -eq 0) {
                try {
                    $g = Get-CimInstance Win32_Process -Filter ("ParentProcessId=" + $script:Proc.Id + " AND Name='aura.exe'") -ErrorAction SilentlyContinue
                    if ($g) {
                        $script:GamePid = [int]$g.ProcessId
                        try { (Get-Process -Id $script:GamePid).PriorityClass = [Diagnostics.ProcessPriorityClass]::AboveNormal } catch { }
                    }
                } catch { }
            }
            $pct = Read-LogPercent
            if ($null -ne $pct -and $pct -lt 100) {
                $ui.Progress.Style = [Windows.Forms.ProgressBarStyle]::Continuous
                $ui.Progress.Value = [int]([Math]::Round($pct * 10))
                Set-Status ($S.Compiling -f ([Math]::Round($pct, 1))) 'info'
            } elseif ($script:GamePid -ne 0) {
                $ui.Progress.Style = [Windows.Forms.ProgressBarStyle]::Continuous
                $ui.Progress.Value = 1000
                Set-Status $S.Running 'ok'
            } else {
                $ui.Progress.Style = [Windows.Forms.ProgressBarStyle]::Marquee
                Set-Status $S.Starting 'info'
            }
        }
    }
    if ($script:DiagProc -and $script:DiagProc.HasExited) {
        $script:DiagProc = $null
        $zip = Get-ChildItem -Path $here, $logsDir -Filter '*.zip' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($zip) {
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"' + $zip.FullName + '"')
            Set-Status $S.DiagDone 'ok'
        } else {
            Set-Status $S.DiagNoZip 'warn'
        }
        $ui.Diag.Enabled = $true
    }
}

function Invoke-Diag {
    if (-not (Test-Path -LiteralPath $diagScript)) { Set-Status $S.DiagMissing 'warn'; return }
    try {
        $script:DiagProc = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $diagScript + '"'), '-PackageRoot', ('"' + $here + '"')) -PassThru
        $ui.Diag.Enabled = $false
        Set-Status $S.DiagWait 'info'
    } catch { Write-LauncherLog ('diag: ' + $_.Exception.Message); Set-Status $S.DiagMissing 'warn' }
}

function Invoke-Fix {
    $ans = [Windows.Forms.MessageBox]::Show($S.FixConfirm, $S.Title, [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question)
    if ($ans -ne [Windows.Forms.DialogResult]::Yes) { return }
    if (-not (Test-Path -LiteralPath $fixCmd)) { Set-Status ($S.FixFail -f ($S.NotExe)) 'err'; return }
    try {
        Start-Process -FilePath $fixCmd -Verb RunAs
        Write-LauncherLog 'fix nvidia: started (elevated)'
    } catch {
        Write-LauncherLog ('fix nvidia: ' + $_.Exception.Message)
        Set-Status ($S.FixFail -f $_.Exception.Message) 'err'
    }
}

function Set-FormValues([hashtable]$cfg) {
    $name = 'balanced'
    if ($cfg.ContainsKey('Preset')) { $name = [string]$cfg.Preset }
    switch ($name) {
        'quality' { $ui.RQual.Checked = $true }
        'max'     { $ui.RMax.Checked = $true }
        default   { $ui.RBal.Checked = $true; $name = 'balanced' }
    }
    Set-Preset $name
    if ($cfg.ContainsKey('Game')) { $ui.File.Text = [string]$cfg.Game }
    Update-Warnings
}

# ============================================================================
# Окно / the window
# ============================================================================
function New-MainForm {
    $form = New-Object Windows.Forms.Form
    $form.Text = $S.Title + ' — AURA'
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedSingle'
    $form.MaximizeBox = $false
    $form.BackColor = $cBg
    $form.ForeColor = $cCream
    $form.Font = [Drawing.Font]::new('Segoe UI', 10)
    $form.ClientSize = [Drawing.Size]::new(900, 800)
    $form.AcceptButton = $null
    $ui.Form = $form

    # шапка / header
    $hdr = New-Object Windows.Forms.Panel
    $hdr.Location = [Drawing.Point]::new(0, 0)
    $hdr.Size = [Drawing.Size]::new(900, 120)
    $hdr.Add_Paint({
        param($snd, $ea)
        $g = $ea.Graphics
        $rect = [Drawing.Rectangle]::new(0, 0, 900, 120)
        $br = New-Object Drawing.Drawing2D.LinearGradientBrush($rect, [Drawing.Color]::FromArgb(78, 46, 22), $cBg, [Drawing.Drawing2D.LinearGradientMode]::Vertical)
        $g.FillRectangle($br, $rect)
        $br.Dispose()
        $g.TextRenderingHint = [Drawing.Text.TextRenderingHint]::AntiAlias
        $fTitle = [Drawing.Font]::new('Segoe UI', 28, [Drawing.FontStyle]::Bold)
        $fSub = [Drawing.Font]::new('Segoe UI', 10.5)
        $bAmber = [Drawing.SolidBrush]::new($cAmber)
        $bCream = [Drawing.SolidBrush]::new($cCream)
        $g.DrawString($S.Title, $fTitle, $bAmber, [single]26, [single]18)
        $g.DrawString($S.Subtitle, $fSub, $bCream, [Drawing.RectangleF]::new([single]30, [single]74, [single]680, [single]36))
        $fTitle.Dispose(); $fSub.Dispose(); $bAmber.Dispose(); $bCream.Dispose()
        Draw-Still $g 770 5 110 110 $script:Phase $false
    })
    $form.Controls.Add($hdr)

    # шаг 1: файл игры / step 1
    $lbl1 = New-Object Windows.Forms.Label
    $lbl1.Text = $S.Step1
    $lbl1.Location = [Drawing.Point]::new(30, 134)
    $lbl1.Size = [Drawing.Size]::new(400, 24)
    $lbl1.Font = [Drawing.Font]::new('Segoe UI', 12, [Drawing.FontStyle]::Bold)
    $lbl1.ForeColor = $cAmber
    $form.Controls.Add($lbl1)

    $ui.File = New-Object Windows.Forms.TextBox
    $ui.File.Location = [Drawing.Point]::new(30, 162)
    $ui.File.Size = [Drawing.Size]::new(640, 28)
    $ui.File.Font = [Drawing.Font]::new('Segoe UI', 11)
    $ui.File.BackColor = $cPanel
    $ui.File.ForeColor = $cCream
    $ui.File.BorderStyle = 'FixedSingle'
    $ui.File.Add_TextChanged({ Update-Warnings })
    $form.Controls.Add($ui.File)

    $ui.Pick = New-Object Windows.Forms.Button
    $ui.Pick.Text = $S.PickFile
    $ui.Pick.Location = [Drawing.Point]::new(685, 160)
    $ui.Pick.Size = [Drawing.Size]::new(185, 32)
    $ui.Pick.FlatStyle = 'Flat'
    $ui.Pick.FlatAppearance.BorderColor = $cAmber
    $ui.Pick.BackColor = $cPanel
    $ui.Pick.ForeColor = $cCream
    $ui.Pick.Add_Click({
        $dlg = New-Object Windows.Forms.OpenFileDialog
        $dlg.Title = $S.FilePick
        $dlg.Filter = $S.FileFilter
        $cur = Get-ExePath
        if ($cur -and (Test-Path -LiteralPath (Split-Path -Parent $cur))) { $dlg.InitialDirectory = (Split-Path -Parent $cur) }
        if ($dlg.ShowDialog($ui.Form) -eq [Windows.Forms.DialogResult]::OK) {
            $ui.File.Text = $dlg.FileName
            if (Test-ExeFile $dlg.FileName) { Save-SavedGame $dlg.FileName }
        }
        $dlg.Dispose()
    })
    $form.Controls.Add($ui.Pick)

    $ui.Warn = New-Object Windows.Forms.Label
    $ui.Warn.Location = [Drawing.Point]::new(30, 196)
    $ui.Warn.Size = [Drawing.Size]::new(840, 26)
    $ui.Warn.ForeColor = $cWarn
    $ui.Warn.Font = [Drawing.Font]::new('Segoe UI', 9.5)
    $form.Controls.Add($ui.Warn)

    # шаг 2: режим / step 2
    $lbl2 = New-Object Windows.Forms.Label
    $lbl2.Text = $S.Step2
    $lbl2.Location = [Drawing.Point]::new(30, 228)
    $lbl2.Size = [Drawing.Size]::new(400, 24)
    $lbl2.Font = [Drawing.Font]::new('Segoe UI', 12, [Drawing.FontStyle]::Bold)
    $lbl2.ForeColor = $cAmber
    $form.Controls.Add($lbl2)

    $radioFont = [Drawing.Font]::new('Segoe UI', 13, [Drawing.FontStyle]::Bold)
    $descFont = [Drawing.Font]::new('Segoe UI', 9.5)
    $ui.RBal = New-Object Windows.Forms.RadioButton
    $ui.RBal.Text = $S.ModeBal
    $ui.RBal.Location = [Drawing.Point]::new(30, 258)
    $ui.RBal.Size = [Drawing.Size]::new(270, 30)
    $ui.RBal.Font = $radioFont
    $ui.RBal.ForeColor = $cCream
    $ui.RBal.Checked = $true
    $ui.RBal.Add_CheckedChanged({ if ($ui.RBal.Checked) { Set-Preset 'balanced' } })
    $ui.RQual = New-Object Windows.Forms.RadioButton
    $ui.RQual.Text = $S.ModeQual
    $ui.RQual.Location = [Drawing.Point]::new(315, 258)
    $ui.RQual.Size = [Drawing.Size]::new(270, 30)
    $ui.RQual.Font = $radioFont
    $ui.RQual.ForeColor = $cCream
    $ui.RQual.Add_CheckedChanged({ if ($ui.RQual.Checked) { Set-Preset 'quality' } })
    $ui.RMax = New-Object Windows.Forms.RadioButton
    $ui.RMax.Text = $S.ModeMax
    $ui.RMax.Location = [Drawing.Point]::new(600, 258)
    $ui.RMax.Size = [Drawing.Size]::new(270, 30)
    $ui.RMax.Font = $radioFont
    $ui.RMax.ForeColor = $cCream
    $ui.RMax.Add_CheckedChanged({ if ($ui.RMax.Checked) { Set-Preset 'max' } })
    foreach ($r in @($ui.RBal, $ui.RQual, $ui.RMax)) { $form.Controls.Add($r) }

    $descs = @(@($S.ModeBalDesc, 30), @($S.ModeQualDesc, 315), @($S.ModeMaxDesc, 600))
    foreach ($d in $descs) {
        $dl = New-Object Windows.Forms.Label
        $dl.Text = $d[0]
        $dl.Location = [Drawing.Point]::new($d[1], 292)
        $dl.Size = [Drawing.Size]::new(270, 36)
        $dl.Font = $descFont
        $dl.ForeColor = $cMuted
        $form.Controls.Add($dl)
    }

    $ui.Adv = New-Object Windows.Forms.Button
    $ui.Adv.Text = $S.AdvShow
    $ui.Adv.Location = [Drawing.Point]::new(30, 340)
    $ui.Adv.Size = [Drawing.Size]::new(300, 32)
    $ui.Adv.FlatStyle = 'Flat'
    $ui.Adv.FlatAppearance.BorderSize = 0
    $ui.Adv.ForeColor = $cAmber
    $ui.Adv.TextAlign = 'MiddleLeft'
    $ui.Adv.Add_Click({
        $script:AdvOpen = -not $script:AdvOpen
        $ui.AdvPanel.Visible = $script:AdvOpen
        Update-Layout
    })
    $form.Controls.Add($ui.Adv)

    # расширенные настройки / advanced panel
    $ui.AdvPanel = New-Object Windows.Forms.Panel
    $ui.AdvPanel.Location = [Drawing.Point]::new(30, 380)
    $ui.AdvPanel.Size = [Drawing.Size]::new(840, 200)
    $ui.AdvPanel.BackColor = $cPanel
    $ui.AdvPanel.Visible = $false
    $form.Controls.Add($ui.AdvPanel)

    $rowY = @(14, 54, 94, 134)
    $rowLbl = @($S.LblFps, $S.LblScale, $S.LblUp, $S.LblFg)
    for ($i = 0; $i -lt 4; $i++) {
        $l = New-Object Windows.Forms.Label
        $l.Text = $rowLbl[$i]
        $l.Location = [Drawing.Point]::new(16, ($rowY[$i] + 4))
        $l.Size = [Drawing.Size]::new(170, 24)
        $l.ForeColor = $cCream
        $ui.AdvPanel.Controls.Add($l)
    }
    $ui.Fps = New-Object Windows.Forms.ComboBox
    $ui.Fps.DropDownStyle = 'DropDownList'
    $ui.Fps.Location = [Drawing.Point]::new(200, 12)
    $ui.Fps.Size = [Drawing.Size]::new(180, 28)
    $ui.Fps.Items.AddRange(@('30 FPS', '40 FPS', '60 FPS'))
    $ui.Scale = New-Object Windows.Forms.ComboBox
    $ui.Scale.DropDownStyle = 'DropDownList'
    $ui.Scale.Location = [Drawing.Point]::new(200, 52)
    $ui.Scale.Size = [Drawing.Size]::new(380, 28)
    $ui.Scale.Items.AddRange([object[]]$S.ScaleLabels)
    $ui.Up = New-Object Windows.Forms.ComboBox
    $ui.Up.DropDownStyle = 'DropDownList'
    $ui.Up.Location = [Drawing.Point]::new(200, 92)
    $ui.Up.Size = [Drawing.Size]::new(380, 28)
    $ui.Up.Items.AddRange([object[]]$S.UpLabels)
    $ui.Fg = New-Object Windows.Forms.ComboBox
    $ui.Fg.DropDownStyle = 'DropDownList'
    $ui.Fg.Location = [Drawing.Point]::new(200, 132)
    $ui.Fg.Size = [Drawing.Size]::new(380, 28)
    $ui.Fg.Items.AddRange([object[]]$S.FgLabels)
    foreach ($cb in @($ui.Fps, $ui.Scale, $ui.Up, $ui.Fg)) {
        $cb.BackColor = $cBg
        $cb.ForeColor = $cCream
        $cb.Add_SelectedIndexChanged({ Update-Warnings })
        $ui.AdvPanel.Controls.Add($cb)
    }
    $fgNote = New-Object Windows.Forms.Label
    $fgNote.Text = $S.FgNote
    $fgNote.Location = [Drawing.Point]::new(600, 136)
    $fgNote.Size = [Drawing.Size]::new(230, 40)
    $fgNote.ForeColor = $cMuted
    $fgNote.Font = $descFont
    $ui.AdvPanel.Controls.Add($fgNote)
    $ui.Rt = New-Object Windows.Forms.CheckBox
    $ui.Rt.Text = $S.LblRt
    $ui.Rt.Location = [Drawing.Point]::new(16, 170)
    $ui.Rt.Size = [Drawing.Size]::new(810, 24)
    $ui.Rt.ForeColor = $cCream
    $ui.Rt.Checked = $false
    $ui.AdvPanel.Controls.Add($ui.Rt)

    # нижняя часть (сдвигается, когда расширенные скрыты) / lower part
    $ui.Lower = @()
    $ui.Run = New-Object Windows.Forms.Button
    $ui.Run.Text = $S.RunBtn
    $ui.Run.Location = [Drawing.Point]::new(30, 600)
    $ui.Run.Size = [Drawing.Size]::new(840, 66)
    $ui.Run.Font = [Drawing.Font]::new('Segoe UI', 20, [Drawing.FontStyle]::Bold)
    $ui.Run.FlatStyle = 'Flat'
    $ui.Run.FlatAppearance.BorderSize = 0
    $ui.Run.BackColor = $cAmber
    $ui.Run.ForeColor = [Drawing.Color]::FromArgb(34, 21, 12)
    $ui.Run.Add_Click({ Start-Game })
    $form.Controls.Add($ui.Run)
    $form.AcceptButton = $ui.Run
    $ui.Lower += $ui.Run

    $ui.Status = New-Object Windows.Forms.Label
    $ui.Status.Location = [Drawing.Point]::new(30, 674)
    $ui.Status.Size = [Drawing.Size]::new(725, 44)
    $ui.Status.Font = [Drawing.Font]::new('Segoe UI', 11)
    $ui.Status.ForeColor = $cCream
    $form.Controls.Add($ui.Status)
    $ui.Lower += $ui.Status

    $ui.Progress = New-Object Windows.Forms.ProgressBar
    $ui.Progress.Location = [Drawing.Point]::new(30, 722)
    $ui.Progress.Size = [Drawing.Size]::new(725, 14)
    $ui.Progress.Minimum = 0
    $ui.Progress.Maximum = 1000
    $ui.Progress.Style = 'Continuous'
    $form.Controls.Add($ui.Progress)
    $ui.Lower += $ui.Progress

    $btnFont = [Drawing.Font]::new('Segoe UI', 10)
    $ui.Diag = New-Object Windows.Forms.Button
    $ui.Diag.Text = $S.DiagBtn
    $ui.Diag.Location = [Drawing.Point]::new(30, 748)
    $ui.Diag.Size = [Drawing.Size]::new(150, 34)
    $ui.Diag.Add_Click({ Invoke-Diag })
    $ui.Logs = New-Object Windows.Forms.Button
    $ui.Logs.Text = $S.LogsBtn
    $ui.Logs.Location = [Drawing.Point]::new(190, 748)
    $ui.Logs.Size = [Drawing.Size]::new(150, 34)
    $ui.Logs.Add_Click({
        if (-not (Test-Path -LiteralPath $logsDir)) { New-Item -ItemType Directory -Force -Path $logsDir | Out-Null }
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $logsDir + '"')
    })
    $ui.Help = New-Object Windows.Forms.Button
    $ui.Help.Text = $S.HelpBtn
    $ui.Help.Location = [Drawing.Point]::new(350, 748)
    $ui.Help.Size = [Drawing.Size]::new(110, 34)
    $ui.Help.Add_Click({
        if (Test-Path -LiteralPath $readmeFile) { Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $readmeFile + '"') }
        else { Set-Status $S.HelpMissing 'warn' }
    })
    $ui.Fix = New-Object Windows.Forms.Button
    $ui.Fix.Text = $S.FixBtn
    $ui.Fix.Location = [Drawing.Point]::new(470, 748)
    $ui.Fix.Size = [Drawing.Size]::new(280, 34)
    $ui.Fix.Add_Click({ Invoke-Fix })
    foreach ($b in @($ui.Diag, $ui.Logs, $ui.Help, $ui.Fix)) {
        $b.FlatStyle = 'Flat'
        $b.FlatAppearance.BorderColor = $cMuted
        $b.BackColor = $cPanel
        $b.ForeColor = $cCream
        $b.Font = $btnFont
        $form.Controls.Add($b)
        $ui.Lower += $b
    }

    # уголок: анимированный самогон во время прогрева / corner still
    $ui.Corner = New-Object Windows.Forms.Panel
    $ui.Corner.Location = [Drawing.Point]::new(770, 674)
    $ui.Corner.Size = [Drawing.Size]::new(110, 110)
    $ui.Corner.BackColor = $cPanel
    $ui.Corner.Add_Paint({
        param($snd, $ea)
        Draw-Still $ea.Graphics 4 4 102 102 $script:Phase $script:Busy
    })
    $form.Controls.Add($ui.Corner)
    $ui.Lower += $ui.Corner

    foreach ($ctl in $ui.Lower) { $ctl.Tag = $ctl.Top }

    # двойная буферизация, чтобы анимация не мигала
    foreach ($p in @($hdr, $ui.Corner)) {
        $prop = $p.GetType().GetProperty('DoubleBuffered', [Reflection.BindingFlags]'NonPublic,Instance')
        if ($prop) { $prop.SetValue($p, $true, $null) }
    }

    # таймеры / timers
    $ui.AnimTimer = New-Object Windows.Forms.Timer
    $ui.AnimTimer.Interval = 60
    $ui.AnimTimer.Add_Tick({
        $script:Phase += 0.06
        if ($script:Phase -gt 1000) { $script:Phase = 0.0 }
        $ui.Corner.Invalidate()
    })
    $ui.AnimTimer.Start()

    $ui.PollTimer = New-Object Windows.Forms.Timer
    $ui.PollTimer.Interval = 1000
    $ui.PollTimer.Add_Tick({ Update-Progress })
    $ui.PollTimer.Start()

    $form.Add_FormClosing({
        $ui.AnimTimer.Stop()
        $ui.PollTimer.Stop()
        if ($script:Proc) { Write-LauncherLog 'launcher closed while the game runs; the game keeps running' }
    })
    return $form
}

# ============================================================================
# Главный поток / main
# ============================================================================
try {
    $script:Expected = Get-ExpectedExeName
    $form = New-MainForm
    Update-Layout

    if (-not $script:PackageOk) {
        Set-Status $S.MissingAura 'err'
        $ui.Run.Enabled = $false
    }

    $saved = Read-SavedGame
    $pre = ''
    if ($saved.Exe -and (Test-ExeFile $saved.Exe)) { $pre = $saved.Exe }
    elseif ($saved.Folder -and $script:Expected -and (Test-ExeFile (Join-Path $saved.Folder $script:Expected))) { $pre = Join-Path $saved.Folder $script:Expected }
    elseif ($saved.Folder) { $pre = $saved.Folder }

    if ($SelfTest) {
        # Проверка без интерфейса: фейковая конфигурация, снимок окна, команда и env
        Set-FormValues @{ Game = 'C:\Fake\test.exe'; Preset = 'quality' }
        $form.Show()
        $form.Refresh()
        [Windows.Forms.Application]::DoEvents()
        $shot = $ScreenshotPath
        if (-not $shot) { $shot = Join-Path $logsDir 'selftest.png' }
        $w = $form.ClientSize.Width
        $h = $form.ClientSize.Height
        $bmp = New-Object Drawing.Bitmap($w, $h)
        $form.DrawToBitmap($bmp, [Drawing.Rectangle]::new(0, 0, $w, $h))
        $bmp.Save($shot, [Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()
        $form.Hide()
        $plan = New-LaunchPlan 'C:\Fake\test.exe' (Get-Choices)
        Write-Output ('SCREENSHOT: ' + $shot)
        Write-Output ('COMMAND: ' + $plan.Line)
        foreach ($k in $plan.Env.Keys) { Write-Output ('ENV: ' + $k + '=' + $plan.Env[$k]) }
        $form.Dispose()
        exit 0
    }

    Set-FormValues @{ Game = $pre; Preset = 'balanced' }
    [void][Windows.Forms.Application]::EnableVisualStyles()
    [void]$form.ShowDialog()
    exit 0
} catch {
    try { Write-LauncherLog ('error: ' + $_.Exception.ToString()) } catch { }
    if ($SelfTest) { Write-Output ('SELFTEST ERROR: ' + $_.Exception.Message); exit 1 }
    try { Show-Message ($S.LaunchFail -f $_.Exception.Message) $S.ProblemTitle 'err' } catch { }
    exit 1
}
