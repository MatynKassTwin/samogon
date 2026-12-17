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
# Программа сама считает координаты в пикселях, без растягивания Windows (иначе при 125/150% окно выходит за экран)
Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class SamogonDpi {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
'@
[void][SamogonDpi]::SetProcessDPIAware()

# ============================================================================
# ВСЕ ТЕКСТЫ / ALL TEXT (меняйте здесь, интерфейс читает отсюда)
# ============================================================================
$S = @{
    Title        = 'Самогон'
    Subtitle     = 'Запуск AURA в одно нажатие: выберите файл игры и режим.'
    Step1        = '1. Файл игры'
    PickFile     = 'Выбрать...'
    FilePick     = 'Выберите exe-файл игры'
    FileFilter   = 'Исполняемый файл игры (*.exe)|*.exe'
    NoFile       = 'Укажите файл игры: нажмите «Выбрать...» и найдите exe-файл игры.'
    NotExe       = 'Файл не найден или это не .exe. Выберите exe-файл игры.'
    NameWarn     = 'Имя файла не совпадает с exe из пакета. Игра запустится, но aura.cmd будет использовать прежний файл.'
    PathEnc      = 'Путь к игре содержит символы, которые aura.cmd не читает. Перенесите игру в папку с латинскими именами.'
    UiError      = 'Ошибка в окне: {0}. Подробности записаны в logs\launcher.log.'
    Step2        = '2. Режим'
    ModeBal      = 'Сбалансировано'
    ModeBalDesc  = 'Рекомендуется: картинка и плавность.'
    ModeQual     = 'Качество'
    ModeQualDesc = 'Самая красивая картинка, FPS ниже.'
    ModeMax      = 'Максимум FPS'
    ModeMaxDesc  = 'Самый высокий FPS, картинка чуть проще.'
    AdvShow      = 'Расширенные настройки  ▼'
    AdvHide      = 'Расширенные настройки  ▲'
    LblFps       = 'Целевой FPS'
    LblScale     = 'Масштаб рендера'
    LblUp        = 'Апскейлер'
    LblFg        = 'Генерация кадров'
    LblRt        = 'Трассировка лучей программно (медленно; для GTX 16xx; по умолчанию выключена)'
    FgNote       = 'Генератор AURA и FSR-генерация работают с апскейлером FSR.'
    ScaleLabels  = @('Нативный (1.0, самый тяжёлый)', '0.77 (ультра качество)', '0.67 (качество)', '0.58 (баланс)', '0.5 (производительность)')
    UpLabels     = @('Выключен', 'FSR', 'ChanceScale (нужна модель)')
    FgLabels     = @('Выключена', 'Генератор AURA (MVFG)', 'XeSS (нужны файлы в bin\xess)')
    FpsLabels    = @('30 FPS', '40 FPS', '60 FPS')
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
    HelpTitle    = 'Как пользоваться Самогоном'
    HelpText     = "1. Нажмите «Выбрать...» и укажите exe-файл игры. Программа запомнит его.`r`n2. Выберите режим. «Сбалансировано» рекомендуется. «Качество» даёт самую красивую картинку, FPS ниже. «Максимум FPS» даёт самый плавный ход, картинка чуть проще.`r`n3. Нажмите «Запустить». Первый запуск долго перегоняет шейдеры, это нормально.`r`n`r`nЕсли игра закрылась с ошибкой, нажмите «Собрать отчёт» и отправьте архив автору.`r`n«Исправить NVIDIA» нужно один раз и только на видеокарте NVIDIA. Программа попросит права администратора.`r`n«Открыть логи» показывает папку с журналами."
    FixBtn       = 'Исправить NVIDIA (администратор)'
    FixConfirm   = 'Программа попросит права администратора и поднимет лимит памяти шейдеров NVIDIA до 1024 МБ (один раз). Продолжить?'
    FixFail      = 'Не удалось запустить исправление: {0}. Щёлкните правой кнопкой по fix-nvidia-crash-ADMIN.cmd и выберите «Запуск от имени администратора».'
    FixMissing   = 'Скрипт исправления (fix-nvidia-crash-ADMIN.cmd) не найден в пакете. Возьмите пакет с новой версией.'
    MissingFiles = 'В пакете не хватает файлов: {0}. Распакуйте пакет целиком и запустите Samogon.cmd снова.'
    DiagMissing  = 'Скрипт отчёта (aura-diag.ps1) не найден в пакете. Возьмите пакет с новой версией.'
    DiagWait     = 'Собираю отчёт в отдельном окне...'
    DiagDone     = 'Отчёт готов: открыта папка с архивом.'
    DiagNoZip    = 'Отчёт собран, но архив не найден. Откройте папку logs.'
    MissingAura  = 'Не найден aura.exe в папке bin. Распакуйте пакет целиком.'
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

# Цвета / colours (тёплый коричневый фон, янтарные акценты)
$cBg       = [Drawing.Color]::FromArgb(34, 21, 12)
$cBgTop    = [Drawing.Color]::FromArgb(40, 24, 13)
$cPanel    = [Drawing.Color]::FromArgb(54, 34, 19)
$cPanelHi  = [Drawing.Color]::FromArgb(76, 48, 27)
$cPanelDn  = [Drawing.Color]::FromArgb(40, 25, 14)
$cBorder   = [Drawing.Color]::FromArgb(112, 74, 40)
$cTrack    = [Drawing.Color]::FromArgb(64, 41, 23)
$cAmber    = [Drawing.Color]::FromArgb(232, 160, 48)
$cAmberHi  = [Drawing.Color]::FromArgb(246, 182, 84)
$cAmberLo  = [Drawing.Color]::FromArgb(196, 126, 30)
$cDim      = [Drawing.Color]::FromArgb(92, 62, 34)
$cCream    = [Drawing.Color]::FromArgb(246, 230, 200)
$cMuted    = [Drawing.Color]::FromArgb(200, 170, 130)
$cWarn     = [Drawing.Color]::FromArgb(255, 170, 90)
$cErr      = [Drawing.Color]::FromArgb(255, 110, 90)
$cOk       = [Drawing.Color]::FromArgb(160, 215, 130)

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
$script:DiagStart = [datetime]::MinValue
$script:Applying = $false
$script:SyncingRadio = $false
$script:Busy = $false
$script:AdvOpen = $false
$script:Phase = 0.0
$script:ProgVal = 0
$script:ProgMarq = $false
$script:PackageOk = (Test-Path -LiteralPath $auraExe)
$script:Expected = $null
$script:RunWarns = @()
$script:HeapProc = $null
$script:HeapOut = ''
$script:HeapErr = ''
$script:HeapStart = [datetime]::MinValue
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

# Обёртка обработчика: исключение не уходит в окно WinForms, а пишется в журнал и показывается по-русски
function Invoke-Safe([scriptblock]$action) {
    try { & $action }
    catch {
        Write-LauncherLog ('ui error: ' + $_.Exception.ToString())
        try { Set-Status ($S.UiError -f $_.Exception.Message) 'err' } catch { }
        try { Show-Message ($S.UiError -f $_.Exception.Message) $S.ProblemTitle 'err' } catch { }
    }
}

# Тёмная полоса заголовка окна (DWM): Windows 10 1809+ и Windows 11; на старых системах просто не меняется
function Set-DarkTitle([IntPtr]$h) {
    try {
        if (-not ('SamogonDwm' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class SamogonDwm {
    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
}
'@
        }
        $dark = 1
        [void][SamogonDwm]::DwmSetWindowAttribute($h, 20, [ref]$dark, 4)
        $cap = [int]($cBg.R + $cBg.G * 256 + $cBg.B * 65536)
        [void][SamogonDwm]::DwmSetWindowAttribute($h, 35, [ref]$cap, 4)
        $txt = [int]($cCream.R + $cCream.G * 256 + $cCream.B * 65536)
        [void][SamogonDwm]::DwmSetWindowAttribute($h, 36, [ref]$txt, 4)
    } catch { Write-LauncherLog ('dark title: ' + $_.Exception.Message) }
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
        # файл в ANSI (системная кодировка): так его читает aura.cmd через Get-Content без кодировки
        $lines = @([IO.File]::ReadAllLines($gameFile, [Text.Encoding]::Default) | Where-Object { $_.Trim() -ne '' })
        if ($lines.Count -ge 1) { $res.Folder = $lines[0].Trim() }
        if ($lines.Count -ge 2) { $res.Exe = $lines[1].Trim() }
    }
    return $res
}

function Save-SavedGame([string]$exePath) {
    # Строка 1 — папка игры (её читает aura.cmd), строка 2 — полный путь к exe. Кодировка ANSI, как у чтения в aura.cmd.
    $folder = Split-Path -Parent $exePath
    $text = $folder + "`r`n" + $exePath + "`r`n"
    $enc = [Text.Encoding]::Default
    if ($enc.GetString($enc.GetBytes($text)) -ne $text) { return $false }
    [IO.File]::WriteAllText($gameFile, $text, $enc)
    return $true
}

function Save-ForPackage([string]$exePath) {
    # aura.cmd запускает файл с именем из пакета: game-dir.txt меняем только для него.
    # Возвращает текст предупреждения или $null.
    if ($script:Expected -and ([IO.Path]::GetFileName($exePath) -ine $script:Expected)) { return $null }
    if (-not (Save-SavedGame $exePath)) { return $S.PathEnc }
    return $null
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

function Start-HeapProbe {
    # Проверка памяти шейдеров идёт в фоне: окно не ждёт процесс aura.exe nv-profile
    $script:HeapOut = Join-Path $logsDir 'heap-probe.txt'
    $script:HeapErr = Join-Path $logsDir 'heap-probe.err.txt'
    try {
        if (-not (Test-Path -LiteralPath $logsDir)) { New-Item -ItemType Directory -Force -Path $logsDir | Out-Null }
        $script:HeapProc = Start-Process -FilePath $auraExe -ArgumentList 'nv-profile' -WorkingDirectory $bin -WindowStyle Hidden -RedirectStandardOutput $script:HeapOut -RedirectStandardError $script:HeapErr -PassThru
        $script:HeapStart = Get-Date
    } catch { Write-LauncherLog ('heap check: ' + $_.Exception.Message); $script:HeapProc = $null }
}

function Read-HeapProbe {
    # Вызывается из таймера: когда проверка закончилась (или висит больше 15 с), читаем вывод
    if (-not $script:HeapProc) { return }
    $done = $script:HeapProc.HasExited
    if (-not $done -and ((Get-Date) - $script:HeapStart).TotalSeconds -lt 15) { return }
    if (-not $done) { try { $script:HeapProc.Kill() } catch { } }
    $out = ''
    foreach ($f in @($script:HeapOut, $script:HeapErr)) {
        if (Test-Path -LiteralPath $f) { $out += [IO.File]::ReadAllText($f) }
    }
    $script:HeapProc = $null
    Remove-Item -LiteralPath $script:HeapOut, $script:HeapErr -Force -ErrorAction SilentlyContinue
    if ($out -match 'aura\.exe: in no profile|aura\.exe: [^\r\n]*512 MiB') {
        $script:RunWarns += $S.HeapWarn
        Update-Warnings
    }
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

    # Пути не вписываем в строку команды: cmd раскрывает %ИМЯ% внутри пути (например, в папке игры).
    # Вместо этого путь лежит в переменной окружения, а в строке стоит ссылка %SAMOGON_...%:
    # cmd подставляет значение один раз и не раскрывает его повторно.
    $e['SAMOGON_GAME'] = $gameExe
    $e['SAMOGON_AURA'] = $auraExe
    $e['SAMOGON_PLAYLOG'] = $playLog
    # Команда та же, что у пакета: aura.exe run <exe> --execute --console series-s ... -- -skipToIIS
    $budget = Get-StreamBudget
    $argList = @('run', '"%SAMOGON_GAME%"', '--execute', '--console', 'series-s')
    if ($budget -ne 'default') { $argList += @('--stream-budget', $budget) }
    $argList += @('--', '-skipToIIS')
    $line = '"%SAMOGON_AURA%" ' + ($argList -join ' ') + ' > "%SAMOGON_PLAYLOG%" 2>&1'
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
# Рисунки: всё рисуется GDI+ в Bitmap во время работы, внешних картинок нет
# ============================================================================
function New-GradientBitmap([int]$w, [int]$h, $top, $bottom) {
    $bmp = New-Object Drawing.Bitmap($w, $h)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $rect = [Drawing.Rectangle]::new(0, 0, $w, $h)
    $br = New-Object Drawing.Drawing2D.LinearGradientBrush($rect, $top, $bottom, [Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $g.FillRectangle($br, $rect)
    $br.Dispose()
    $g.Dispose()
    return $bmp
}

function Add-Glow($g, $cx, $cy, $rx, $ry, $color) {
    # мягкое свечение: эллипс от цвета к прозрачному
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $path.AddEllipse([single]($cx - $rx), [single]($cy - $ry), [single](2 * $rx), [single](2 * $ry))
    $pg = New-Object Drawing.Drawing2D.PathGradientBrush($path)
    $pg.CenterColor = $color
    $pg.SurroundColors = [Drawing.Color[]]@([Drawing.Color]::FromArgb(0, $color.R, $color.G, $color.B))
    $g.FillPath($pg, $path)
    $pg.Dispose()
    $path.Dispose()
}

# Рисунок: самогонный аппарат / the still (GDI+), units in a 100 x 100 box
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
    try {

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

    } finally {
        # ресурсы GDI+ освобождаем даже при исключении посреди рисования
        foreach ($o in @($brFire, $brFire2, $brCopper, $brHi, $brGlass, $brAmber, $brLiquid, $penDark, $penTube) + $dropBrushes) { $o.Dispose() }
    }
}

function New-BannerArt([int]$w, [int]$h) {
    $bmp = New-GradientBitmap $w $h ([Drawing.Color]::FromArgb(98, 56, 25)) $cBg
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    Add-Glow $g ($w * 0.82) ($h * 0.45) ($w * 0.42) ($h * 1.1) ([Drawing.Color]::FromArgb(90, 232, 160, 48))
    $pen = New-Object Drawing.Pen($cAmber, 2)
    $g.DrawLine($pen, 0, ($h - 1), $w, ($h - 1))
    $pen.Dispose()
    $g.Dispose()
    return $bmp
}

function New-BackdropBitmap([int]$w, [int]$h) {
    $bmp = New-GradientBitmap $w $h $cBgTop $cBg
    $g = [Drawing.Graphics]::FromImage($bmp)
    Add-Glow $g ($w * 0.15) ($h * 0.10) ($w * 0.55) ($h * 0.35) ([Drawing.Color]::FromArgb(60, 150, 80, 30))
    $g.Dispose()
    return $bmp
}

function New-StillFrame([int]$size) {
    $bmp = New-GradientBitmap $size $size ([Drawing.Color]::FromArgb(74, 44, 22)) $cPanel
    $g = [Drawing.Graphics]::FromImage($bmp)
    Draw-Still $g 4 4 ($size - 8) ($size - 8) $script:Phase $script:Busy
    $g.Dispose()
    return $bmp
}

function Update-Still {
    $bmp = New-StillFrame 96
    $old = $ui.Corner.Image
    $ui.Corner.Image = $bmp
    if ($old) { $old.Dispose() }
}

function Draw-ProgressBar($g, [int]$w, [int]$h) {
    $track = New-Object Drawing.SolidBrush $cTrack
    $g.FillRectangle($track, 0, 0, $w, $h)
    $track.Dispose()
    $fill = New-Object Drawing.SolidBrush $cAmber
    if ($script:ProgMarq) {
        $bw = [int]($w * 0.22)
        $x = [int]((($script:Phase * 0.5) % 1.0) * ($w + $bw)) - $bw
        $g.FillRectangle($fill, $x, 0, $bw, $h)
    } else {
        $fw = [int][Math]::Round($w * $script:ProgVal / 1000.0)
        if ($fw -gt 0) { $g.FillRectangle($fill, 0, 0, $fw, $h) }
    }
    $fill.Dispose()
}

function Set-Round([Windows.Forms.Control]$ctl, [int]$r) {
    $w = $ctl.Width
    $h = $ctl.Height
    $d = $r * 2
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $p.AddArc(0, 0, $d, $d, 180, 90)
    $p.AddArc($w - $d - 1, 0, $d, $d, 270, 90)
    $p.AddArc($w - $d - 1, $h - $d - 1, $d, $d, 0, 90)
    $p.AddArc(0, $h - $d - 1, $d, $d, 90, 90)
    $p.CloseFigure()
    $ctl.Region = New-Object Drawing.Region($p)
    $p.Dispose()
}

# ============================================================================
# Элементы интерфейса / styled controls
# ============================================================================
function New-Lbl([string]$text, [int]$x, [int]$y, [int]$w, [int]$h, $font, $color) {
    $l = New-Object Windows.Forms.Label
    $l.Text = $text
    $l.Location = [Drawing.Point]::new($x, $y)
    $l.Size = [Drawing.Size]::new($w, $h)
    $l.Font = $font
    $l.ForeColor = $color
    $l.BackColor = [Drawing.Color]::Transparent
    return $l
}

function New-Btn([string]$text, [int]$x, [int]$y, [int]$w, [int]$h, [double]$size) {
    $b = New-Object Windows.Forms.Button
    $b.Text = $text
    $b.Location = [Drawing.Point]::new($x, $y)
    $b.Size = [Drawing.Size]::new($w, $h)
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderSize = 1
    $b.FlatAppearance.BorderColor = $cBorder
    $b.FlatAppearance.MouseOverBackColor = $cPanelHi
    $b.FlatAppearance.MouseDownBackColor = $cPanelDn
    $b.BackColor = $cPanel
    $b.ForeColor = $cCream
    $b.Font = [Drawing.Font]::new('Segoe UI', $size)
    $b.Cursor = [Windows.Forms.Cursors]::Hand
    Set-Round $b 10
    return $b
}

function New-Card([string]$text, [int]$x, [int]$y) {
    # режим: переключатель в виде карточки, янтарный когда выбран (вместо белых радио)
    $r = New-Object Windows.Forms.RadioButton
    $r.Text = $text
    $r.Appearance = 'Button'
    $r.TextAlign = 'MiddleCenter'
    $r.Location = [Drawing.Point]::new($x, $y)
    $r.Size = [Drawing.Size]::new(270, 46)
    $r.FlatStyle = 'Flat'
    $r.FlatAppearance.BorderSize = 1
    $r.FlatAppearance.BorderColor = $cBorder
    $r.FlatAppearance.CheckedBackColor = $cAmber
    $r.FlatAppearance.MouseOverBackColor = $cPanelHi
    $r.FlatAppearance.MouseDownBackColor = $cPanelDn
    $r.BackColor = $cPanel
    $r.ForeColor = $cCream
    $r.Font = [Drawing.Font]::new('Segoe UI', 12.5, [Drawing.FontStyle]::Bold)
    $r.Cursor = [Windows.Forms.Cursors]::Hand
    $r.Add_CheckedChanged({
        param($snd, $ea)
        Invoke-Safe {
            if ($snd.Checked) { $snd.ForeColor = $cBg } else { $snd.ForeColor = $cCream }
        }
    })
    Set-Round $r 10
    return $r
}

function New-Combo([string[]]$items, [int]$x, [int]$y, [int]$w) {
    $cb = New-Object Windows.Forms.ComboBox
    $cb.DropDownStyle = 'DropDownList'
    $cb.DrawMode = 'OwnerDrawFixed'
    $cb.ItemHeight = 22
    $cb.FlatStyle = 'Flat'
    $cb.BackColor = $cPanel
    $cb.ForeColor = $cCream
    $cb.Font = [Drawing.Font]::new('Segoe UI', 10)
    $cb.Location = [Drawing.Point]::new($x, $y)
    $cb.Size = [Drawing.Size]::new($w, 28)
    $cb.Items.AddRange([object[]]$items)
    $cb.Add_DrawItem({
        param($snd, $ea)
        Invoke-Safe {
            $g = $ea.Graphics
            $sel = [bool]($ea.State -band [Windows.Forms.DrawItemState]::Selected)
            $bgc = $cPanel
            if ($sel) { $bgc = $cAmberLo }
            $bb = New-Object Drawing.SolidBrush $bgc
            $g.FillRectangle($bb, $ea.Bounds)
            $bb.Dispose()
            if ($ea.Index -ge 0) {
                $fc = $cCream
                if ($sel) { $fc = $cBg }
                $tb = New-Object Drawing.SolidBrush $fc
                $g.DrawString([string]$snd.Items[$ea.Index], $snd.Font, $tb, [single]($ea.Bounds.X + 8), [single]($ea.Bounds.Y + 3))
                $tb.Dispose()
            }
        }
    })
    return $cb
}

function Add-Lower($parent, $ctl, [int]$offset) {
    # нижняя часть сдвигается, когда расширенные настройки скрыты
    $ctl.Tag = $offset
    $parent.Controls.Add($ctl)
    $ui.Lower += $ctl
}

function Set-RunEnabled([bool]$on) {
    # Кнопка не отключается: у отключённой кнопки Windows рисует текст серым, на тёмном фоне он не читается.
    # Готовность показываем цветом; Start-Game сам проверяет файл, пакет и занятость.
    $script:RunReady = $on
    if ($on) {
        $ui.Run.BackColor = $cAmber
        $ui.Run.ForeColor = $cBg
        $ui.Run.FlatAppearance.MouseOverBackColor = $cAmberHi
        $ui.Run.FlatAppearance.MouseDownBackColor = $cAmberLo
        $ui.Run.Cursor = [Windows.Forms.Cursors]::Hand
    } else {
        $ui.Run.BackColor = $cDim
        $ui.Run.ForeColor = $cMuted
        $ui.Run.FlatAppearance.MouseOverBackColor = $cDim
        $ui.Run.FlatAppearance.MouseDownBackColor = $cDim
        $ui.Run.Cursor = [Windows.Forms.Cursors]::Default
    }
}

function Set-Progress([int]$Value = 0, [switch]$Marquee) {
    $script:ProgMarq = [bool]$Marquee
    if (-not $Marquee) { $script:ProgVal = [Math]::Max(0, [Math]::Min(1000, $Value)) }
    $ui.Progress.Invalidate()
}

# ============================================================================
# Выбор режима и сборка / presets and state
# ============================================================================
function Get-ExePath {
    return $ui.File.Text.Trim().Trim('"')
}

function Set-BusyState([bool]$on) {
    $script:Busy = $on
    Set-RunEnabled ((-not $on) -and $script:PackageOk -and (Test-ExeFile (Get-ExePath)))
    $ui.Pick.Enabled = (-not $on)
    $ui.Progress.Visible = $on
    # во время работы игры настройки не меняем: игра уже получила свои значения
    $ui.File.ReadOnly = $on
    foreach ($ctl in @($ui.RBal, $ui.RQual, $ui.RMax, $ui.Adv, $ui.Fps, $ui.Scale, $ui.Up, $ui.Fg, $ui.Rt)) { $ctl.Enabled = (-not $on) }
}

function Sync-PresetRadio {
    # радио-кнопка режима горит, только если значения совпадают с пресетом; иначе «свой набор»
    if ($script:SyncingRadio -or $script:Applying) { return }
    $c = Get-Choices
    $match = ''
    foreach ($n in @('balanced', 'quality', 'max')) {
        $p = $Presets[$n]
        if ($p.Fps -eq $c.Fps -and $p.Scale -eq $c.Scale -and $p.Upscaler -eq $c.Upscaler -and $p.FrameGen -eq $c.FrameGen -and ([bool]$p.SoftRt -eq [bool]$c.SoftRt)) { $match = $n; break }
    }
    $script:SyncingRadio = $true
    try {
        $ui.RBal.Checked = ($match -eq 'balanced')
        $ui.RQual.Checked = ($match -eq 'quality')
        $ui.RMax.Checked = ($match -eq 'max')
    } finally { $script:SyncingRadio = $false }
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
    foreach ($w in $script:RunWarns) { $msgs += $w }
    $c = Get-Choices
    if ($c.FrameGen -ne 'off' -and $c.Upscaler -ne 'fsr' -and $c.FrameGen -ne 'xess') { $msgs += $S.WarnFgFsr }
    if ($c.Upscaler -eq 'chancescale' -and $c.Scale -eq 'native') { $msgs += $S.WarnChance }
    $ui.Warn.Text = ($msgs -join ' ')
    $ui.Warn.ForeColor = $cWarn
    Set-RunEnabled ($okFile -and (-not $script:Busy) -and $script:PackageOk)
    Sync-PresetRadio
}

function Set-Preset([string]$name) {
    $p = $Presets[$name]
    $c = @{ Fps = $p.Fps; Scale = $p.Scale; Upscaler = $p.Upscaler; FrameGen = $p.FrameGen; SoftRt = $p.SoftRt }
    $script:Applying = $true
    try { Set-Choices $c } finally { $script:Applying = $false }
    Update-Warnings
}

function Update-Layout {
    # высота окна подстраивается под видимые строки; ничего не обрезается
    $expanded = $script:AdvOpen
    if ($expanded) { $base = $ui.AdvPanel.Bottom + 14 } else { $base = $ui.Adv.Bottom + 14 }
    $maxB = 0
    foreach ($ctl in $ui.Lower) {
        $ctl.Top = $base + [int]$ctl.Tag
        if ($ctl.Bottom -gt $maxB) { $maxB = $ctl.Bottom }
    }
    if ($expanded) { $ui.Adv.Text = $S.AdvHide } else { $ui.Adv.Text = $S.AdvShow }
    $ui.Form.ClientSize = [Drawing.Size]::new(900, ($maxB + 18))
}

# ============================================================================
# Запуск и завершение / start and finish
# ============================================================================
function Start-Game {
    if ($script:Busy) { return }
    $exe = Get-ExePath
    if (-not (Test-ExeFile $exe)) { Set-Status $S.NotExe 'err'; return }
    if (-not $script:PackageOk) { Set-Status $S.MissingAura 'err'; return }
    $script:RunWarns = @()
    $pw = Save-ForPackage $exe
    if ($pw) { $script:RunWarns += $pw }
    $mem = Test-Memory
    if ($mem) { $script:RunWarns += $mem }
    $c = Get-Choices
    $plan = New-LaunchPlan $exe $c
    if (-not (Test-Path -LiteralPath $oldDir)) { New-Item -ItemType Directory -Force -Path $oldDir | Out-Null }
    Set-GameEnv $plan.Env
    Write-LauncherLog ('start: ' + $plan.Line)
    Start-HeapProbe
    try {
        # Окно cmd скрыто, а не «без нового окна»: тогда закрытие окна лаунчера не гасит игру.
        # Рабочая папка = папка пакета, как у launch-aura.ps1 (Set-Location $here).
        $script:Proc = Start-Process -FilePath $env:ComSpec -ArgumentList ('/d /s /c "' + $plan.Line + '"') -WorkingDirectory $here -WindowStyle Hidden -PassThru
        # Без обращения к Handle код выхода потом не читается (PowerShell 5.1)
        $null = $script:Proc.Handle
    } catch {
        Write-LauncherLog ('start failed: ' + $_.Exception.Message)
        Show-Message ($S.LaunchFail -f $_.Exception.Message) $S.ProblemTitle 'err'
        return
    }
    $script:GamePid = 0
    Set-Progress -Marquee
    Set-Status $S.Starting 'info'
    Set-BusyState $true
    Update-Warnings
}

function Finish-Game {
    $code = -1
    try { $code = $script:Proc.ExitCode } catch { Write-LauncherLog ('exit code: ' + $_.Exception.Message) }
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
    Set-Progress 0
    Set-BusyState $false
    Update-Warnings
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

function Update-Progress {
    Read-HeapProbe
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
                Set-Progress ([int][Math]::Round($pct * 10))
                Set-Status ($S.Compiling -f ([Math]::Round($pct, 1))) 'info'
            } elseif ($script:GamePid -ne 0) {
                Set-Progress 1000
                Set-Status $S.Running 'ok'
            } else {
                Set-Progress -Marquee
                Set-Status $S.Starting 'info'
            }
        }
    }
    if ($script:DiagProc -and $script:DiagProc.HasExited) {
        $script:DiagProc = $null
        # берём только архивы, созданные после запуска отчёта (старый архив не должен выдаваться за новый)
        $zip = Get-ChildItem -Path $here, $logsDir -Filter '*.zip' -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $script:DiagStart } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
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
        $script:DiagStart = Get-Date
        $script:DiagProc = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $diagScript + '"'), '-PackageRoot', ('"' + $here + '"')) -PassThru
        $ui.Diag.Enabled = $false
        Set-Status $S.DiagWait 'info'
    } catch { Write-LauncherLog ('diag: ' + $_.Exception.Message); Set-Status $S.DiagMissing 'warn' }
}

function Invoke-Fix {
    $ans = [Windows.Forms.MessageBox]::Show($S.FixConfirm, $S.Title, [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question)
    if ($ans -ne [Windows.Forms.DialogResult]::Yes) { return }
    if (-not (Test-Path -LiteralPath $fixCmd)) { Set-Status $S.FixMissing 'err'; return }
    try {
        Start-Process -FilePath $fixCmd -Verb RunAs
        Write-LauncherLog 'fix nvidia: started (elevated)'
    } catch {
        Write-LauncherLog ('fix nvidia: ' + $_.Exception.Message)
        Set-Status ($S.FixFail -f $_.Exception.Message) 'err'
    }
}

function Set-FormValues([hashtable]$cfg) {
    # режим по умолчанию: Сбалансировано
    $name = 'balanced'
    if ($cfg.ContainsKey('Preset')) { $name = [string]$cfg.Preset }
    switch ($name) {
        'quality' { $ui.RQual.Checked = $true }
        'max'     { $ui.RMax.Checked = $true }
        default   { $ui.RBal.Checked = $true; $name = 'balanced' }
    }
    Set-Preset $name
    if ($cfg.ContainsKey('Game')) { $ui.File.Text = [string]$cfg.Game }
    # курсор в конец без выделения: иначе путь подсвечивается синим при открытии
    $ui.File.SelectionStart = $ui.File.TextLength
    $ui.File.SelectionLength = 0
    Update-Warnings
}

# ============================================================================
# Окно / the window
# ============================================================================
function New-MainForm {
    $ui.Lower = @()

    $form = New-Object Windows.Forms.Form
    $form.Text = $S.Title + ' — AURA'
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedSingle'
    $form.MaximizeBox = $false
    $form.AutoScaleMode = 'None'
    $form.BackColor = $cBg
    $form.ForeColor = $cCream
    $form.Font = [Drawing.Font]::new('Segoe UI', 10)
    $form.BackgroundImage = (New-BackdropBitmap 900 700)
    $form.BackgroundImageLayout = 'Stretch'
    $form.ClientSize = [Drawing.Size]::new(900, 600)
    $form.AcceptButton = $null
    $ui.Form = $form
    $form.Add_HandleCreated({ Invoke-Safe { Set-DarkTitle $ui.Form.Handle } })
    # фокус не на поле пути: иначе текст в поле выделяется синим при открытии
    $form.Add_Shown({ Invoke-Safe { $ui.Pick.Focus() | Out-Null } })

    $fTitle  = [Drawing.Font]::new('Segoe UI Semibold', 26)
    $fStep   = [Drawing.Font]::new('Segoe UI', 12, [Drawing.FontStyle]::Bold)
    $fSub    = [Drawing.Font]::new('Segoe UI', 10.5)
    $fBody   = [Drawing.Font]::new('Segoe UI', 10)
    $fSmall  = [Drawing.Font]::new('Segoe UI', 9.5)
    $fStatus = [Drawing.Font]::new('Segoe UI', 10.5)

    # шапка: картинка с аппаратом и заголовок / header banner (generated bitmap)
    $hdr = New-Object Windows.Forms.Panel
    $hdr.Location = [Drawing.Point]::new(0, 0)
    $hdr.Size = [Drawing.Size]::new(900, 104)
    $hdr.BackgroundImage = (New-BannerArt 900 104)
    $hdr.BackgroundImageLayout = 'None'
    $form.Controls.Add($hdr)
    $hdr.Controls.Add((New-Lbl $S.Title 28 10 480 46 $fTitle $cAmber))
    $hdr.Controls.Add((New-Lbl $S.Subtitle 30 60 640 24 $fSub $cCream))

    # шаг 1: файл игры / step 1
    $form.Controls.Add((New-Lbl $S.Step1 30 116 400 24 $fStep $cAmber))

    $fileBox = New-Object Windows.Forms.Panel
    $fileBox.Location = [Drawing.Point]::new(30, 144)
    $fileBox.Size = [Drawing.Size]::new(640, 36)
    $fileBox.BackColor = $cPanel
    Set-Round $fileBox 10
    $ui.File = New-Object Windows.Forms.TextBox
    $ui.File.BorderStyle = 'None'
    $ui.File.Location = [Drawing.Point]::new(14, 8)
    $ui.File.Size = [Drawing.Size]::new(612, 22)
    $ui.File.Font = [Drawing.Font]::new('Segoe UI', 11)
    $ui.File.BackColor = $cPanel
    $ui.File.ForeColor = $cCream
    $ui.File.Add_TextChanged({ Invoke-Safe { Update-Warnings } })
    $fileBox.Controls.Add($ui.File)
    $form.Controls.Add($fileBox)

    $ui.Pick = New-Btn $S.PickFile 685 144 185 36 10.5
    $ui.Pick.Add_Click({
        Invoke-Safe {
            $dlg = New-Object Windows.Forms.OpenFileDialog
            try {
                $dlg.Title = $S.FilePick
                $dlg.Filter = $S.FileFilter
                $dlg.CheckFileExists = $true
                $cur = Get-ExePath
                if ($cur -and (Test-Path -LiteralPath (Split-Path -Parent $cur))) { $dlg.InitialDirectory = (Split-Path -Parent $cur) }
                if ($dlg.ShowDialog($ui.Form) -eq [Windows.Forms.DialogResult]::OK) {
                    # только .exe: даже если имя введено вручную в диалоге, файл другого типа не принимаем
                    if (Test-ExeFile $dlg.FileName) {
                        $ui.File.Text = $dlg.FileName
                        [void](Save-ForPackage $dlg.FileName)
                    } else {
                        Set-Status $S.NotExe 'err'
                    }
                }
            } finally { $dlg.Dispose() }
        }
    })
    $form.Controls.Add($ui.Pick)

    # предупреждения и ошибки: перенос строк, место под три строки
    $ui.Warn = New-Lbl '' 30 188 840 54 $fSmall $cWarn
    $form.Controls.Add($ui.Warn)

    # шаг 2: режим / step 2
    $form.Controls.Add((New-Lbl $S.Step2 30 248 400 24 $fStep $cAmber))

    $ui.RBal = New-Card $S.ModeBal 30 274
    $ui.RQual = New-Card $S.ModeQual 315 274
    $ui.RMax = New-Card $S.ModeMax 600 274
    $ui.RBal.Add_CheckedChanged({ Invoke-Safe { if ($ui.RBal.Checked) { Set-Preset 'balanced' } } })
    $ui.RQual.Add_CheckedChanged({ Invoke-Safe { if ($ui.RQual.Checked) { Set-Preset 'quality' } } })
    $ui.RMax.Add_CheckedChanged({ Invoke-Safe { if ($ui.RMax.Checked) { Set-Preset 'max' } } })
    foreach ($r in @($ui.RBal, $ui.RQual, $ui.RMax)) { $form.Controls.Add($r) }

    $descs = @(@($S.ModeBalDesc, 30), @($S.ModeQualDesc, 315), @($S.ModeMaxDesc, 600))
    foreach ($d in $descs) {
        $form.Controls.Add((New-Lbl $d[0] $d[1] 324 270 36 $fSmall $cMuted))
    }

    # расширенные настройки: переключатель / advanced toggle
    $ui.Adv = New-Object Windows.Forms.Button
    $ui.Adv.Text = $S.AdvShow
    $ui.Adv.Location = [Drawing.Point]::new(30, 366)
    $ui.Adv.Size = [Drawing.Size]::new(300, 28)
    $ui.Adv.FlatStyle = 'Flat'
    $ui.Adv.FlatAppearance.BorderSize = 0
    $ui.Adv.FlatAppearance.MouseOverBackColor = $cBg
    $ui.Adv.FlatAppearance.MouseDownBackColor = $cBg
    $ui.Adv.BackColor = $cBg
    $ui.Adv.ForeColor = $cAmberHi
    $ui.Adv.Font = [Drawing.Font]::new('Segoe UI', 11, [Drawing.FontStyle]::Bold)
    $ui.Adv.TextAlign = 'MiddleLeft'
    $ui.Adv.Cursor = [Windows.Forms.Cursors]::Hand
    $ui.Adv.Add_Click({
        Invoke-Safe {
            $script:AdvOpen = -not $script:AdvOpen
            $ui.AdvPanel.Visible = $script:AdvOpen
            Update-Layout
        }
    })
    $form.Controls.Add($ui.Adv)

    # панель расширенных настроек / advanced panel
    $ui.AdvPanel = New-Object Windows.Forms.Panel
    $ui.AdvPanel.Location = [Drawing.Point]::new(30, 402)
    $ui.AdvPanel.Size = [Drawing.Size]::new(840, 190)
    $ui.AdvPanel.BackColor = $cPanel
    $ui.AdvPanel.Visible = $false
    Set-Round $ui.AdvPanel 14
    $form.Controls.Add($ui.AdvPanel)

    $rowY = @(12, 48, 84, 120)
    $rowLbl = @($S.LblFps, $S.LblScale, $S.LblUp, $S.LblFg)
    for ($i = 0; $i -lt 4; $i++) {
        $ui.AdvPanel.Controls.Add((New-Lbl $rowLbl[$i] 18 ($rowY[$i] + 4) 170 24 $fBody $cCream))
    }
    $ui.Fps = New-Combo ([string[]]$S.FpsLabels) 200 $rowY[0] 180
    $ui.Scale = New-Combo ([string[]]$S.ScaleLabels) 200 $rowY[1] 380
    $ui.Up = New-Combo ([string[]]$S.UpLabels) 200 $rowY[2] 380
    $ui.Fg = New-Combo ([string[]]$S.FgLabels) 200 $rowY[3] 380
    foreach ($cb in @($ui.Fps, $ui.Scale, $ui.Up, $ui.Fg)) {
        $cb.Add_SelectedIndexChanged({ Invoke-Safe { Update-Warnings } })
        $ui.AdvPanel.Controls.Add($cb)
    }
    $ui.AdvPanel.Controls.Add((New-Lbl $S.FgNote 600 ($rowY[3] + 2) 226 40 $fSmall $cMuted))

    $ui.Rt = New-Object Windows.Forms.CheckBox
    $ui.Rt.Text = $S.LblRt
    $ui.Rt.Appearance = 'Button'
    $ui.Rt.TextAlign = 'MiddleCenter'
    $ui.Rt.Location = [Drawing.Point]::new(16, 156)
    $ui.Rt.Size = [Drawing.Size]::new(808, 26)
    $ui.Rt.FlatStyle = 'Flat'
    $ui.Rt.FlatAppearance.BorderSize = 1
    $ui.Rt.FlatAppearance.BorderColor = $cBorder
    $ui.Rt.FlatAppearance.CheckedBackColor = $cAmber
    $ui.Rt.FlatAppearance.MouseOverBackColor = $cPanelHi
    $ui.Rt.FlatAppearance.MouseDownBackColor = $cPanelDn
    $ui.Rt.BackColor = $cPanel
    $ui.Rt.ForeColor = $cCream
    $ui.Rt.Font = $fSmall
    $ui.Rt.Cursor = [Windows.Forms.Cursors]::Hand
    $ui.Rt.Checked = $false
    $ui.Rt.Add_CheckedChanged({
        param($snd, $ea)
        Invoke-Safe {
            if ($snd.Checked) { $snd.ForeColor = $cBg } else { $snd.ForeColor = $cCream }
            Update-Warnings
        }
    })
    $ui.AdvPanel.Controls.Add($ui.Rt)

    # нижняя часть / lower part (смещается по высоте, когда расширенные скрыты)
    $ui.Run = New-Object Windows.Forms.Button
    $ui.Run.Text = $S.RunBtn
    $ui.Run.Location = [Drawing.Point]::new(30, 0)
    $ui.Run.Size = [Drawing.Size]::new(840, 54)
    $ui.Run.Font = [Drawing.Font]::new('Segoe UI', 17, [Drawing.FontStyle]::Bold)
    $ui.Run.FlatStyle = 'Flat'
    $ui.Run.FlatAppearance.BorderSize = 0
    $ui.Run.FlatAppearance.MouseOverBackColor = $cAmberHi
    $ui.Run.FlatAppearance.MouseDownBackColor = $cAmberLo
    $ui.Run.BackColor = $cAmber
    $ui.Run.ForeColor = $cBg
    $ui.Run.Cursor = [Windows.Forms.Cursors]::Hand
    Set-Round $ui.Run 14
    $ui.Run.Add_Click({ Invoke-Safe { Start-Game } })
    Add-Lower $form $ui.Run 0
    $form.AcceptButton = $ui.Run

    $ui.Status = New-Lbl '' 30 0 840 36 $fStatus $cCream
    $ui.Status.AutoSize = $false
    Add-Lower $form $ui.Status 66

    $ui.Progress = New-Object Windows.Forms.Panel
    $ui.Progress.Location = [Drawing.Point]::new(30, 0)
    $ui.Progress.Size = [Drawing.Size]::new(840, 10)
    $ui.Progress.BackColor = $cTrack
    # полоса видна только во время запуска и работы игры (см. Set-BusyState)
    $ui.Progress.Visible = $false
    $ui.Progress.Add_Paint({
        param($snd, $ea)
        Invoke-Safe {
            $ea.Graphics.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
            Draw-ProgressBar $ea.Graphics $snd.ClientSize.Width $snd.ClientSize.Height
        }
    })
    Add-Lower $form $ui.Progress 108

    # ряд кнопок на сетке: 170 + 150 + 120 + 364 и зазоры 12 = ровно 840, правый край как у блоков
    $ui.Diag = New-Btn $S.DiagBtn 30 0 170 34 10
    $ui.Diag.Add_Click({ Invoke-Safe { Invoke-Diag } })
    $ui.Logs = New-Btn $S.LogsBtn 212 0 150 34 10
    $ui.Logs.Add_Click({
        Invoke-Safe {
            if (-not (Test-Path -LiteralPath $logsDir)) { New-Item -ItemType Directory -Force -Path $logsDir | Out-Null }
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $logsDir + '"')
        }
    })
    $ui.Help = New-Btn $S.HelpBtn 374 0 120 34 10
    $ui.Help.Add_Click({ Invoke-Safe { Show-Message $S.HelpText $S.HelpTitle 'info' } })
    $ui.Fix = New-Btn $S.FixBtn 506 0 364 34 10
    $ui.Fix.Add_Click({ Invoke-Safe { Invoke-Fix } })
    foreach ($b in @($ui.Diag, $ui.Logs, $ui.Help, $ui.Fix)) { Add-Lower $form $b 128 }

    # картинка-самогон в правом верхнем углу шапки, анимируется во время работы (одна картинка, без дубля)
    $ui.Corner = New-Object Windows.Forms.PictureBox
    $ui.Corner.Location = [Drawing.Point]::new(774, 4)
    $ui.Corner.Size = [Drawing.Size]::new(96, 96)
    $ui.Corner.SizeMode = 'StretchImage'
    $ui.Corner.BackColor = [Drawing.Color]::Transparent
    Set-Round $ui.Corner 14
    $hdr.Controls.Add($ui.Corner)
    Update-Still

    # таймеры / timers
    $ui.AnimTimer = New-Object Windows.Forms.Timer
    $ui.AnimTimer.Interval = 60
    $ui.AnimTimer.Add_Tick({
        Invoke-Safe {
            $script:Phase += 0.06
            if ($script:Phase -gt 1000) { $script:Phase = 0.0 }
            # анимация только во время работы: в покое не перерисовываем и не занимаем процессор
            if ($script:Busy) {
                Update-Still
                $ui.Progress.Invalidate()
            }
        }
    })
    $ui.AnimTimer.Start()

    $ui.PollTimer = New-Object Windows.Forms.Timer
    $ui.PollTimer.Interval = 1000
    $ui.PollTimer.Add_Tick({ Invoke-Safe { Update-Progress } })
    $ui.PollTimer.Start()

    $form.Add_FormClosing({
        Invoke-Safe {
            $ui.AnimTimer.Stop()
            $ui.PollTimer.Stop()
            if ($script:Proc) { Write-LauncherLog 'launcher closed while the game runs; the game keeps running' }
        }
    })
    return $form
}

# ============================================================================
# Главный поток / main
# ============================================================================
try {
    # стили Windows до создания окна, иначе часть элементов рисуется по старой теме
    [void][Windows.Forms.Application]::EnableVisualStyles()
    # необработанное исключение в обработчике не закрывает программу молча: пишем в журнал и показываем текст
    [Windows.Forms.Application]::SetUnhandledExceptionMode([Windows.Forms.UnhandledExceptionMode]::CatchException)
    [Windows.Forms.Application]::add_ThreadException([System.Threading.ThreadExceptionEventHandler]{
        param($snd, $ea)
        try { Write-LauncherLog ('thread error: ' + $ea.Exception.ToString()) } catch { }
        try { Set-Status ($S.UiError -f $ea.Exception.Message) 'err' } catch { }
        try { Show-Message ($S.UiError -f $ea.Exception.Message) $S.ProblemTitle 'err' } catch { }
    })
    $script:Expected = Get-ExpectedExeName
    $form = New-MainForm
    Update-Layout

    # проверяем все файлы пакета сразу, а не при нажатии кнопки
    $missing = @()
    foreach ($req in @(@($diagScript, 'aura-diag.ps1'), @((Join-Path $bin 'launch-aura.ps1'), 'launch-aura.ps1'), @($fixCmd, 'fix-nvidia-crash-ADMIN.cmd'))) {
        if (-not (Test-Path -LiteralPath $req[0])) { $missing += $req[1] }
    }
    if (-not $script:PackageOk) {
        Set-Status $S.MissingAura 'err'
        Set-RunEnabled $false
    } elseif ($missing.Count -gt 0) {
        Set-Status ($S.MissingFiles -f ($missing -join ', ')) 'warn'
    }

    $saved = Read-SavedGame
    $pre = ''
    if ($saved.Exe -and (Test-ExeFile $saved.Exe)) { $pre = $saved.Exe }
    elseif ($saved.Folder -and $script:Expected -and (Test-ExeFile (Join-Path $saved.Folder $script:Expected))) { $pre = Join-Path $saved.Folder $script:Expected }
    # папка без подходящего exe в поле не ставится: там должен быть файл, а не путь к папке

    if ($SelfTest) {
        # Проверка без интерфейса: фейковая конфигурация, снимок окна, команда и env
        # поле пути пустое: тестовый путь не выводится в снимок (запуск в самотесте всё равно не делается)
        Set-FormValues @{ Game = ''; Preset = 'balanced' }
        $form.Show()
        $form.Refresh()
        [Windows.Forms.Application]::DoEvents()
        $shot = $ScreenshotPath
        if (-not $shot) { $shot = Join-Path $logsDir 'selftest.png' }
        # снимок всего окна (с рамкой), иначе DrawToBitmap обрезает нижний край
        $w = $form.Width
        $h = $form.Height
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
    [void]$form.ShowDialog()
    exit 0
} catch {
    try { Write-LauncherLog ('error: ' + $_.Exception.ToString()) } catch { }
    if ($SelfTest) { Write-Output ('SELFTEST ERROR: ' + $_.Exception.Message); exit 1 }
    try { Show-Message ($S.LaunchFail -f $_.Exception.Message) $S.ProblemTitle 'err' } catch { }
    exit 1
}
