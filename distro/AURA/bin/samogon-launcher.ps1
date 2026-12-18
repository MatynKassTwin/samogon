# Самогон: простой лаунчер. Файл игры, три режима, большая кнопка «Запустить».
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

# Поиск байтовой строки в буфере и топология ядер (GetLogicalProcessorInformationEx)
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class SamogonSearch {
    public static int IndexOf(byte[] buf, int len, byte[] needle) {
        int last = len - needle.Length;
        for (int i = 0; i <= last; i++) {
            if (buf[i] != needle[0]) continue;
            int j = 1;
            while (j < needle.Length && buf[i + j] == needle[j]) j++;
            if (j == needle.Length) return i;
        }
        return -1;
    }
}
public static class SamogonTopo {
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetLogicalProcessorInformationEx(int rel, IntPtr buf, ref int len);
    // Маска: по одному (младшему) логическому процессору от каждого физического ядра группы 0. 0 при ошибке.
    public static long PhysicalMask() {
        int len = 0;
        GetLogicalProcessorInformationEx(0, IntPtr.Zero, ref len);
        if (len <= 0) return 0;
        IntPtr p = Marshal.AllocHGlobal(len);
        try {
            if (!GetLogicalProcessorInformationEx(0, p, ref len)) return 0;
            long mask = 0; int off = 0;
            while (off + 40 <= len) {
                int rel = Marshal.ReadInt32(p, off);
                int size = Marshal.ReadInt32(p, off + 4);
                if (size <= 0) break;
                if (rel == 0) {
                    int groups = Marshal.ReadInt16(p, off + 30);
                    if (groups >= 1 && Marshal.ReadInt16(p, off + 40) == 0) {
                        long m = Marshal.ReadInt64(p, off + 32);
                        if (m != 0) mask |= (m & -m);
                    }
                }
                off += size;
            }
            return mask;
        } finally { Marshal.FreeHGlobal(p); }
    }
}
'@

# Оперативная память: GlobalMemoryStatusEx (без запуска процессов и WMI)
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class SamogonMem {
    [StructLayout(LayoutKind.Sequential)]
    struct MEMORYSTATUSEX {
        public uint dwLength; public uint dwMemoryLoad;
        public ulong ullTotalPhys; public ulong ullAvailPhys;
        public ulong ullTotalPageFile; public ulong ullAvailPageFile;
        public ulong ullTotalVirtual; public ulong ullAvailVirtual; public ulong ullAvailExtendedVirtual;
    }
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX b);
    // возвращает {всего, свободно} в байтах; {0, 0} при ошибке
    public static double[] Get() {
        MEMORYSTATUSEX m = new MEMORYSTATUSEX();
        m.dwLength = (uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX));
        if (!GlobalMemoryStatusEx(ref m)) return new double[] { 0, 0 };
        return new double[] { (double)m.ullTotalPhys, (double)m.ullAvailPhys };
    }
}
'@

# ============================================================================
# ВСЕ ТЕКСТЫ / ALL TEXT (меняйте здесь, интерфейс читает отсюда)
# ============================================================================
$S = @{
    Title        = 'Самогон'
    Subtitle     = 'Запуск Самогона в одно нажатие: выберите файл игры и режим.'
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
    LblRes       = 'Разрешение вывода'
    ResLabels    = @('По умолчанию игры', '720p (1280x720)', '936p (1664x936)', '1080p (1920x1080)', '1440p (2560x1440)', '4K (2160p)')
    ResNote      = 'Размер картинки на экране. Масштаб рендера ниже задаёт, из какого разрешения игра рисует внутри.'
    LblWin       = 'Режим окна'
    WinLabels    = @('Окно', 'Без рамки')
    LblLight     = 'Освещение (трассировка лучей)'
    LightLabels  = @('Без трассировки (чисто)', 'Только замены шейдеров (старый режим)', 'Программная: все лучи мимо', 'Программная: настоящая (медленнее)')
    LightHints   = @('Без замен шейдеров: свет темнее, зато без шума. Если картинка в пурпурных полосах или шум, попробуйте другой режим.',
                     'Только замены шейдеров. Если картинка в пурпурных полосах или шум, попробуйте другой режим.',
                     'Лучи считаются промахом: быстро, свет проще. Если картинка в пурпурных полосах или шум, попробуйте другой режим.',
                     'Настоящие лучи: свет точнее, FPS ниже. Если картинка в пурпурных полосах или шум, попробуйте другой режим.')
    LightNoFiles = 'Нет папки замен шейдеров (bin\shader-replace-softrt): выбранный режим освещения может не сработать.'
    FgNote       = 'Генератор Самогона и FSR-генерация работают с FSR.'
    ScaleLabels  = @('Нативный (1.0, самый тяжёлый)', '0.77 (ультра качество)', '0.67 (качество)', '0.58 (баланс)', '0.5 (производительность)')
    UpLabels     = @('Выключен', 'FSR', 'ChanceScale (нужна модель)')
    ChanceFallback = 'ChanceScale в этом пакете не поддерживается (нет файла модели или движок без поддержки): выбран FSR.'
    FgLabels     = @('Выключена', 'Генератор Самогона (MVFG)', 'XeSS (нужны файлы в bin\xess)')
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
    HelpText     = "1. Нажмите «Выбрать...» и укажите exe-файл игры. Программа запомнит его.`r`n2. Выберите режим. «Сбалансировано» рекомендуется. «Качество» даёт самую красивую картинку, FPS ниже. «Максимум FPS» даёт самый плавный ход, картинка чуть проще.`r`n3. Нажмите «Запустить». Первый запуск долго перегоняет шейдеры, это нормально.`r`n`r`nЕсли игра закрылась с ошибкой, нажмите «Собрать отчёт» и отправьте архив автору.`r`n«Исправить NVIDIA» нужно один раз и только на видеокарте NVIDIA. Программа попросит права администратора.`r`n«Открыть логи» показывает папку с журналами.`r`n`r`nСамогон — неофициальный форк AURA, основан на larp."
    ClrLinkSkip  = 'Пропущено папок кэша: {0}. Они оказались ссылками (junction/симлинк), по ссылкам лаунчер ничего не удаляет. Проверьте эти папки вручную.'
    FixHashWarn  = 'ВНИМАНИЕ: файл исправления изменился с прошлого запуска (хэш не совпадает с logs\fix-hash.txt). Если вы не обновляли пакет, не запускайте его.'
    FixTofu      = 'Хэш запоминается при первом запуске (доверие при первом использовании); сверка идёт со следующего раза.'
    FixChanged   = 'Файлы изменились после подтверждения, запуск отменён. Проверьте пакет и попробуйте ещё раз.'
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
    PkgWarn      = 'Не хватает файлов апскейлера: {0}. Скопируйте папки fsr, D3D12, xess из официального релиза AURA в bin.'
    WarnFgFsr    = 'Генерация кадров работает вместе с апскейлером FSR: выберите FSR.'
    WarnChance   = 'ChanceScale работает с масштабом 0.77 — 0.5; при нативном масштабе картинка будет растянута.'
    KnownBuild   = 'Версия игры не поддерживается: Самогон работает только с версией игры b99f876b. Возьмите файлы игры этой версии и выберите exe заново.'
    KnownAmd     = 'Это версия для NVIDIA, а у вас видеокарта AMD. Нужна версия «AURA AMD» (RX 6000 и новее) или «AURA RX 580» (RX 580 / RX 570). RX 5000 и Vega не работают.'
    KnownNv      = 'Ваша видеокарта NVIDIA не поддерживается. Нужна GTX 16xx или RTX. Если карта подходит, обновите драйвер NVIDIA. GTX 10xx и старше не работают.'
    KnownDevice  = 'Видеокарта перестала отвечать (0x887A0005). Нажмите «Исправить NVIDIA (администратор)», обновите драйвер, выключите генерацию кадров. Если повторится, уменьшите stream_budget в options.ini (например, 1800).'
    KnownTitle   = 'Игра не запустилась'
    PeBad        = 'Это 32-битный файл (похоже на установщик). Нужен основной 64-битный exe игры из папки установки.'
    KnownImage   = 'Выбран не тот файл: это не основной 64-битный exe игры (возможно, установщик). Выберите главный exe из папки установки игры и запустите снова.'
    KnownOom     = 'Не хватило памяти. Закройте другие программы, увеличьте файл подкачки (нужно ОЗУ + подкачка от 32 ГБ) и запустите снова.'
    KnownGeneric = 'Игра закрылась с ошибкой, причина не распознана. Нажмите «Собрать отчёт» и отправьте архив автору.'
    LaunchFail   = 'Не удалось запустить игру: {0}. Подробности записаны в logs\launcher.log.'
    ProblemTitle = 'Самогон'
    OptToggleShow = 'Оптимизации и диагностика  ▼'
    OptToggleHide = 'Оптимизации и диагностика  ▲'
    LblOvl       = 'Панель статистики в игре'
    OvlLabels    = @('Выключена', 'Малая', 'Средняя')
    OvlHint      = 'В игре панель включается и выключается клавишей F9; в новых сборках при зажатом Alt она полупрозрачная.'
    ChkGpuProf   = 'Профиль GPU в логе (диагностика)'
    FgNeedUp     = 'Генерации кадров нужен апскейлер: не хватает файлов fsr'
    LblPrio      = 'Приоритет игры'
    PrioLabels   = @('Как у лаунчера (выше обычного)', 'Обычный', 'Высокий')
    PrioNote     = 'Ставится после старта игры.'
    ChkAffinity  = 'Только физические ядра (без SMT): подсказка для Ryzen, по умолчанию выключено'
    ChkAffinityRyzen = 'Только физические ядра (без SMT): включено автоматически, найден процессор Ryzen'
    AffWait      = 'Привязка к физическим ядрам включится после первой перегонки шейдеров.'
    AffApplied   = 'Привязка к физическим ядрам включена.'
    AffNow       = 'Привязка к физическим ядрам включена сразу (кэш шейдеров готов).'
    AffLater     = 'Кэш шейдеров ещё не собран: привязка к физическим ядрам включится после перегонки шейдеров.'
    AffinityOff  = 'Только физические ядра: SMT не найден, настройка не применяется.'
    AffinityDone = 'Игра привязана к физическим ядрам (маска {0}).'
    AffinityFail = 'Не удалось привязать игру к ядрам: {0}.'
    PowerLine    = 'Схема питания: {0}'
    PowerOk      = 'Схема питания: {0}. Хорошо для игры.'
    PowerHint    = 'Схема питания: {0}. Для игры лучше «Высокая производительность»; без вашего нажатия ничего не меняется.'
    PowerUnknown = 'Схема питания: не удалось прочитать.'
    PowerBtn     = 'Включить высокую схему'
    PowerConfirm = 'Сменить схему питания Windows с «{0}» на «Высокая производительность»? Это общесистемная настройка, она останется после закрытия игры. Вернуть можно в Параметры > Система > Питание.'
    PowerMissing = 'Схемы «Высокая производительность» нет в этой системе. Ничего не изменено.'
    PowerFail    = 'Не удалось сменить схему питания (код {0}). Ничего не изменено.'
    PowerDone    = 'Схема питания: высокая производительность. Прежняя схема: {0}.'
    SizesInit    = 'Размеры папок не считались: нажмите «Обновить размеры».'
    SizesLine    = "Старые логи: {0} ({1} файлов)`r`nКэш пакета (cache, перегнанные шейдеры игры): {2}.  Кэш шейдеров драйвера: {3}."
    SizesBtn     = 'Обновить размеры'
    ClrLogsBtn   = 'Очистить старые логи'
    ClrCacheBtn  = 'Очистить кэш шейдеров драйвера'
    ClrLogsNone  = 'Старых логов для очистки нет (оставляю 3 последних).'
    ClrLogsAsk   = 'Удалить {0} старых логов ({1}) из logs\old? Три последних остаются. Удалённое в корзину не попадает.'
    ClrLogsDone  = 'Удалено старых логов: {0}, освобождено {1}.'
    ClrCacheNone = 'Кэш шейдеров драйвера не найден или пуст.'
    ClrCacheAsk  = 'Удалить кэш шейдеров драйвера ({0})? Игры соберут его заново: первые запуски могут идти рывками. Кэш самой игры (cache) не трогается. Удалённое в корзину не попадает.'
    ClrCacheDone = 'Кэш шейдеров драйвера очищен: удалено {0}, не удалось (занято системой) файлов: {1}.'
    ClrBusy      = 'Пока игра запущена, очистка недоступна.'
    ChkHints     = 'Записывать подсказки по кадрам из play.log в журнал лаунчера (после игры)'
    StatCpu      = 'ЦП по ядрам'
    StatGpu      = 'Видеокарта'
    StatGpuSub   = '3D-нагрузка'
    StatVram     = 'Видеопамять'
    StatRam      = 'ОЗУ'
    StatNa       = 'н/д'
    StatGb       = 'ГБ'
    HintsNone    = 'в play.log не нашлось строк с временем кадра или FPS (формат не распознан)'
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
$script:PlayLogPos = 0
$script:PlayLogTail = ''
$launcherLog = Join-Path $logsDir 'launcher.log'
$gameFile   = Join-Path $here 'game-dir.txt'
$iniFile    = Join-Path $here 'options.ini'
$auraExe    = Join-Path $bin 'aura.exe'
$diagScript = Join-Path $bin 'aura-diag.ps1'
$fixCmd     = Join-Path $here 'fix-nvidia-crash-ADMIN.cmd'

# ChanceScale предлагается только если пакет его поддерживает: есть файл модели
# и в aura.exe есть строка LARP_CHANCESCALE_PATH. Результат поиска по файлу кэшируется (размер + время изменения).
function Test-FileContainsAscii([string]$path, [string]$needle) {
    $nb = [Text.Encoding]::ASCII.GetBytes($needle)
    $fs = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $chunk = 4MB
        $buf = New-Object byte[] ($chunk + $nb.Length)
        $carry = 0
        while ($true) {
            $n = $fs.Read($buf, $carry, $chunk)
            if ($n -le 0) { break }
            $total = $carry + $n
            $idx = [SamogonSearch]::IndexOf($buf, $total, $nb)
            if ($idx -ge 0) { return $true }
            $carry = [Math]::Min($nb.Length - 1, $total)
            [Array]::Copy($buf, $total - $carry, $buf, 0, $carry)
        }
        return $false
    } finally { $fs.Dispose() }
}

function Write-LogFile([string]$path, [string]$text) {
    # пишем только внутри logs, всегда FileMode.Create (перезапись, без дозаписи в чужой файл)
    $dir = [IO.Path]::GetFullPath($logsDir).TrimEnd('\') + '\'
    $full = [IO.Path]::GetFullPath($path)
    if (-not $full.StartsWith($dir, [StringComparison]::OrdinalIgnoreCase)) { throw 'путь вне logs' }
    if (-not (Test-Path -LiteralPath $logsDir)) { New-Item -ItemType Directory -Force -Path $logsDir | Out-Null }
    if ((Get-Item -LiteralPath $logsDir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'logs - reparse point' }
    if ((Test-Path -LiteralPath $full) -and ((Get-Item -LiteralPath $full -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'файл - reparse point' }
    $fs = [IO.File]::Open($full, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::Read)
    try { $b = (New-Object Text.UTF8Encoding($false)).GetBytes($text); $fs.Write($b, 0, $b.Length) } finally { $fs.Dispose() }
}

function Get-StreamHash256([IO.Stream]$fs) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [void]$fs.Seek(0, [IO.SeekOrigin]::Begin); return ([BitConverter]::ToString($sha.ComputeHash($fs)) -replace '-', '') } finally { $sha.Dispose() }
}

function Get-ChanceScaleSupport {
    $r = @{ Offered = $false; Model = $false; InExe = $false; Cached = $false }
    $d = Join-Path $bin 'chancescale'
    $r.Model = ((Test-Path -LiteralPath (Join-Path $d 'chancescale_fast.csfr')) -or (Test-Path -LiteralPath (Join-Path $d 'chancescale.csm')))
    if (-not (Test-Path -LiteralPath $auraExe)) { return $r }
    $fi = Get-Item -LiteralPath $auraExe
    $key = ('{0}|{1}' -f $fi.Length, $fi.LastWriteTimeUtc.Ticks)
    $cacheFile = Join-Path $logsDir 'chancescale-probe.txt'
    try {
        if (Test-Path -LiteralPath $cacheFile) {
            $parts = (Get-Content -LiteralPath $cacheFile -TotalCount 1) -split '\|'
            if ($parts.Count -eq 3 -and (($parts[0] + '|' + $parts[1]) -eq $key)) { $r.InExe = ($parts[2] -eq '1'); $r.Cached = $true }
        }
    } catch { }
    if (-not $r.Cached) {
        try {
            $r.InExe = Test-FileContainsAscii $auraExe 'LARP_CHANCESCALE_PATH'
            Write-LogFile $cacheFile ($key + '|' + $(if ($r.InExe) { '1' } else { '0' }))
        } catch { }
    }
    $r.Offered = ($r.Model -and $r.InExe)
    return $r
}

# Процессор: Ryzen с SMT (логических вдвое больше физических)
function Get-CpuInfo {
    $r = @{ Name = ''; Vendor = ''; Cores = 0; Logical = 0; IsRyzen = $false; Smt = $false }
    try {
        $cpu = Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1
        $r.Name = ([string]$cpu.Name).Trim(); $r.Vendor = [string]$cpu.Manufacturer
        $r.Cores = [int]$cpu.NumberOfCores; $r.Logical = [int]$cpu.NumberOfLogicalProcessors
        $r.IsRyzen = ($r.Name -match 'Ryzen')
        $r.Smt = ($r.Cores -ge 1 -and $r.Logical -eq 2 * $r.Cores)
    } catch { }
    return $r
}

# Варианты для списков (значение и подпись стоят в одном порядке)
$FpsValues   = @('30', '40', '60')
$ScaleValues = @('native', '0.77', '0.67', '0.58', '0.5')
$script:ChanceInfo = Get-ChanceScaleSupport
$UpValues    = @('off', 'fsr')
if ($script:ChanceInfo.Offered) { $UpValues += 'chancescale' }
$script:CpuInfo = Get-CpuInfo
$FgValues    = @('off', 'mvfg', 'xess')
$OvlValues   = @('off', 'mini', 'medium')
$ResValues   = @('default', '720p', '936p', '1080p', '1440p', '2160p')
$WinValues   = @('windowed', 'borderless')

# Пресеты: значения расширенных настроек / preset values
$Presets = @{
    balanced = @{ Fps = '40'; Scale = '0.58'; Upscaler = 'fsr'; FrameGen = 'off'; Res = 'default'; Win = 'windowed' }
    quality  = @{ Fps = '30'; Scale = '0.77'; Upscaler = 'fsr'; FrameGen = 'off'; Res = 'default'; Win = 'windowed' }
    max      = @{ Fps = '60'; Scale = '0.5';  Upscaler = 'fsr'; FrameGen = 'off'; Res = 'default'; Win = 'windowed' }
}

$script:Proc = $null
$script:GamePid = 0
$script:AffState = ''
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
# необязательные файлы апскейлера: только предупреждение, запуск не блокируется
$script:PkgMissing = @()
if (-not (Test-Path -LiteralPath (Join-Path $bin 'fsr\amd_fidelityfx_loader_dx12.dll'))) { $script:PkgMissing += 'FSR' }
if (-not (Test-Path -LiteralPath (Join-Path $bin 'D3D12\D3D12Core.dll'))) { $script:PkgMissing += 'D3D12 (Agility)' }
if (-not (Test-Path -LiteralPath (Join-Path $bin 'xess'))) { $script:PkgMissing += 'XeSS' }
$script:Expected = $null
$script:RunWarns = @()
$script:HeapProc = $null
$script:HeapOut = ''
$script:HeapErr = ''
$script:HeapStart = [datetime]::MinValue
$script:OptOpen = $false
$ui = @{}
$GuidHighPerf = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
$GuidUltimate = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
$PrioValues = @('default', 'Normal', 'High')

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

function Get-PeKind([string]$p) {
    # Читает только заголовок, файл не запускается. Возвращает x64 (PE32+ x64), x86 (PE32) или bad.
    try {
        $fs = [IO.File]::Open($p, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $br = New-Object IO.BinaryReader($fs)
            if ($fs.Length -lt 64) { return 'bad' }
            if ($br.ReadUInt16() -ne 0x5A4D) { return 'bad' }
            $fs.Seek(0x3C, [IO.SeekOrigin]::Begin) | Out-Null
            $lfa = $br.ReadUInt32()
            if ($lfa -lt 64 -or ([int64]$lfa + 26) -gt $fs.Length) { return 'bad' }
            $fs.Seek([int64]$lfa, [IO.SeekOrigin]::Begin) | Out-Null
            if ($br.ReadUInt32() -ne 0x00004550) { return 'bad' }
            $machine = $br.ReadUInt16()
            $fs.Seek(18, [IO.SeekOrigin]::Current) | Out-Null
            $magic = $br.ReadUInt16()
            if ($magic -eq 0x20B -and $machine -eq 0x8664) { return 'x64' }
            if ($magic -eq 0x10B) { return 'x86' }
            return 'bad'
        } finally { $fs.Dispose() }
    } catch { return 'bad' }
}

function Get-FailureKind([string]$text, [int]$code) {
    # Причина по хвосту play.log, по порядку: неверный файл, GPU, память, иначе общая.
    $lines = @(($text -split "`r?`n") | Where-Object { $_.Trim() -ne '' })
    $tail = ($lines | Select-Object -Last 40) -join "`n"
    if ($tail -match '(?i)unsupported image') { return 'image' }
    if ($tail -match '(?i)0x887A0005|Device Lost|DXGI_ERROR_DEVICE') { return 'gpu' }
    if ($tail -match '(?i)out of memory|OutOfMemory|bad_alloc|VK_ERROR_OUT_OF_(HOST|DEVICE)_MEMORY|E_OUTOFMEMORY') { return 'oom' }
    return 'other'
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
        Write-LogFile $script:HeapOut ''; Write-LogFile $script:HeapErr ''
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
# Оптимизации / optimizers (всё по нажатию, ничего общесистемного без подтверждения)
# ============================================================================
function Format-Size([double]$bytes) {
    if ($bytes -ge 1GB) { return ('{0:N1} ГБ' -f ($bytes / 1GB)) }
    if ($bytes -ge 1MB) { return ('{0:N1} МБ' -f ($bytes / 1MB)) }
    if ($bytes -ge 1KB) { return ('{0:N0} КБ' -f ($bytes / 1KB)) }
    return ('{0:N0} Б' -f $bytes)
}

function Get-DirSize([string]$path) {
    $r = @{ Bytes = [int64]0; Files = 0 }
    if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Container)) { return $r }
    try {
        $di = New-Object IO.DirectoryInfo($path)
        foreach ($f in $di.EnumerateFiles('*', [IO.SearchOption]::AllDirectories)) { $r.Bytes += $f.Length; $r.Files++ }
    } catch { Write-LauncherLog ('dir size ' + $path + ': ' + $_.Exception.Message) }
    return $r
}

# LocalLow берём из системы (известная папка), а не из текста LOCALAPPDATA
function Get-LocalLowPath {
    try {
        Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class SamogonKnownFolder { [DllImport("shell32.dll")] static extern int SHGetKnownFolderPath([MarshalAs(UnmanagedType.LPStruct)] Guid id, uint flags, IntPtr token, out IntPtr path); public static string LocalLow() { IntPtr p; if (SHGetKnownFolderPath(new Guid("A520A1A4-1780-4FF6-BD18-167343C5AF16"), 0, IntPtr.Zero, out p) != 0) return null; string s = Marshal.PtrToStringUni(p); Marshal.FreeCoTaskMem(p); return s; } }' -ErrorAction SilentlyContinue
        return [SamogonKnownFolder]::LocalLow()
    } catch { Write-LauncherLog ('LocalLow: ' + $_.Exception.Message); return $null }
}

# Кэши шейдеров драйверов: только эти известные папки, ничего другого не чистится
function Get-DriverCacheDirs {
    $dirs = @()
    $la = [Environment]::GetFolderPath('LocalApplicationData')
    if ($la) {
        $dirs += (Join-Path $la 'NVIDIA\DXCache')
        $dirs += (Join-Path $la 'NVIDIA\GLCache')
        $dirs += (Join-Path $la 'AMD\DxCache')
        $ll = Get-LocalLowPath
        if ($ll) { $dirs += (Join-Path $ll 'NVIDIA\PerDriverVersion\DXCache') }
    }
    return @($dirs | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
}

# true, если между $dir и корнем $root есть reparse point (junction/симлинк)
function Test-InsideReparse([string]$dir, [string]$root) {
    $rootFull = $root.TrimEnd('\')
    $d = $dir
    while ($d -and $d.Length -gt $rootFull.Length) {
        try { if ((Get-Item -LiteralPath $d -Force -ErrorAction Stop).Attributes -band [IO.FileAttributes]::ReparsePoint) { return $true } } catch { return $true }
        $d = Split-Path -Parent $d
    }
    return $false
}

# Удаляет файлы в папке, оставляя $keepNewest самых новых; возвращает число удалённых, байты и число отказов
function Remove-FolderFiles([string]$path, [int]$keepNewest, [string]$filter, [switch]$NoRecurse) {
    $res = @{ Removed = 0; Bytes = [int64]0; Failed = 0; Skipped = $false }
    if (-not (Test-Path -LiteralPath $path -PathType Container)) { return $res }
    # сама корневая папка - junction/симлинк: ничего не удаляем, иначе заденем цель ссылки
    try { $rootAttr = (Get-Item -LiteralPath $path -Force -ErrorAction Stop).Attributes }
    catch { Write-LauncherLog ('очистка пропущена, не прочитать ' + $path); $res.Skipped = $true; return $res }
    if ($rootAttr -band [IO.FileAttributes]::ReparsePoint) {
        Write-LauncherLog ('ВНИМАНИЕ: очистка пропущена, папка является ссылкой (junction/symlink): ' + $path)
        $res.Skipped = $true; return $res
    }
    # junction/симлинки не обходим: файлы по ту сторону ссылки не трогаем
    $files = @(Get-ChildItem -LiteralPath $path -File -Recurse:(-not $NoRecurse) -Filter $filter -Force -ErrorAction SilentlyContinue |
        Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -and -not (Test-InsideReparse $_.DirectoryName $path) } |
        Sort-Object LastWriteTime -Descending)
    if ($files.Count -le $keepNewest) { return $res }
    foreach ($f in @($files | Select-Object -Skip $keepNewest)) {
        try { $len = $f.Length; Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $res.Removed++; $res.Bytes += $len }
        catch { $res.Failed++ }
    }
    return $res
}

function Get-PowerPlan {
    # powercfg работает без прав администратора (WMI-класс питания требует их)
    $r = @{ Name = ''; Guid = '' }
    try {
        $out = (& powercfg /getactivescheme | Out-String)
        $m = [regex]::Match($out, '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})')
        if ($m.Success) {
            $r.Guid = $m.Groups[1].Value.ToLowerInvariant()
            $known = @{
                '381b4222-f694-41f0-9685-ff5bb260df2e' = 'Сбалансированная'
                '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' = 'Высокая производительность'
                'a1841308-3541-4fab-bc81-f71556f20b4a' = 'Экономия энергии'
                'e9a42b02-d5df-448d-aa00-03f14749eb61' = 'Максимальная производительность'
            }
            if ($known.ContainsKey($r.Guid)) { $r.Name = $known[$r.Guid] }
            else {
                $n = [regex]::Match($out, '\(([^)]+)\)')
                if ($n.Success) { $r.Name = $n.Groups[1].Value.Trim() } else { $r.Name = $r.Guid }
            }
        }
    } catch { Write-LauncherLog ('power plan: ' + $_.Exception.Message) }
    return $r
}

# Маска физических ядер (без SMT) по реальной топологии процессора; $null, если SMT не найден
function Get-PhysicalCoreMask {
    try {
        $ci = $script:CpuInfo
        if (-not $ci.Smt -or $ci.Logical -gt 62) { return $null }
        $m = [SamogonTopo]::PhysicalMask()
        if ($m -le 0) {
            # запасной путь: чётные логические процессоры
            $m = [int64]0
            for ($k = 0; $k -lt $ci.Cores; $k++) { $m = $m -bor ([int64]1 -shl (2 * $k)) }
        }
        return [int64]$m
    } catch { return $null }
}

# Кэш шейдеров пакета «тёплый», если в cache не меньше 2000 файлов
function Test-PipelineCacheWarm {
    $d = Join-Path $here 'cache'
    if (-not (Test-Path -LiteralPath $d -PathType Container)) { return $false }
    $n = 0
    try {
        foreach ($f in (New-Object IO.DirectoryInfo($d)).EnumerateFiles('*', [IO.SearchOption]::AllDirectories)) { $n++; if ($n -ge 2000) { return $true } }
    } catch { }
    return $false
}

function Test-ShadersDone {
    if (-not (Test-Path -LiteralPath $playLog)) { return $false }
    try {
        $fs = [IO.File]::Open($playLog, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            # Читаем только новое с запомненного смещения (старый маркер прошлого запуска не считается),
            # хвост между чтениями переносим, чтобы маркер на границе не потерялся.
            if ([int64]$fs.Length -lt $script:PlayLogPos) { $script:PlayLogPos = 0 }
            $needle = 'every queued one is made'
            while ($script:PlayLogPos -lt [int64]$fs.Length) {
                $len = [int][Math]::Min([int64]$fs.Length - $script:PlayLogPos, [int64]1MB)
                $fs.Seek($script:PlayLogPos, [IO.SeekOrigin]::Begin) | Out-Null
                $b = New-Object byte[] $len
                $n = $fs.Read($b, 0, $len)
                if ($n -le 0) { break }
                $txt = [Text.Encoding]::UTF8.GetString($b, 0, $n)
                $script:PlayLogPos += $n
                if (($script:PlayLogTail + $txt).Contains($needle)) { return $true }
                $keep = [Math]::Min($needle.Length, $txt.Length)
                $script:PlayLogTail = $txt.Substring($txt.Length - $keep)
            }
            return $false
        } finally { $fs.Dispose() }
    } catch { return $false }
}

function Set-GameAffinity([int]$gamePid) {
    $mask = Get-PhysicalCoreMask
    if ($null -eq $mask) { Write-LauncherLog $S.AffinityOff; return $false }
    try {
        $proc = Get-Process -Id $gamePid -ErrorAction Stop
        $proc.ProcessorAffinity = [IntPtr]$mask
        Write-LauncherLog ($S.AffinityDone -f ('0x{0:X}' -f $mask))
        return $true
    } catch { Write-LauncherLog ($S.AffinityFail -f $_.Exception.Message); return $false }
}

function Get-OptChoices {
    $o = @{}
    $o.Priority = $PrioValues[[Math]::Max(0, $ui.Prio.SelectedIndex)]
    $o.Affinity = [bool]$ui.Aff.Checked
    $o.Hints = [bool]$ui.Hints.Checked
    return $o
}

# Применяется один раз после старта процесса игры
function Set-GameTuning([int]$gamePid) {
    $o = Get-OptChoices
    $proc = Get-Process -Id $gamePid -ErrorAction Stop
    $cls = [Diagnostics.ProcessPriorityClass]::AboveNormal
    if ($o.Priority -eq 'Normal') { $cls = [Diagnostics.ProcessPriorityClass]::Normal }
    if ($o.Priority -eq 'High') { $cls = [Diagnostics.ProcessPriorityClass]::High }
    try { $proc.PriorityClass = $cls; Write-LauncherLog ('priority: ' + $cls) } catch { Write-LauncherLog ('priority failed: ' + $_.Exception.Message) }
    if ($o.Affinity) {
        if ($null -eq (Get-PhysicalCoreMask)) { Write-LauncherLog $S.AffinityOff }
        elseif (Test-PipelineCacheWarm) {
            if (Set-GameAffinity $gamePid) { $script:AffState = 'applied'; Write-LauncherLog $S.AffNow }
        } else {
            # первая перегонка шейдеров использует все потоки: маску включим после неё
            $script:AffState = 'pending'
            Write-LauncherLog $S.AffLater
        }
    }
}

# Подсказки по кадрам из play.log: формат строк заранее не известен, ищем время кадра (мс) и FPS
function Get-FrameHints([string]$text) {
    $ms = @(); $fps = @()
    foreach ($m in [regex]::Matches($text, '(?im)frame\s*[-_ ]?time\D{0,12}(\d+(?:[.,]\d+)?)\s*ms')) { $ms += [double]($m.Groups[1].Value -replace ',', '.') }
    foreach ($m in [regex]::Matches($text, '(?im)(?:^|[\s:=\[(,;])(?<!target\s)(?<!cap\s)(?<!limit\s)(\d+(?:[.,]\d+)?)\s*fps\b')) { $fps += [double]($m.Groups[1].Value -replace ',', '.') }
    $res = @{ MsCount = $ms.Count; FpsCount = $fps.Count; Text = '' }
    $parts = @()
    if ($ms.Count -gt 0) { $a = $ms | Measure-Object -Average -Minimum -Maximum; $parts += ('время кадра, мс: мин {0:N1} / средн {1:N1} / макс {2:N1} ({3} замеров)' -f $a.Minimum, $a.Average, $a.Maximum, $ms.Count) }
    if ($fps.Count -gt 0) { $a = $fps | Measure-Object -Average -Minimum -Maximum; $parts += ('FPS: мин {0:N1} / средн {1:N1} / макс {2:N1} ({3} замеров)' -f $a.Minimum, $a.Average, $a.Maximum, $fps.Count) }
    if ($parts.Count -eq 0) { $res.Text = $S.HintsNone } else { $res.Text = ('по найденным строкам, формат play.log не проверен: ' + ($parts -join '; ')) }
    return $res
}

function Update-OptInfo([bool]$withSizes) {
    $pp = Get-PowerPlan
    $isGood = ($pp.Guid -eq $GuidHighPerf -or $pp.Guid -eq $GuidUltimate)
    if (-not $pp.Name) {
        $ui.PowerLbl.Text = $S.PowerUnknown
        $ui.PowerLbl.ForeColor = $cMuted
    } elseif ($isGood) {
        $ui.PowerLbl.Text = ($S.PowerOk -f $pp.Name)
        $ui.PowerLbl.ForeColor = $cOk
    } else {
        $ui.PowerLbl.Text = ($S.PowerHint -f $pp.Name)
        $ui.PowerLbl.ForeColor = $cWarn
    }
    $ui.PowerBtn.Visible = [bool]($pp.Name -and -not $isGood)
    if ($withSizes) {
        $oldS = Get-DirSize $oldDir
        $cacheS = Get-DirSize (Join-Path $here 'cache')
        $drvBytes = [int64]0
        foreach ($d in (Get-DriverCacheDirs)) { $drvBytes += (Get-DirSize $d).Bytes }
        $ui.SizesLbl.Text = ($S.SizesLine -f (Format-Size $oldS.Bytes), $oldS.Files, (Format-Size $cacheS.Bytes), (Format-Size $drvBytes))
    }
}

function Invoke-PowerPlan {
    $pp = Get-PowerPlan
    $list = ''
    try { $list = (& powercfg /list | Out-String) } catch { }
    if ($list -notmatch [regex]::Escape($GuidHighPerf)) { Set-Status $S.PowerMissing 'warn'; Show-Message $S.PowerMissing $S.ProblemTitle 'warn'; return }
    $nm = $pp.Name
    if (-not $nm) { $nm = '?' }
    $ans = [Windows.Forms.MessageBox]::Show(($S.PowerConfirm -f $nm), $S.Title, [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question, [Windows.Forms.MessageBoxDefaultButton]::Button2)
    if ($ans -ne [Windows.Forms.DialogResult]::Yes) { return }
    & powercfg /setactive $GuidHighPerf | Out-Null
    $code = $LASTEXITCODE
    if ($code -ne 0) { Write-LauncherLog ('powercfg failed ' + $code); Set-Status ($S.PowerFail -f $code) 'err'; return }
    Write-LauncherLog ('power plan changed by click: ' + $nm + ' (' + $pp.Guid + ') -> ' + $GuidHighPerf)
    Set-Status ($S.PowerDone -f $nm) 'ok'
    Update-OptInfo $false
}

function Invoke-ClearLogs {
    if ($script:Busy) { Set-Status $S.ClrBusy 'warn'; return }
    $files = @()
    if (Test-Path -LiteralPath $oldDir) { $files = @(Get-ChildItem -LiteralPath $oldDir -File -Filter '*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -Skip 3) }
    if ($files.Count -eq 0) { Set-Status $S.ClrLogsNone 'info'; return }
    $sum = [int64]0
    foreach ($f in $files) { $sum += $f.Length }
    $ans = [Windows.Forms.MessageBox]::Show(($S.ClrLogsAsk -f $files.Count, (Format-Size $sum)), $S.Title, [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question, [Windows.Forms.MessageBoxDefaultButton]::Button2)
    if ($ans -ne [Windows.Forms.DialogResult]::Yes) { return }
    $r = Remove-FolderFiles $oldDir 3 '*.log' -NoRecurse
    Write-LauncherLog ('old logs cleared by click: ' + $r.Removed + ' files, ' + $r.Bytes + ' bytes')
    Set-Status ($S.ClrLogsDone -f $r.Removed, (Format-Size $r.Bytes)) 'ok'
    Update-OptInfo $true
}

function Invoke-ClearDriverCache {
    if ($script:Busy) { Set-Status $S.ClrBusy 'warn'; return }
    $dirs = @(Get-DriverCacheDirs)
    $sum = [int64]0
    foreach ($d in $dirs) { $sum += (Get-DirSize $d).Bytes }
    if ($dirs.Count -eq 0 -or $sum -eq 0) { Set-Status $S.ClrCacheNone 'info'; return }
    $ans = [Windows.Forms.MessageBox]::Show(($S.ClrCacheAsk -f (Format-Size $sum)), $S.Title, [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Warning, [Windows.Forms.MessageBoxDefaultButton]::Button2)
    if ($ans -ne [Windows.Forms.DialogResult]::Yes) { return }
    $rem = [int64]0; $fail = 0; $skipped = 0
    foreach ($d in $dirs) { $r = Remove-FolderFiles $d 0 '*'; $rem += $r.Bytes; $fail += $r.Failed; if ($r.Skipped) { $skipped++ } }
    if ($skipped -gt 0) { Show-Message ($S.ClrLinkSkip -f $skipped) $S.ProblemTitle 'warn' }
    Write-LauncherLog ('driver shader cache cleared by click: ' + $rem + ' bytes, failed ' + $fail)
    Set-Status ($S.ClrCacheDone -f (Format-Size $rem), $fail) 'ok'
    Update-OptInfo $true
}

# ============================================================================
# Выбор режима и сборка команды / choices -> env and command
# ============================================================================
# Генерации кадров нужен апскейлер: без файлов fsr при апскейлере FSR или «выключен» она не работает
function Test-FsrFiles([string]$binDir) { return (Test-Path -LiteralPath (Join-Path $binDir 'fsr\amd_fidelityfx_loader_dx12.dll')) }
function Test-FgCanWork([string]$upscaler, [string]$binDir) {
    if (Test-FsrFiles $binDir) { return $true }
    return ($upscaler -ne 'fsr' -and $upscaler -ne 'off')
}
function Update-FgState {
    if (-not $ui.Fg) { return }
    $up = $UpValues[[Math]::Max(0, $ui.Up.SelectedIndex)]
    $can = Test-FgCanWork $up $bin
    if (-not $can -and $ui.Fg.SelectedIndex -ne 0) { $ui.Fg.SelectedIndex = 0 }
    $ui.Fg.Enabled = ($can -and (-not $script:Busy))
    if ($can) { $ui.FgNote.Text = $S.FgNote; $ui.FgNote.ForeColor = $cMuted }
    else { $ui.FgNote.Text = $S.FgNeedUp; $ui.FgNote.ForeColor = $cWarn }
}

function Get-Choices {
    $c = @{}
    $c.Fps      = $FpsValues[$ui.Fps.SelectedIndex]
    $c.Scale    = $ScaleValues[$ui.Scale.SelectedIndex]
    $c.Upscaler = $UpValues[$ui.Up.SelectedIndex]
    $c.FrameGen = $FgValues[$ui.Fg.SelectedIndex]
    $c.Light    = [Math]::Max(0, $ui.Rt.SelectedIndex)
    $c.Res      = $ResValues[$ui.Res.SelectedIndex]
    $c.Win      = $WinValues[$ui.Win.SelectedIndex]
    $c.Overlay  = $OvlValues[[Math]::Max(0, $ui.Ovl.SelectedIndex)]
    $c.GpuProf  = [bool]$ui.Gpu.Checked
    return $c
}

function Set-Choices([hashtable]$c) {
    $ui.Fps.SelectedIndex = [Math]::Max(0, [array]::IndexOf($FpsValues, $c.Fps))
    $ui.Scale.SelectedIndex = [Math]::Max(0, [array]::IndexOf($ScaleValues, $c.Scale))
    $upIdx = [array]::IndexOf($UpValues, $c.Upscaler)
    if ($upIdx -lt 0 -and $c.Upscaler -eq 'chancescale') {
        # сохранённый выбор ChanceScale, а пакет его не поддерживает: берём FSR
        $upIdx = [array]::IndexOf($UpValues, 'fsr')
        Write-LauncherLog $S.ChanceFallback
        Set-Status $S.ChanceFallback 'warn'
    }
    $ui.Up.SelectedIndex = [Math]::Max(0, $upIdx)
    $ui.Fg.SelectedIndex = [Math]::Max(0, [array]::IndexOf($FgValues, $c.FrameGen))
    # режим освещения пресетами не меняется: ключ Light есть только у явного вызова
    if ($c.ContainsKey('Light')) { $ui.Rt.SelectedIndex = [Math]::Max(0, [Math]::Min(3, [int]$c.Light)) }
    $ui.Res.SelectedIndex = [Math]::Max(0, [array]::IndexOf($ResValues, $c.Res))
    $ui.Win.SelectedIndex = [Math]::Max(0, [array]::IndexOf($WinValues, $c.Win))
    Update-FgState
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
    # без апскейлера генерация кадров не работает (движок: no frame generation in this run): переменные не ставим
    if (Test-FgCanWork $c.Upscaler $bin) {
        if ($c.FrameGen -eq 'mvfg') {
            $e['LARP_FRAME_GENERATION'] = '2x'
            $e['LARP_FRAME_GENERATOR'] = 'mvfg'
        } else {
            $e['LARP_FRAME_GENERATION'] = 'off'
        }
        if ($c.FrameGen -eq 'xess') { $e['LARP_XESS_FG'] = '2' }
    }
    # панель статистики: по умолчанию средняя, «выключена» — переменная не ставится
    $ovl = 'medium'
    if ($c.Overlay) { $ovl = $c.Overlay }
    if ($ovl -eq 'mini' -or $ovl -eq 'medium') { $e['LARP_PERF_OVERLAY'] = $ovl }
    if ($c.GpuProf) { $e['LARP_GPU_PROFILE'] = '1' }
    # разрешение и режим окна: только если выбрано не «по умолчанию»
    if ($c.Res -and $c.Res -ne 'default') { $e['LARP_RESOLUTION'] = $c.Res }
    if ($c.Win -eq 'borderless') { $e['LARP_DISPLAY_MODE'] = 'borderless' }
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
    # Папка замен шейдеров и программный RT идут только вместе: без программного RT
    # замены (64 шейдера с аппаратными ray query) драйвер на DXR 1.0 отклоняет, и свет ломается.
    # Режим освещения: 0 чисто; 1 только замены; 2 программный RT, все лучи мимо; 3 программный RT настоящий
    $lm = 0
    if ($null -ne $c.Light) { $lm = [int]$c.Light }
    if ($lm -ge 2) { $e['LARP_SOFT_RT'] = '1' }
    if ($lm -eq 2) { $e['LARP_SOFT_RT_MISS'] = '1' }
    if ($lm -ge 1) { $e['LARP_SHADER_REPLACE'] = Join-Path $bin 'shader-replace-softrt' }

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
    if ((Get-FailureKind $text $code) -eq 'image') { return $S.KnownImage }
    if ($text -match '(?m)^build\s+unknown \(') { return $S.KnownBuild }
    if ($text -match '(?m)^gpu\s+[^\r\n]*vendor 0x1002' -or ($text -notmatch '(?m)^gpu\s' -and $text -match 'vendor=0x1002')) { return $S.KnownAmd }
    if ($text -match 'enhanced barriers|host device: unsupported GPU' -or $code -eq 78) { return $S.KnownNv }
    $k = Get-FailureKind $text $code
    if ($k -eq 'image') { return $S.KnownImage }
    if ($k -eq 'gpu') { return $S.KnownDevice }
    if ($k -eq 'oom') { return $S.KnownOom }
    if ($code -ne 0) { return $S.KnownGeneric }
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

# ============================================================================
# Живая статистика / live stats strip (счётчики читает фоновый поток раз в секунду, окно только рисует)
# ============================================================================
$script:StatSync = $null
$script:StatPs = $null
$script:StatRs = $null
$script:StatRes = $null
$script:StatWorker = @'
$ErrorActionPreference = 'SilentlyContinue'
$ci = [Globalization.CultureInfo]::InvariantCulture
function Clamp([double]$v) { if ($v -lt 0) { return 0.0 }; if ($v -gt 100) { return 100.0 }; return $v }
# --- ЦП: постоянные счётчики по логическим ядрам ---
$coreCtr = @(); $totCtr = $null
try {
    foreach ($cfg in @(@('Processor Information', '^\d+,\d+$', '_Total'), @('Processor', '^\d+$', '_Total'))) {
        $names = @((New-Object Diagnostics.PerformanceCounterCategory($cfg[0])).GetInstanceNames() | Where-Object { $_ -match $cfg[1] })
        if ($names.Count -eq 0) { continue }
        $names = @($names | Sort-Object { [int](($_ -split ',')[0]) }, { [int](($_ -split ',')[-1]) })
        foreach ($n in $names) { $coreCtr += New-Object Diagnostics.PerformanceCounter($cfg[0], '% Processor Time', $n, $true) }
        $totCtr = New-Object Diagnostics.PerformanceCounter($cfg[0], '% Processor Time', $cfg[2], $true)
        break
    }
    foreach ($c in $coreCtr) { [void]$c.NextValue() }
    if ($totCtr) { [void]$totCtr.NextValue() }
} catch { $coreCtr = @(); $totCtr = $null }
# --- ВРАМ всего: реестр (HardwareInformation.qwMemorySize), иначе один раз nvidia-smi ---
$vramTotal = $null
try {
    $best = 0.0
    $root = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    foreach ($k in (Get-ChildItem $root)) {
        if ($k.PSChildName -notmatch '^\d{4}$') { continue }
        $v = (Get-ItemProperty -LiteralPath $k.PSPath).'HardwareInformation.qwMemorySize'
        if ($v -is [byte[]]) { $v = [BitConverter]::ToUInt64(($v + (New-Object byte[] 8))[0..7], 0) }
        if ($null -ne $v -and [double]$v -gt $best) { $best = [double]$v }
    }
    if ($best -gt 0) { $vramTotal = $best / 1MB }
} catch { }
if (-not $vramTotal) {
    try {
        $smi = Join-Path $env:SystemRoot 'System32\nvidia-smi.exe'
        if (-not (Test-Path -LiteralPath $smi)) { $smi = 'nvidia-smi' }
        $psi = New-Object Diagnostics.ProcessStartInfo($smi, '--query-gpu=memory.total --format=csv,noheader,nounits')
        $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.CreateNoWindow = $true
        $pr = [Diagnostics.Process]::Start($psi)
        if ($pr.WaitForExit(4000)) {
            $m = [regex]::Match($pr.StandardOutput.ReadToEnd(), '\d+')
            if ($m.Success) { $vramTotal = [double]$m.Value }
        } else { try { $pr.Kill() } catch { } }
    } catch { }
}
$sync.VramTotalMb = $vramTotal
# --- Видеокарта: GPU Engine (сумма 3D) и GPU Adapter Memory (выделенная память) читаются одной выборкой категории ---
$engCat = $null; $memCat = $null
try { if ([Diagnostics.PerformanceCounterCategory]::Exists('GPU Engine')) { $engCat = New-Object Diagnostics.PerformanceCounterCategory('GPU Engine') } } catch { }
try { if ([Diagnostics.PerformanceCounterCategory]::Exists('GPU Adapter Memory')) { $memCat = New-Object Diagnostics.PerformanceCounterCategory('GPU Adapter Memory') } } catch { }
$prev = @{}
function Read-Engine {
    # возвращает @{ luid = сумма 3D-нагрузки } или $null, если счётчиков нет / нет предыдущей выборки
    $col = $engCat.ReadCategory()
    $dc = $col['Utilization Percentage']
    if ($null -eq $dc) { return $null }
    $sums = @{}; $cur = @{}; $have = $false
    foreach ($key in $dc.Keys) {
        $smp = $dc[$key].Sample
        $cur[$key] = $smp
        if ($key -notmatch 'engtype_3D') { continue }
        if (-not $prev.ContainsKey($key)) { continue }
        $have = $true
        $l = [regex]::Match($key, 'luid_0x[0-9A-Fa-f]+_0x[0-9A-Fa-f]+').Value
        $val = [Diagnostics.CounterSample]::Calculate($prev[$key], $smp)
        if (-not $sums.ContainsKey($l)) { $sums[$l] = 0.0 }
        $sums[$l] += $val
    }
    $script:prev = $cur
    return $sums
}
if ($engCat) { try { [void](Read-Engine) } catch { } }
$sync.Ready = $true
while (-not $sync.Stop) {
    if (-not $sync.Pause) {
        # ЦП
        try {
            if ($coreCtr.Count -gt 0) {
                $arr = New-Object 'double[]' $coreCtr.Count
                for ($i = 0; $i -lt $coreCtr.Count; $i++) { $arr[$i] = Clamp $coreCtr[$i].NextValue() }
                $sync.Cores = $arr
                if ($totCtr) { $sync.CpuTotal = Clamp $totCtr.NextValue() } else { $sync.CpuTotal = ($arr | Measure-Object -Average).Average }
            }
        } catch { $sync.Cores = $null; $sync.CpuTotal = $null }
        # память и видеокарта
        $luid = $null; $vramUsed = $null
        try {
            if ($memCat) {
                $dc = $memCat.ReadCategory()['Dedicated Usage']
                if ($dc) {
                    $mx = -1.0
                    foreach ($key in $dc.Keys) {
                        $raw = [double]$dc[$key].Sample.RawValue
                        if ($raw -gt $mx) { $mx = $raw; $vramUsed = $raw / 1MB; $luid = [regex]::Match($key, 'luid_0x[0-9A-Fa-f]+_0x[0-9A-Fa-f]+').Value }
                    }
                }
            }
        } catch { $vramUsed = $null }
        $sync.VramUsedMb = $vramUsed
        $gpu = $null
        try {
            if ($engCat) {
                $sums = Read-Engine
                if ($null -ne $sums -and $sums.Count -gt 0) {
                    if ($luid -and $sums.ContainsKey($luid)) { $gpu = Clamp $sums[$luid] }
                    elseif (-not $luid) { $gpu = Clamp (($sums.Values | Measure-Object -Maximum).Maximum) }
                    else { $gpu = 0.0 }
                }
            }
        } catch { $gpu = $null }
        $sync.Gpu = $gpu
        # ОЗУ
        try {
            $m = [SamogonMem]::Get()
            if ($m[0] -gt 0) { $sync.RamTotalMb = $m[0] / 1MB; $sync.RamUsedMb = ($m[0] - $m[1]) / 1MB }
        } catch { $sync.RamTotalMb = $null; $sync.RamUsedMb = $null }
        $sync.Stamp = [Environment]::TickCount
    }
    for ($t = 0; $t -lt 10 -and -not $sync.Stop; $t++) { Start-Sleep -Milliseconds 100 }
}
foreach ($c in $coreCtr) { try { $c.Dispose() } catch { } }
if ($totCtr) { try { $totCtr.Dispose() } catch { } }
'@

function Start-StatWorker {
    try {
        $sync = [hashtable]::Synchronized(@{
            Stop = $false; Pause = $false; Ready = $false; Stamp = 0
            Cores = $null; CpuTotal = $null; Gpu = $null
            VramUsedMb = $null; VramTotalMb = $null; RamUsedMb = $null; RamTotalMb = $null
        })
        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = 'MTA'
        $rs.Open()
        $rs.SessionStateProxy.SetVariable('sync', $sync)
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        [void]$ps.AddScript($script:StatWorker)
        [void]$ps.BeginInvoke()
        $script:StatSync = $sync
        $script:StatPs = $ps
        $script:StatRs = $rs
    } catch { Write-LauncherLog ('stats start: ' + $_.Exception.Message) }
}

function Stop-StatWorker {
    try { if ($script:StatSync) { $script:StatSync.Stop = $true } } catch { }
    try {
        if ($script:StatPs) {
            $h = $script:StatPs.BeginStop($null, $null)
            [void]$h.AsyncWaitHandle.WaitOne(1500)
            $script:StatPs.Dispose()
        }
    } catch { }
    try { if ($script:StatRs) { $script:StatRs.Dispose() } } catch { }
    $script:StatPs = $null; $script:StatRs = $null
    if ($script:StatRes) {
        foreach ($o in $script:StatRes.Values) { try { $o.Dispose() } catch { } }
        $script:StatRes = $null
    }
}

function Format-Gb([double]$mb) { return (($mb / 1024).ToString('0.0')) }

function Get-StatRes {
    if (-not $script:StatRes) {
        $script:StatRes = @{
            FLabel = [Drawing.Font]::new('Segoe UI', 8.5)
            FValue = [Drawing.Font]::new('Segoe UI Semibold', 12.5)
            FSub   = [Drawing.Font]::new('Segoe UI', 9)
            BTrack = New-Object Drawing.SolidBrush $cTrack
            BFill  = New-Object Drawing.SolidBrush $cAmber
            BHot   = New-Object Drawing.SolidBrush $cErr
            BMuted = New-Object Drawing.SolidBrush $cMuted
            BCream = New-Object Drawing.SolidBrush $cCream
            BDim   = New-Object Drawing.SolidBrush $cDim
            PLine  = New-Object Drawing.Pen $cBorder
            SfR    = New-Object Drawing.StringFormat
            SfL    = New-Object Drawing.StringFormat
        }
        $script:StatRes.SfR.Alignment = [Drawing.StringAlignment]::Far
        $script:StatRes.SfR.FormatFlags = [Drawing.StringFormatFlags]::NoWrap
        $script:StatRes.SfL.FormatFlags = [Drawing.StringFormatFlags]::NoWrap
    }
    return $script:StatRes
}

function Fill-Pill($g, $brush, [double]$x, [double]$y, [double]$w, [double]$h) {
    if ($w -lt 1) { return }
    $r = [Math]::Min($h, $w) / 2.0
    $d = $r * 2
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $p.AddArc([single]$x, [single]$y, [single]$d, [single]$d, 180, 90)
    $p.AddArc([single]($x + $w - $d), [single]$y, [single]$d, [single]$d, 270, 90)
    $p.AddArc([single]($x + $w - $d), [single]($y + $h - $d), [single]$d, [single]$d, 0, 90)
    $p.AddArc([single]$x, [single]($y + $h - $d), [single]$d, [single]$d, 90, 90)
    $p.CloseFigure()
    $g.FillPath($brush, $p)
    $p.Dispose()
}

function Draw-StatCard($g, $R, [double]$x, [double]$w, [string]$label, $pct, [string]$sub) {
    $na = ($null -eq $pct)
    $g.DrawString($label, $R.FLabel, $R.BMuted, [single]$x, [single]10)
    $valText = $S.StatNa
    if (-not $na) { $valText = ('{0:0}%' -f $pct) }
    $vb = $R.BCream
    if ((-not $na) -and $pct -ge 90) { $vb = $R.BHot }
    $rect = [Drawing.RectangleF]::new([single]$x, [single]5, [single]$w, [single]24)
    $g.DrawString($valText, $R.FValue, $vb, $rect, $R.SfR)
    Fill-Pill $g $R.BTrack $x 38 $w 6
    if (-not $na) {
        $fb = $R.BFill
        if ($pct -ge 90) { $fb = $R.BHot }
        Fill-Pill $g $fb $x 38 ([Math]::Max(6, $w * $pct / 100.0)) 6
    }
    $rect2 = [Drawing.RectangleF]::new([single]$x, [single]52, [single]$w, [single]18)
    $g.DrawString($sub, $R.FSub, $R.BMuted, $rect2, $R.SfR)
}

function Draw-StatsStrip($g, [int]$W, [int]$H) {
    $R = Get-StatRes
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $st = $script:Stat
    # ЦП по ядрам: по тонкому столбику на каждое логическое ядро
    $cx = 18.0; $cw = 292.0
    $g.DrawString($S.StatCpu, $R.FLabel, $R.BMuted, [single]$cx, [single]10)
    $cores = $st.Cores
    $ct = $S.StatNa
    if ($null -ne $st.CpuTotal) { $ct = ('{0:0}%' -f $st.CpuTotal) }
    $cb = $R.BCream
    if (($null -ne $st.CpuTotal) -and $st.CpuTotal -ge 90) { $cb = $R.BHot }
    $g.DrawString($ct, $R.FValue, $cb, [Drawing.RectangleF]::new([single]$cx, [single]5, [single]$cw, [single]24), $R.SfR)
    if ($cores -and $cores.Count -gt 0) {
        $n = $cores.Count
        $gap = 5.0
        $bw = [Math]::Min(18.0, ($cw - $gap * ($n - 1)) / $n)
        if ($bw -lt 2) { $bw = 2 }
        $top = 36.0; $bh = 46.0
        for ($i = 0; $i -lt $n; $i++) {
            $bx = $cx + $i * ($bw + $gap)
            Fill-Pill $g $R.BTrack $bx $top $bw $bh
            $v = [double]$cores[$i]
            $fh = [Math]::Max(3.0, $bh * $v / 100.0)
            $fb = $R.BFill
            if ($v -ge 90) { $fb = $R.BHot }
            Fill-Pill $g $fb $bx ($top + $bh - $fh) $bw $fh
        }
    } else {
        $g.DrawString($S.StatNa, $R.FSub, $R.BMuted, [single]$cx, [single]44)
    }
    # разделители
    foreach ($lx in @(328, 498, 668)) { $g.DrawLine($R.PLine, [single]$lx, [single]14, [single]$lx, [single]($H - 14)) }
    # видеокарта
    Draw-StatCard $g $R 342 144 $S.StatGpu $st.Gpu $S.StatGpuSub
    # видеопамять
    $vp = $null; $vs = $S.StatNa
    if ($null -ne $st.VramUsedMb) {
        if ($st.VramTotalMb) {
            $vp = [Math]::Min(100.0, 100.0 * $st.VramUsedMb / $st.VramTotalMb)
            $vs = ('{0} / {1} {2}' -f (Format-Gb $st.VramUsedMb), (Format-Gb $st.VramTotalMb), $S.StatGb)
        } else { $vs = ('{0} {1}' -f (Format-Gb $st.VramUsedMb), $S.StatGb) }
    }
    Draw-StatCard $g $R 512 144 $S.StatVram $vp $vs
    # оперативная память
    $rp = $null; $rs2 = $S.StatNa
    if ($st.RamTotalMb) {
        $rp = [Math]::Min(100.0, 100.0 * $st.RamUsedMb / $st.RamTotalMb)
        $rs2 = ('{0} / {1} {2}' -f (Format-Gb $st.RamUsedMb), (Format-Gb $st.RamTotalMb), $S.StatGb)
    }
    Draw-StatCard $g $R 682 144 $S.StatRam $rp $rs2
}

function Update-Stats {
    # раз в секунду: берём готовые числа от фонового потока и перерисовываем полосу; в свёрнутом окне ничего не делаем
    if (-not $script:StatSync) { return }
    if ($ui.Form.WindowState -eq [Windows.Forms.FormWindowState]::Minimized) { $script:StatSync.Pause = $true; return }
    $script:StatSync.Pause = $false
    $sy = $script:StatSync
    $script:Stat = @{
        Cores = $sy.Cores; CpuTotal = $sy.CpuTotal; Gpu = $sy.Gpu
        VramUsedMb = $sy.VramUsedMb; VramTotalMb = $sy.VramTotalMb
        RamUsedMb = $sy.RamUsedMb; RamTotalMb = $sy.RamTotalMb
    }
    if ($ui.Stats) { $ui.Stats.Invalidate() }
}

$script:Stat = @{ Cores = $null; CpuTotal = $null; Gpu = $null; VramUsedMb = $null; VramTotalMb = $null; RamUsedMb = $null; RamTotalMb = $null }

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

function New-Toggle([string]$text, [int]$x, [int]$y, [int]$w, [int]$h, $font) {
    # переключатель-кнопка в стиле «Трассировки»: янтарный, когда включён
    $c = New-Object Windows.Forms.CheckBox
    $c.Text = $text
    $c.Appearance = 'Button'
    $c.TextAlign = 'MiddleCenter'
    $c.Location = [Drawing.Point]::new($x, $y)
    $c.Size = [Drawing.Size]::new($w, $h)
    $c.FlatStyle = 'Flat'
    $c.FlatAppearance.BorderSize = 1
    $c.FlatAppearance.BorderColor = $cBorder
    $c.FlatAppearance.CheckedBackColor = $cAmber
    $c.FlatAppearance.MouseOverBackColor = $cPanelHi
    $c.FlatAppearance.MouseDownBackColor = $cPanelDn
    $c.BackColor = $cPanel
    $c.ForeColor = $cCream
    $c.Font = $font
    $c.Cursor = [Windows.Forms.Cursors]::Hand
    $c.Checked = $false
    $c.Add_CheckedChanged({
        param($snd, $ea)
        Invoke-Safe { if ($snd.Checked) { $snd.ForeColor = $cBg } else { $snd.ForeColor = $cCream } }
    })
    return $c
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
    Set-RunEnabled ((-not $on) -and $script:PackageOk -and (Test-ExeFile (Get-ExePath)) -and ((Get-PeKind (Get-ExePath)) -eq 'x64'))
    $ui.Pick.Enabled = (-not $on)
    $ui.Progress.Visible = $on
    # во время работы игры настройки не меняем: игра уже получила свои значения
    $ui.File.ReadOnly = $on
    foreach ($ctl in @($ui.RBal, $ui.RQual, $ui.RMax, $ui.Adv, $ui.Fps, $ui.Scale, $ui.Up, $ui.Fg, $ui.Res, $ui.Win, $ui.Rt, $ui.Prio, $ui.Aff, $ui.Hints, $ui.Ovl, $ui.Gpu, $ui.ClrLogs, $ui.ClrCache)) { $ctl.Enabled = (-not $on) }
    Update-FgState
}

function Sync-PresetRadio {
    # радио-кнопка режима горит, только если значения совпадают с пресетом; иначе «свой набор»
    if ($script:SyncingRadio -or $script:Applying) { return }
    $c = Get-Choices
    $match = ''
    foreach ($n in @('balanced', 'quality', 'max')) {
        $p = $Presets[$n]
        if ($p.Fps -eq $c.Fps -and $p.Scale -eq $c.Scale -and $p.Upscaler -eq $c.Upscaler -and $p.FrameGen -eq $c.FrameGen -and $c.Res -eq $p.Res -and $c.Win -eq $p.Win) { $match = $n; break }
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
    $peBad = $false
    if ($okFile -and (Get-PeKind $exe) -ne 'x64') { $peBad = $true; $okFile = $false }
    if ($peBad) {
        $msgs += $S.PeBad
    } elseif (-not $okFile) {
        if ($exe -eq '') { $msgs += $S.NoFile } else { $msgs += $S.NotExe }
    } elseif ($script:Expected -and ([IO.Path]::GetFileName($exe) -ine $script:Expected)) {
        $msgs += $S.NameWarn
    }
    if ($script:PkgMissing.Count -gt 0) { $msgs += ($S.PkgWarn -f ($script:PkgMissing -join ', ')) }
    foreach ($w in $script:RunWarns) { $msgs += $w }
    Update-FgState
    $c = Get-Choices
    if ($c.FrameGen -ne 'off' -and $c.Upscaler -ne 'fsr' -and $c.FrameGen -ne 'xess') { $msgs += $S.WarnFgFsr }
    if ($c.Upscaler -eq 'chancescale' -and $c.Scale -eq 'native') { $msgs += $S.WarnChance }
    if ($c.Light -ge 1 -and -not (Test-Path -LiteralPath (Join-Path $bin 'shader-replace-softrt'))) { $msgs += $S.LightNoFiles }
    $ui.Warn.Text = ($msgs -join ' ')
    $ui.Warn.ForeColor = $(if ($peBad) { $cErr } else { $cWarn })
    Set-RunEnabled ($okFile -and (-not $script:Busy) -and $script:PackageOk)
    Sync-PresetRadio
}

function Set-Preset([string]$name) {
    $p = $Presets[$name]
    $c = @{ Fps = $p.Fps; Scale = $p.Scale; Upscaler = $p.Upscaler; FrameGen = $p.FrameGen; Res = $p.Res; Win = $p.Win }
    $script:Applying = $true
    try { Set-Choices $c } finally { $script:Applying = $false }
    Update-Warnings
}

function Update-Layout {
    # высота окна подстраивается под видимые строки; ничего не обрезается
    $expanded = $script:AdvOpen
    $ui.OptBox.Visible = $script:OptOpen
    if ($script:OptOpen) { $ui.AdvPanel.Height = 190 + 88 + 36 + 38 + 302 } else { $ui.AdvPanel.Height = 190 + 88 + 36 + 38 }
    Set-Round $ui.AdvPanel 14
    if ($script:OptOpen) { $ui.OptToggle.Text = $S.OptToggleHide } else { $ui.OptToggle.Text = $S.OptToggleShow }
    if ($expanded) { $base = $ui.AdvPanel.Bottom + 14 } else { $base = $ui.Adv.Bottom + 14 }
    $maxB = 0
    foreach ($ctl in $ui.Lower) {
        $ctl.Top = $base + [int]$ctl.Tag
        if ($ctl.Bottom -gt $maxB) { $maxB = $ctl.Bottom }
    }
    if ($expanded) { $ui.Adv.Text = $S.AdvHide } else { $ui.Adv.Text = $S.AdvShow }
    # если окно не помещается на экране, включается прокрутка, а не обрезание
    $want = $maxB + 18
    $cap = [Windows.Forms.Screen]::FromControl($ui.Form).WorkingArea.Height - 50
    if ($want -gt $cap) {
        $ui.Form.AutoScroll = $true
        $ui.Form.AutoScrollMinSize = [Drawing.Size]::new(880, $want)
        $ui.Form.ClientSize = [Drawing.Size]::new(900, $cap)
    } else {
        $ui.Form.AutoScroll = $false
        $ui.Form.ClientSize = [Drawing.Size]::new(900, $want)
    }
}

# ============================================================================
# Запуск и завершение / start and finish
# ============================================================================
function Start-Game {
    if ($script:Busy) { return }
    $exe = Get-ExePath
    if (-not (Test-ExeFile $exe)) { Set-Status $S.NotExe 'err'; return }
    if ((Get-PeKind $exe) -ne 'x64') { Set-Status $S.PeBad 'err'; return }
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
    Write-LauncherLog ('lighting mode: ' + $c.Light + ' ' + $S.LightLabels[[int]$c.Light])
    Write-LauncherLog ('start: ' + $plan.Line)
    Start-HeapProbe
    try {
        # Окно cmd скрыто, а не «без нового окна»: тогда закрытие окна лаунчера не гасит игру.
        # Рабочая папка = папка пакета, как у launch-aura.ps1 (Set-Location $here).
        $script:Proc = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\cmd.exe') -ArgumentList ('/d /s /c "' + $plan.Line + '"') -WorkingDirectory $here -WindowStyle Hidden -PassThru
        # Без обращения к Handle код выхода потом не читается (PowerShell 5.1)
        $null = $script:Proc.Handle
    } catch {
        Write-LauncherLog ('start failed: ' + $_.Exception.Message)
        Show-Message ($S.LaunchFail -f $_.Exception.Message) $S.ProblemTitle 'err'
        return
    }
    $script:GamePid = 0
    $script:AffState = ''
    $script:PlayLogPos = 0
    $script:PlayLogTail = ''
    try { if (Test-Path -LiteralPath $playLog) { $script:PlayLogPos = [int64](Get-Item -LiteralPath $playLog).Length } } catch { }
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
    $script:AffState = ''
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
    if ($ui.Hints.Checked -and $text) {
        try { Write-LauncherLog ('frame hints: ' + (Get-FrameHints $text).Text) } catch { Write-LauncherLog ('frame hints: ' + $_.Exception.Message) }
    }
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
                        try { Set-GameTuning $script:GamePid } catch { Write-LauncherLog ('tuning: ' + $_.Exception.Message) }
                    }
                } catch { }
            }
            if ($script:AffState -eq 'pending' -and $script:GamePid -ne 0 -and (Test-ShadersDone)) {
                if (Set-GameAffinity $script:GamePid) { $script:AffState = 'applied' } else { $script:AffState = 'failed' }
            }
            $affNote = ''
            if ($script:AffState -eq 'pending') { $affNote = ' ' + $S.AffWait }
            elseif ($script:AffState -eq 'applied') { $affNote = ' ' + $S.AffApplied }
            $pct = Read-LogPercent
            if ($null -ne $pct -and $pct -lt 100) {
                Set-Progress ([int][Math]::Round($pct * 10))
                Set-Status (($S.Compiling -f ([Math]::Round($pct, 1))) + $affNote) 'info'
            } elseif ($script:GamePid -ne 0) {
                Set-Progress 1000
                Set-Status ($S.Running + $affNote) 'ok'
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
        $script:DiagProc = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $diagScript + '"'), '-PackageRoot', ('"' + $(if ($here.EndsWith('\')) { $here + '\' } else { $here }) + '"')) -PassThru
        $ui.Diag.Enabled = $false
        Set-Status $S.DiagWait 'info'
    } catch { Write-LauncherLog ('diag: ' + $_.Exception.Message); Set-Status $S.DiagMissing 'warn' }
}

function Get-FileHash256([string]$path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $fs = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        try { return ([BitConverter]::ToString($sha.ComputeHash($fs)) -replace '-', '') } finally { $fs.Dispose() }
    } finally { $sha.Dispose() }
}

# Ядро: файлы держатся открытыми (запись запрещена другим) до конца запуска от администратора (макс. 3 минуты).
# $Ask: scriptblock(text, warn) -> bool; $Launch: scriptblock(cmdPath) -> Process. Возврат: missing|declined|changed|timeout|ok
function Invoke-FixCore([string]$cmdPath, [string]$exePath, [string]$pinPath, [scriptblock]$Ask, [scriptblock]$Launch, [int]$MaxWaitSec = 180) {
    if (-not (Test-Path -LiteralPath $cmdPath)) { return 'missing' }
    $h1 = Get-FileHash256 $cmdPath
    $hExe = 'файл не найден'
    if (Test-Path -LiteralPath $exePath) { $hExe = Get-FileHash256 $exePath }
    $warn = ''; $old = ''; $tofu = $false
    if (Test-Path -LiteralPath $pinPath) { $old = ([IO.File]::ReadAllText($pinPath)).Trim() }
    if ($old) { if ($old -ne $h1) { $warn = "`n`n" + $S.FixHashWarn } } else { $tofu = $true }
    $txt = $S.FixConfirm + "`n`n" + $cmdPath + "`nSHA-256: " + $h1 + "`n`n" + $exePath + "`nSHA-256: " + $hExe + $warn
    if ($tofu) { $txt += "`n`n" + $S.FixTofu }
    if (-not (& $Ask $txt ([bool]$warn))) { return 'declined' }
    $locks = New-Object Collections.Generic.List[IO.FileStream]
    try {
        $sC = [IO.File]::Open($cmdPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read); $locks.Add($sC)
        $e2 = 'файл не найден'
        if (Test-Path -LiteralPath $exePath) {
            $sE = [IO.File]::Open($exePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read); $locks.Add($sE)
            $e2 = Get-StreamHash256 $sE
        }
        $h2 = Get-StreamHash256 $sC
        if ($h2 -ne $h1 -or $e2 -ne $hExe) { return 'changed' }
        # файл с хэшем: тоже под замком (запись другим запрещена), перечитываем уже из открытого потока
        $dir = Split-Path -Parent $pinPath
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $sP = [IO.File]::Open($pinPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::Read); $locks.Add($sP)
        $rd = New-Object IO.StreamReader($sP, (New-Object Text.UTF8Encoding($false)), $true, 256, $true)
        $cur = $rd.ReadToEnd().Trim()
        if ($cur -ne $old) { return 'changed' }
        $proc = & $Launch $cmdPath
        if (-not $cur) {
            # хэш запоминаем только после успешного запуска (отказ в UAC бросает исключение выше)
            $b = (New-Object Text.UTF8Encoding($false)).GetBytes($h1)
            [void]$sP.Seek(0, [IO.SeekOrigin]::Begin); $sP.SetLength(0); $sP.Write($b, 0, $b.Length); $sP.Flush()
        }
        if ($proc) {
            $t0 = Get-Date
            while (-not $proc.HasExited -and ((Get-Date) - $t0).TotalSeconds -lt $MaxWaitSec) {
                Start-Sleep -Milliseconds 200; [Windows.Forms.Application]::DoEvents()
            }
            if (-not $proc.HasExited) { return 'timeout' }
        }
        return 'ok'
    } finally { foreach ($l in $locks) { try { $l.Dispose() } catch { } } }
}

function Invoke-Fix {
    if ($script:FixBusy) { return }
    $script:FixBusy = $true
    if ($ui.Fix) { $ui.Fix.Enabled = $false }
    try {
        $ask = {
            param($t, $w)
            $icon = [Windows.Forms.MessageBoxIcon]::Question; $def = [Windows.Forms.MessageBoxDefaultButton]::Button1
            if ($w) { $icon = [Windows.Forms.MessageBoxIcon]::Warning; $def = [Windows.Forms.MessageBoxDefaultButton]::Button2 }
            return ([Windows.Forms.MessageBox]::Show($t, $S.Title, [Windows.Forms.MessageBoxButtons]::YesNo, $icon, $def) -eq [Windows.Forms.DialogResult]::Yes)
        }
        $launch = { param($c) Start-Process -FilePath $c -Verb RunAs -PassThru }
        $r = Invoke-FixCore $fixCmd $auraExe (Join-Path $logsDir 'fix-hash.txt') $ask $launch
        switch ($r) {
            'missing' { Set-Status $S.FixMissing 'err' }
            'changed' { Write-LauncherLog 'fix nvidia: файлы изменились после подтверждения, отмена'; Set-Status $S.FixChanged 'err' }
            'timeout' { Write-LauncherLog 'fix nvidia: запуск не завершился за отведённое время, замки сняты'; Set-Status 'Исправление ещё выполняется или не завершилось за 3 минуты; замки на файлах сняты.' 'err' }
            'ok' { Write-LauncherLog 'fix nvidia: finished (elevated run, files locked)' }
        }
    } catch {
        Write-LauncherLog ('fix nvidia: ' + $_.Exception.Message)
        Set-Status ($S.FixFail -f $_.Exception.Message) 'err'
    } finally {
        $script:FixBusy = $false
        try { if ($ui.Fix) { $ui.Fix.Enabled = $true } } catch { }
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
    $form.Text = $S.Title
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

    # полоса статистики под шапкой: одна скруглённая панель, рисуется вручную
    $statH = 92
    $statShift = $statH + 8
    $sp = New-Object Windows.Forms.Panel
    $sp.Location = [Drawing.Point]::new(30, 110)
    $sp.Size = [Drawing.Size]::new(840, $statH)
    $sp.BackColor = $cPanel
    try { [Windows.Forms.Control].GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance,NonPublic').SetValue($sp, $true, $null) } catch { }
    Set-Round $sp 14
    $sp.Add_Paint({
        param($snd, $ea)
        Invoke-Safe { Draw-StatsStrip $ea.Graphics $snd.Width $snd.Height }
    })
    $ui.Stats = $sp
    $form.Controls.Add($sp)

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
    $ui.AdvPanel.Size = [Drawing.Size]::new(840, 278)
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
    $ui.Up = New-Combo ([string[]]@($S.UpLabels | Select-Object -First $UpValues.Count)) 200 $rowY[2] 380
    $ui.Fg = New-Combo ([string[]]$S.FgLabels) 200 $rowY[3] 380
    foreach ($cb in @($ui.Fps, $ui.Scale, $ui.Up, $ui.Fg)) {
        $cb.Add_SelectedIndexChanged({ Invoke-Safe { Update-Warnings } })
        $ui.AdvPanel.Controls.Add($cb)
    }
    $ui.FgNote = New-Lbl $S.FgNote 600 ($rowY[3] + 2) 226 40 $fSmall $cMuted
    $ui.AdvPanel.Controls.Add($ui.FgNote)

    # разрешение вывода и режим окна (под генерацией кадров)
    $ui.AdvPanel.Controls.Add((New-Lbl $S.LblRes 18 160 170 24 $fBody $cCream))
    $ui.Res = New-Combo ([string[]]$S.ResLabels) 200 156 380
    $ui.AdvPanel.Controls.Add((New-Lbl $S.ResNote 200 184 626 20 $fSmall $cMuted))
    $ui.AdvPanel.Controls.Add((New-Lbl $S.LblWin 18 208 170 24 $fBody $cCream))
    $ui.Win = New-Combo ([string[]]$S.WinLabels) 200 204 380
    foreach ($cb in @($ui.Res, $ui.Win)) {
        $cb.SelectedIndex = 0
        $cb.Add_SelectedIndexChanged({ Invoke-Safe { Update-Warnings } })
        $ui.AdvPanel.Controls.Add($cb)
    }

    $ui.AdvPanel.Controls.Add((New-Lbl $S.LblLight 18 244 176 44 $fBody $cCream))
    $ui.Rt = New-Combo ([string[]]$S.LightLabels) 200 248 380
    $ui.Rt.SelectedIndex = 0
    $ui.LightHint = New-Lbl $S.LightHints[0] 200 276 626 38 $fSmall $cMuted
    $ui.Rt.Add_SelectedIndexChanged({
        Invoke-Safe {
            $ix = [Math]::Max(0, $ui.Rt.SelectedIndex)
            $ui.LightHint.Text = $S.LightHints[$ix]
            Update-Warnings
        }
    })
    $ui.AdvPanel.Controls.Add($ui.LightHint)
    $ui.AdvPanel.Controls.Add($ui.Rt)

    # группа «Оптимизации»: всё выключено или только для чтения, без сохранения между запусками
    $ui.OptToggle = New-Object Windows.Forms.Button
    $ui.OptToggle.Location = [Drawing.Point]::new(12, 318)
    $ui.OptToggle.Size = [Drawing.Size]::new(560, 30)
    $ui.OptToggle.FlatStyle = 'Flat'
    $ui.OptToggle.FlatAppearance.BorderSize = 0
    $ui.OptToggle.FlatAppearance.MouseOverBackColor = $cPanel
    $ui.OptToggle.FlatAppearance.MouseDownBackColor = $cPanel
    $ui.OptToggle.BackColor = $cPanel
    $ui.OptToggle.ForeColor = $cAmberHi
    $ui.OptToggle.Font = [Drawing.Font]::new('Segoe UI', 10.5, [Drawing.FontStyle]::Bold)
    $ui.OptToggle.TextAlign = 'MiddleLeft'
    $ui.OptToggle.Cursor = [Windows.Forms.Cursors]::Hand
    $ui.OptToggle.Text = $S.OptToggleShow
    $ui.OptToggle.Add_Click({
        Invoke-Safe {
            $script:OptOpen = -not $script:OptOpen
            if ($script:OptOpen) { Update-OptInfo $false }
            Update-Layout
        }
    })
    $ui.AdvPanel.Controls.Add($ui.OptToggle)

    $ui.OptBox = New-Object Windows.Forms.Panel
    $ui.OptBox.Location = [Drawing.Point]::new(0, 352)
    $ui.OptBox.Size = [Drawing.Size]::new(840, 302)
    $ui.OptBox.BackColor = $cPanel
    $ui.OptBox.Visible = $false
    $ui.AdvPanel.Controls.Add($ui.OptBox)

    $ui.OptBox.Controls.Add((New-Lbl $S.LblPrio 18 4 170 24 $fBody $cCream))
    $ui.Prio = New-Combo ([string[]]$S.PrioLabels) 200 0 380
    $ui.Prio.SelectedIndex = 0
    $ui.OptBox.Controls.Add($ui.Prio)
    $ui.OptBox.Controls.Add((New-Lbl $S.PrioNote 600 4 226 24 $fSmall $cMuted))

    $ui.Aff = New-Toggle $S.ChkAffinity 16 34 808 26 $fSmall
    if ($script:CpuInfo.IsRyzen -and $script:CpuInfo.Smt) {
        $ui.Aff.Text = $S.ChkAffinityRyzen
        $ui.Aff.Checked = $true
    }
    $ui.OptBox.Controls.Add($ui.Aff)

    $ui.PowerLbl = New-Lbl '' 18 68 560 40 $fSmall $cMuted
    $ui.OptBox.Controls.Add($ui.PowerLbl)
    $ui.PowerBtn = New-Btn $S.PowerBtn 590 66 234 28 9.5
    $ui.PowerBtn.Add_Click({ Invoke-Safe { Invoke-PowerPlan } })
    $ui.OptBox.Controls.Add($ui.PowerBtn)

    $ui.SizesLbl = New-Lbl $S.SizesInit 18 108 808 40 $fSmall $cMuted
    $ui.OptBox.Controls.Add($ui.SizesLbl)

    $ui.SizesBtn = New-Btn $S.SizesBtn 16 152 170 28 9.5
    $ui.SizesBtn.Add_Click({
        Invoke-Safe {
            $ui.Form.Cursor = [Windows.Forms.Cursors]::WaitCursor
            try { Update-OptInfo $true } finally { $ui.Form.Cursor = [Windows.Forms.Cursors]::Default }
        }
    })
    $ui.OptBox.Controls.Add($ui.SizesBtn)
    $ui.ClrLogs = New-Btn $S.ClrLogsBtn 196 152 190 28 9.5
    $ui.ClrLogs.Add_Click({ Invoke-Safe { Invoke-ClearLogs } })
    $ui.OptBox.Controls.Add($ui.ClrLogs)
    $ui.ClrCache = New-Btn $S.ClrCacheBtn 396 152 270 28 9.5
    $ui.ClrCache.Add_Click({ Invoke-Safe { Invoke-ClearDriverCache } })
    $ui.OptBox.Controls.Add($ui.ClrCache)

    $ui.Hints = New-Toggle $S.ChkHints 16 186 808 26 $fSmall
    $ui.OptBox.Controls.Add($ui.Hints)

    $ui.OptBox.Controls.Add((New-Lbl $S.LblOvl 18 224 170 24 $fBody $cCream))
    $ui.Ovl = New-Combo ([string[]]$S.OvlLabels) 200 220 380
    $ui.Ovl.SelectedIndex = 2
    $ui.OptBox.Controls.Add($ui.Ovl)
    $ui.OptBox.Controls.Add((New-Lbl $S.OvlHint 18 250 808 20 $fSmall $cMuted))
    $ui.Gpu = New-Toggle $S.ChkGpuProf 16 274 808 26 $fSmall
    $ui.OptBox.Controls.Add($ui.Gpu)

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

    # статистика: фоновый поток собирает счётчики, таймер раз в секунду только перерисовывает
    Start-StatWorker
    $ui.StatTimer = New-Object Windows.Forms.Timer
    $ui.StatTimer.Interval = 1000
    $ui.StatTimer.Add_Tick({ Invoke-Safe { Update-Stats } })
    $ui.StatTimer.Start()

    # всё, что ниже шапки и полосы статистики, сдвигаем вниз на высоту полосы
    foreach ($c0 in @($form.Controls)) {
        if ($c0 -ne $hdr -and $c0 -ne $sp) { $c0.Top = $c0.Top + $statShift }
    }

    $form.Add_FormClosing({
        Invoke-Safe {
            $ui.AnimTimer.Stop()
            $ui.PollTimer.Stop()
            $ui.StatTimer.Stop()
            Stop-StatWorker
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
    if ($saved.Exe -and (Test-ExeFile $saved.Exe)) { $pre = $saved.Exe }  # 32-битный файл тоже ставим в поле: красное сообщение скажет, что не так
    elseif ($saved.Folder -and $script:Expected -and (Test-ExeFile (Join-Path $saved.Folder $script:Expected))) { $pre = Join-Path $saved.Folder $script:Expected }
    # папка без подходящего exe в поле не ставится: там должен быть файл, а не путь к папке

    if ($SelfTest) {
        # тест замков запуска исправления: файлы-пустышки на D:, запуск БЕЗ повышения прав
        $td = Join-Path (Join-Path $logsDir '_selftest') ('fix-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $td | Out-Null
        [IO.File]::WriteAllText((Join-Path $td 'a.cmd'), 'echo x'); [IO.File]::WriteAllText((Join-Path $td 'b.exe'), 'dummy')
        $probe = '$ErrorActionPreference=''Stop''; $n=0; foreach($f in @(''a.cmd'',''b.exe'',''p.txt'')){ try { $s=[IO.File]::Open((Join-Path $env:FT $f),[IO.FileMode]::Open,[IO.FileAccess]::Write,[IO.FileShare]::ReadWrite); $s.Dispose() } catch { $n++ } }; [IO.File]::WriteAllText((Join-Path $env:FT ''res.txt''), [string]$n)'
        $env:FT = $td
        $lch = { param($c) Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-Command', $probe) -WindowStyle Hidden -PassThru }.GetNewClosure()
        $r = Invoke-FixCore (Join-Path $td 'a.cmd') (Join-Path $td 'b.exe') (Join-Path $td 'p.txt') { param($t, $w) $true } $lch 60
        $after = 0
        foreach ($f in 'a.cmd', 'b.exe', 'p.txt') { try { $x = [IO.File]::Open((Join-Path $td $f), [IO.FileMode]::Open, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite); $x.Dispose() } catch { $after++ } }
        $pinTxt = [IO.File]::ReadAllText((Join-Path $td 'p.txt')).Trim()
        Write-Output ('SELFTEST fixlock: result=' + $r + ' pin_ok=' + ($pinTxt -eq (Get-FileHash256 (Join-Path $td 'a.cmd'))) + ' probe_blocked=' + ([IO.File]::ReadAllText((Join-Path $td 'res.txt'))) + '/3 locked_after=' + $after)
        Remove-Item -LiteralPath $td -Recurse -Force -ErrorAction SilentlyContinue
        $env:FT = $null
        # кэш chancescale: после проверки на фейковом exe файл кэша должен появиться
        try {
            $fk = Join-Path $logsDir '_selftest_fake.exe'; [IO.File]::WriteAllText($fk, 'x')
            $cf = Join-Path $logsDir 'chancescale-probe.txt'; $hadC = Test-Path -LiteralPath $cf
            $saveA = $auraExe; $auraExe = $fk; [void](Get-ChanceScaleSupport); $auraExe = $saveA
            Write-Output ('SELFTEST chancecache: written=' + (Test-Path -LiteralPath $cf))
            if (-not $hadC) { Remove-Item -LiteralPath $cf -Force -ErrorAction SilentlyContinue }
            Remove-Item -LiteralPath $fk -Force -ErrorAction SilentlyContinue
        } catch { Write-Output ('SELFTEST chancecache ERROR: ' + $_.Exception.Message) }
        # Проверка без интерфейса: фейковая конфигурация, снимок окна, команда и env
        # поле пути пустое: тестовый путь не выводится в снимок (запуск в самотесте всё равно не делается)
        Set-FormValues @{ Game = ''; Preset = 'balanced' }
        # в снимке раскрыты расширенные настройки и группа «Оптимизации»
        $script:AdvOpen = $true
        $ui.AdvPanel.Visible = $true
        # группа «Оптимизации» свёрнута в снимке: с полосой статистики окно иначе не влезает в экран 1080p целиком
        $script:OptOpen = $false
        Update-OptInfo $true
        Update-Layout
        if ($ui.Form.AutoScroll) { $ui.Form.AutoScroll = $false; $ui.Form.ClientSize = [Drawing.Size]::new(900, $ui.Form.AutoScrollMinSize.Height) }
        # статистика: ждём пару выборок фонового потока и печатаем по одному значению
        $t0 = Get-Date
        while (((Get-Date) - $t0).TotalSeconds -lt 3.5) { Start-Sleep -Milliseconds 100; [Windows.Forms.Application]::DoEvents() }
        Update-Stats
        $sx = $script:Stat
        function Fmt-Stat($v) { if ($null -eq $v) { return 'n/a' } else { return ([double]$v).ToString('0.0', [Globalization.CultureInfo]::InvariantCulture) } }
        $ncores = 0; if ($sx.Cores) { $ncores = $sx.Cores.Count }
        Write-Output ('STAT: cpu_total=' + (Fmt-Stat $sx.CpuTotal))
        Write-Output ('STAT: cpu_cores=' + $ncores + ' values=' + $(if ($sx.Cores) { (@($sx.Cores | ForEach-Object { '{0:0}' -f $_ }) -join ',') } else { 'n/a' }))
        Write-Output ('STAT: gpu_util=' + (Fmt-Stat $sx.Gpu))
        Write-Output ('STAT: vram_used_mb=' + (Fmt-Stat $sx.VramUsedMb))
        Write-Output ('STAT: vram_total_mb=' + (Fmt-Stat $sx.VramTotalMb))
        Write-Output ('STAT: ram_used_mb=' + (Fmt-Stat $sx.RamUsedMb))
        Write-Output ('STAT: ram_total_mb=' + (Fmt-Stat $sx.RamTotalMb))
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
        # Режим освещения: какие из трёх переменных стоят в каждом режиме
        for ($lm = 0; $lm -le 3; $lm++) {
            $lc = Get-Choices; $lc.Light = $lm
            $pe = (New-LaunchPlan 'C:\Fake\test.exe' $lc).Env
            $vs = @()
            foreach ($vn in @('LARP_SOFT_RT', 'LARP_SOFT_RT_MISS', 'LARP_SHADER_REPLACE')) { if ($pe.Contains($vn)) { $vs += ($vn + '=' + $pe[$vn]) } }
            Write-Output ('ENV LIGHT ' + $lm + ' (' + $S.LightLabels[$lm] + '): ' + $(if ($vs.Count) { $vs -join ' ' } else { '(ни одной)' }))
        }
        Write-Output ('LIGHT default index=' + (Get-Choices).Light + ' after preset max: ' + $(Set-Preset 'max'; (Get-Choices).Light))
        # новые переменные: панель статистики и генерация кадров с файлами fsr и без них
        foreach ($ov in $OvlValues) {
            $oc3 = Get-Choices; $oc3.Overlay = $ov
            $oe = (New-LaunchPlan 'C:\Fake\test.exe' $oc3).Env
            Write-Output ('OVERLAY ' + $ov + ': LARP_PERF_OVERLAY=[' + $oe['LARP_PERF_OVERLAY'] + ']')
        }
        $gc = Get-Choices; $gc.GpuProf = $true
        Write-Output ('GPUPROFILE вкл: LARP_GPU_PROFILE=[' + (New-LaunchPlan 'C:\Fake\test.exe' $gc).Env['LARP_GPU_PROFILE'] + '] выкл: [' + (New-LaunchPlan 'C:\Fake\test.exe' (Get-Choices)).Env['LARP_GPU_PROFILE'] + ']')
        $fgRoot = 'D:\samogon-opt\selftest-fg'
        $realBin = $bin
        foreach ($withFsr in @($false, $true)) {
            $tb = Join-Path $fgRoot $(if ($withFsr) { 'with' } else { 'without' })
            if (Test-Path -LiteralPath $tb) { Remove-Item -LiteralPath $tb -Recurse -Force }
            New-Item -ItemType Directory -Path (Join-Path $tb 'fsr') -Force | Out-Null
            if ($withFsr) { Set-Content -LiteralPath (Join-Path $tb 'fsr\amd_fidelityfx_loader_dx12.dll') -Value 'fake' }
            $bin = $tb
            foreach ($fgv in @('mvfg', 'off')) {
                foreach ($upv in @('fsr', 'off')) {
                    $fc = Get-Choices; $fc.FrameGen = $fgv; $fc.Upscaler = $upv
                    $fe = (New-LaunchPlan 'C:\Fake\test.exe' $fc).Env
                    Write-Output ('FG fsr_files=' + $withFsr + ' fg=' + $fgv + ' upscaler=' + $upv + ': LARP_FRAME_GENERATION=[' + $fe['LARP_FRAME_GENERATION'] + '] LARP_FRAME_GENERATOR=[' + $fe['LARP_FRAME_GENERATOR'] + '] can_work=' + (Test-FgCanWork $upv $tb))
                }
            }
        }
        $bin = $realBin
        Remove-Item -LiteralPath $fgRoot -Recurse -Force -ErrorAction SilentlyContinue
        Write-Output ('PKGWARN: missing=' + ($script:PkgMissing -join ','))
        # Оптимизации: выбранные по умолчанию значения и результаты проверок
        $tc = Get-Choices; $tc.Res = '1080p'; $tc.Win = 'borderless'
        $tp = New-LaunchPlan 'C:\Fake\test.exe' $tc
        Write-Output ('ENV (выбрано 1080p + без рамки): LARP_RESOLUTION=' + $tp.Env['LARP_RESOLUTION'] + ' LARP_DISPLAY_MODE=' + $tp.Env['LARP_DISPLAY_MODE'])
        $oc = Get-OptChoices
        Write-Output ('OPT: priority=' + $oc.Priority + ' (default = AboveNormal, как раньше)')
        Write-Output ('OPT: affinity_physical_only=' + $oc.Affinity)
        Write-Output ('OPT: frame_hints_log=' + $oc.Hints)
        $ci = $script:CpuInfo
        Write-Output ('CPU: name=' + $ci.Name + ' vendor=' + $ci.Vendor + ' cores=' + $ci.Cores + ' logical=' + $ci.Logical + ' ryzen=' + $ci.IsRyzen + ' smt=' + $ci.Smt)
        Write-Output ('CPU: affinity option default on = ' + $oc.Affinity + '; pipeline cache warm = ' + (Test-PipelineCacheWarm) + ' (mask applies ' + $(if (Test-PipelineCacheWarm) { 'immediately' } else { 'after the shaders are made' }) + ')')
        $ci2 = $script:ChanceInfo
        Write-Output ('CHANCESCALE: model_file=' + $ci2.Model + ' LARP_CHANCESCALE_PATH_in_exe=' + $ci2.InExe + ' cached=' + $ci2.Cached + ' offered=' + $ci2.Offered + ' upscaler_items=' + ($UpValues -join ','))
        $mk = Get-PhysicalCoreMask
        if ($null -eq $mk) { Write-Output 'OPT: physical_core_mask=none (SMT not found)' } else { Write-Output ('OPT: physical_core_mask=0x{0:X}' -f $mk) }
        $pp = Get-PowerPlan
        Write-Output ('OPT: power_plan=' + $pp.Name + ' guid=' + $pp.Guid)
        Write-Output ('OPT: driver_cache_dirs=' + (@(Get-DriverCacheDirs) -join ';'))
        Write-Output ('OPT: old_logs=' + (Format-Size (Get-DirSize $oldDir).Bytes) + ' package_cache=' + (Format-Size (Get-DirSize (Join-Path $here 'cache')).Bytes))
        # проверка очистки на временной папке внутри logs (не на настоящих данных)
        $tmp = Join-Path $logsDir 'selftest-tmp'
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        for ($n = 1; $n -le 6; $n++) {
            $tf = Join-Path $tmp ("f$n.log")
            [IO.File]::WriteAllText($tf, ('x' * 100))
            (Get-Item -LiteralPath $tf).LastWriteTime = (Get-Date).AddMinutes(-$n)
        }
        $cr = Remove-FolderFiles $tmp 3 '*.log'
        $left = @(Get-ChildItem -LiteralPath $tmp -File).Count
        Remove-Item -LiteralPath $tmp -Recurse -Force
        Write-Output ('OPT: known_folders local=' + [Environment]::GetFolderPath('LocalApplicationData') + ' locallow=' + (Get-LocalLowPath))
        Write-Output ('OPT: fix_cmd_sha256=' + $(if (Test-Path -LiteralPath $fixCmd) { Get-FileHash256 $fixCmd } else { 'none' }))
        Write-Output ('OPT: selftest_cleanup removed=' + $cr.Removed + ' left=' + $left + ' (expected 3 and 3)')
        $fh = Get-FrameHints ("frame time: 16.6 ms`nframe time = 33.3 ms`n58 fps`n61 fps")
        Write-Output ('OPT: selftest_frame_hints (synthetic text) ' + $fh.Text)
        Write-Output ('OPT: selftest_frame_hints_empty ' + (Get-FrameHints 'nothing here').Text)
        # проверка PE-заголовка на трёх файлах во временной папке на D:
        $peDir = 'D:\samogon-opt\selftest-pe'
        New-Item -ItemType Directory -Force -Path $peDir | Out-Null
        $pe64 = Join-Path $peDir 'x64.exe'; $pe32 = Join-Path $peDir 'x86.exe'; $peTxt = Join-Path $peDir 'text.exe'
        $src64 = 'D:\samogon-opt\packages\candidate\AURA\bin\aura.exe'
        if (-not (Test-Path -LiteralPath $src64)) { $src64 = Join-Path $env:SystemRoot 'System32\notepad.exe' }
        Copy-Item -LiteralPath $src64 -Destination $pe64 -Force
        Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'SysWOW64\notepad.exe') -Destination $pe32 -Force
        [IO.File]::WriteAllText($peTxt, 'this is plain text, not a program')
        Write-Output ('PE: x64 real  -> ' + (Get-PeKind $pe64) + ' (expected x64)')
        Write-Output ('PE: 32-bit    -> ' + (Get-PeKind $pe32) + ' (expected x86)')
        Write-Output ('PE: text .exe -> ' + (Get-PeKind $peTxt) + ' (expected bad)')
        $pass = ((Get-PeKind $pe64) -eq 'x64') -and ((Get-PeKind $pe32) -eq 'x86') -and ((Get-PeKind $peTxt) -eq 'bad')
        # классификатор лога на трёх синтетических хвостах
        $l1 = "start`nError: unsupported image: expected PE32+, found Pe32`n"
        $l2 = "frame 100`nDXGI_ERROR_DEVICE_REMOVED (0x887A0005)`n"
        $l3 = "loading`nfatal: out of memory`n"
        $l4 = "something odd happened`n"
        Write-Output ('LOG: unsupported image -> ' + (Get-FailureKind $l1 1) + ' (expected image)')
        Write-Output ('LOG: device lost       -> ' + (Get-FailureKind $l2 1) + ' (expected gpu)')
        Write-Output ('LOG: out of memory     -> ' + (Get-FailureKind $l3 1) + ' (expected oom)')
        Write-Output ('LOG: other             -> ' + (Get-FailureKind $l4 1) + ' (expected other)')
        Write-Output ('LOG: message for image does not mention 0x887A0005: ' + ((Get-KnownProblem $l1 1) -notmatch '0x887A0005'))
        Write-Output ('LOG: generic message: ' + (Get-KnownProblem $l4 1))
        # снимок красного состояния: в поле выбран «32-битный» файл
        $ui.File.Text = $pe32
        Update-Warnings
        $form.Show(); $form.Refresh(); [Windows.Forms.Application]::DoEvents()
        $peShot = Join-Path (Split-Path -Parent $shot) 'res-pe.png'
        $bmp2 = New-Object Drawing.Bitmap($w, $h)
        $form.DrawToBitmap($bmp2, [Drawing.Rectangle]::new(0, 0, $w, $h))
        $bmp2.Save($peShot, [Drawing.Imaging.ImageFormat]::Png)
        $bmp2.Dispose()
        Write-Output ('PE: Run ready for 32-bit file = ' + $script:RunReady + ' (expected False); screenshot ' + $peShot)
        Remove-Item -LiteralPath $peDir -Recurse -Force
        $form.Hide()
        $form.Dispose()
        if (-not $pass) { Write-Output 'SELFTEST PE FAILED'; exit 1 }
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
