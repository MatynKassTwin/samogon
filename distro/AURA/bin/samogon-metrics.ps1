# Windows PowerShell 5.1. Один журнал за запуск. Исходные строки в отчёт не копируются.
[CmdletBinding()]
param(
    [string]$LogPath,
    [string]$ReportPath,
    [switch]$FromLauncher
)
$ErrorActionPreference = 'Stop'
if ($FromLauncher) {
    if ($LogPath -or $ReportPath -or ![Console]::IsInputRedirected -or ![Console]::IsOutputRedirected) {
        throw 'Для отчёта лаунчера нужны перенаправленные потоки.'
    }
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
} elseif (!$LogPath) { $LogPath = Join-Path $PSScriptRoot '..\logs\play.log' }
$ru = [Globalization.CultureInfo]::GetCultureInfo('ru-RU')
function Format-Metric([double]$value) { $value.ToString('0.##', $ru) }
function Get-MetricMedian($values) {
    $a = $values.ToArray()
    [Array]::Sort($a)
    $i = [int][Math]::Floor($a.Length / 2)
    if ($a.Length % 2) { return $a[$i] }
    return ($a[$i - 1] + $a[$i]) / 2
}
function New-GeneratorMetrics {
    @{
        On = $false
        Context = $false
        Calls = [Collections.Generic.List[double]]::new()
        Bases = [Collections.Generic.List[double]]::new()
        HeavyCalls = [Collections.Generic.List[double]]::new()
        HeavyBases = [Collections.Generic.List[double]]::new()
        Generated = $null
        Presented = $null
        BaseRate = 0.0
    }
}

$fps = [Collections.Generic.List[double]]::new()
$p99 = [Collections.Generic.List[double]]::new()
$busy = [Collections.Generic.List[double]]::new()
$over = [Collections.Generic.List[double]]::new()
$generators = @{ MVFG = New-GeneratorMetrics; ChanceFrame = New-GeneratorMetrics }
$explicitChance = $sawMode = $skipInfo = $skipDebug = $skipped = $false
$lines = [Collections.Generic.List[string]]::new()
$lines.Add('Samogon — отчёт об одном запуске')
$samples = 0
$pending = $null
$desktop = $localIndex = ''
$first3d = $initialOff = $false
$firstMax = $lastWait = $null
$interval = $dropInterval = $psoInterval = $dropFrames = $missed = $indirect = 0L
$blocked = $weightSeconds = 0.0
$waitSamples = $weightFrames = 0L
$storageSample = $null
$late = $stalls = $freezes = $timedFrames = 0L
$withTiming = $reached24 = $reached30 = 0
$used = [Collections.Generic.List[double]]::new()
$budget = [Collections.Generic.List[double]]::new()
$pools = @{}
foreach ($key in @('stream_mib','textures_mib','geometry_mib','copies_mib','framegen_mib','free_stream','kept_mips')) {
    $pools[$key] = [Collections.Generic.List[double]]::new()
}
$poolLine = $false
$psopack = $shaderfront = $vrs = $temporal = ''
$needMemory = $heavy = $presentWarning = $false
$worst = $peak99 = $maxOver = $overCount = 0
$chance = 'применение не подтверждено'
$failed = $native = $tables = $model = $stretch = $pass = $false
$cubic = $cubicReady = $chanceFrame = $false
$sizes = ''
$noFg = $noFsr = $false
$manifest = $cache = $queue = $hold = $psos = $enqueued = ''
$waits = $peakWait = $own = $other = $maxBuilding = 0
$ansi = [regex]'\x1b\[[0-?]*[ -/]*[@-~]'
try {
    if ($FromLauncher) {
        $stream = [Console]::OpenStandardInput()
    } else {
        $source = (Get-Item -LiteralPath $LogPath -Force).FullName
        $stream = [IO.File]::Open($source, 'Open', 'Read', [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    }
} catch { throw 'Не удалось открыть журнал AURA для чтения.' }
try {
    $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
    while ($null -ne ($line = $reader.ReadLine())) {
        if ($line.Contains([char]27)) { $line = $ansi.Replace($line, '') }
        # The first measured window across the transition may also include menu frames.
        if ($line -match '^settings\s+.*?\bframe_generation=off(?:,|\s|$)') { $initialOff = $true }
        if ($line -match 'Samogon: title post-processing ([1-9]\d{1,4}x[1-9]\d{1,4}), desktop presentation ([1-9]\d{1,4}x[1-9]\d{1,4})\b') {
            $desktop = "Эффекты — $($Matches[1]). Вывод окна — $($Matches[2])."
        }
        if ($line -match 'Samogon: local PSO index ready entries=(\d{1,9}) recheck=(\d{1,9}) mib=(\d{1,9}) ms=(\d{1,10})\b') {
            $localIndex = "Копия эффектов на системном диске — $($Matches[3]) МиБ. Записей в индексе — $($Matches[1]), на перепроверку — $($Matches[2])."
        }
        # AURA пишет интервалы перед строкой FPS, а память сразу после неё.
        if ($line -match 'times between presents over ') {
            $pending = $null
            $poolLine = $needMemory = $heavy = $false
            if ($line -match '99th(?: percentile)? ([0-9.]+), longest ([0-9.]+)') {
                $pending = @([double]$Matches[1], [double]$Matches[2])
                if ($line -match 'over (\d{1,9}) frames:.*ge100ms=(\d{1,9}) ge250ms=(\d{1,9}) ge1000ms=(\d{1,9})\b') {
                    $n, $a, $b, $c = [long]$Matches[1], [long]$Matches[2], [long]$Matches[3], [long]$Matches[4]
                    if ($n -gt 0 -and $n -ge $a -and $a -ge $b -and $b -ge $c) { $pending += @($n, $a, $b, $c) }
                }
            }
        } elseif ($line -match '(\d+(?:\.\d+)?) fps, [\d.]+ ms/frame.*?(\d+) draws/frame') {
            $samples++
            $interval++
            if ($first3d -and $null -ne $pending -and $null -eq $firstMax) { $firstMax = $pending[1] }
            $poolLine = $needMemory = $heavy = [int]$Matches[2] -ge 2000
            if ($needMemory) {
                $rate = [double]$Matches[1]
                $fps.Add($rate)
                if ($rate -ge 24) { $reached24++ }
                if ($rate -ge 30) { $reached30++ }
                if ($null -ne $pending) {
                    if ($pending.Count -eq 6) {
                        $withTiming++
                        if ($rate -gt 0) {
                            $weightFrames += $pending[2]
                            $weightSeconds += $pending[2] / $rate
                        }
                        $timedFrames += $pending[2]
                        $late += $pending[3]
                        $stalls += $pending[4]
                        $freezes += $pending[5]
                    }
                    $p99.Add($pending[0])
                    $peak99 = [Math]::Max([double]$peak99, $pending[0])
                    $worst = [Math]::Max([double]$worst, $pending[1])
                }
                if ($line -match 'card about ([0-9.]+)% busy') { $busy.Add([double]$Matches[1]) }
            }
            $pending = $null
            if ($line -match '\((\d+) being made\)') { $maxBuilding = [Math]::Max($maxBuilding, [int]$Matches[1]) }
        } elseif ($needMemory -and $line -match "card's own in use (\d+) MB of a budget of (\d+) MB") {
            $needMemory = $false
            $used.Add([double]$Matches[1])
            $budget.Add([double]$Matches[2])
            $excess = [Math]::Max(0, [int]$Matches[1] - [int]$Matches[2])
            $over.Add($excess)
            if ($excess -gt 0) { $overCount++ }
            $maxOver = [Math]::Max($maxOver, $excess)
        } elseif ($poolLine -and $line.Contains('Samogon memory:')) {
            $poolLine = $false
            foreach ($key in $pools.Keys) {
                if ($line -match ("\b" + $key + '=(\d{1,9})\b')) { $pools[$key].Add([double]$Matches[1]) }
            }
        } elseif ($heavy -and $interval -gt $dropInterval -and $line -match 'Samogon dropped: frames=(\d{1,9}) no_pipeline=(\d{1,12}) indirect=(\d{1,12})\b') {
            $dropInterval = $interval
            $dropFrames += [long]$Matches[1]
            $missed += [long]$Matches[2]
            $indirect += [long]$Matches[3]
        } elseif ($interval -gt $psoInterval -and $line.Contains('Samogon PSO:') -and $line -match '\bwait_ms=(\d{1,12}(?:\.\d{1,6})?)\b') {
            $current = [double]$Matches[1]
            if ($heavy -and $psoInterval + 1 -eq $interval -and $null -ne $lastWait -and $current -ge $lastWait) {
                $blocked += $current - $lastWait
                $waitSamples++
            }
            $lastWait = $current
            $psoInterval = $interval
            if ($line -match '\breads=(\d{1,12})\b.*?\bread_worst_ms=(\d{1,12}(?:\.\d{1,6})?)\b.*?\blocal=(\d{1,12})\b.*?\blocal_worst_ms=(\d{1,12}(?:\.\d{1,6})?)\b') {
                $storageSample = @([long]$Matches[1],[double]$Matches[2],[long]$Matches[3],[double]$Matches[4])
            }
        } elseif ($line -match 'ChanceScale: temporal reprojection active') {
            $temporal = 'Подавление мерцания по движению работало.'
        } elseif (!$temporal -and $line -match 'ChanceScale: (unmatched history inputs|history disabled|temporal pass unavailable)') {
            $temporal = 'Движок пропустил фильтр по движению. Используется обычное масштабирование.'
        } elseif ($line -match 'Samogon VRS: shading opaque surfaces at (\d+x\d+) viewport') {
            $vrs = "VRS применялось к поверхностям $($Matches[1])."
        } elseif ($line -match 'Samogon local shaders: hits=(\d+) added=(\d+) files=(\d+) mib=(\d+)') {
            $shaderfront = "Кэш на системном диске — $($Matches[4]) МиБ. Прочитано шейдеров — $($Matches[1]), добавлено — $($Matches[2])."
        } elseif ($line -match 'Samogon: startup pack released hits=(\d+) added=(\d+) mib=(\d+)') {
            $psopack = "Обращений к пакету быстрого старта — $($Matches[1])."
        } elseif ($line -match 'ChanceScale cannot answer|ChanceScale: given up|ChanceScale not there') {
            $failed = $true
            if ($line -match 'render scale 1\.0+\b') { $native = $true }
        } elseif ($line -match 'ChanceScale: pass recorded for these sizes') {
            $first3d = $true
            if ($line -match 'render=(\d+x\d+)\s+output=(\d+x\d+)') {
                $sizes = " $($Matches[1]) → $($Matches[2])"
            }
            if ($line -match 'path="?cubic \(Catmull-Rom, no model\)' -and $line -notmatch 'stretch_only=true') {
                $cubic = $true
            } elseif ($line -match 'stretch_only=false') { $pass = $true }
            if ($line -match 'stretch_only=true') { $stretch = $true }
        } elseif ($line -match 'ChanceScale: .*plain stretch') {
            $stretch = $true
        } elseif ($line -match "ChanceScale: the model's tables are on the card") {
            $tables = $true
        } elseif ($line -match 'ChanceScale: input mode chosen by' -and $tables -and $model) {
            # In earlier builds the first model pass after the table upload
            # was suppressed by the size-only log deduplication.
            $pass = $true
        } elseif ($line -match 'ChanceScale: ChanceScale (FAST|HIGH)') {
            $model = $true
        } elseif ($line -match 'ChanceScale cubic \(Catmull-Rom, no model\)') {
            $cubicReady = $true
        } elseif ($line -match 'ChanceFrame: one dispatch per pair, no scatter buffers') {
            $chanceFrame = $true
        } elseif ($line -match 'FSR not there:') {
            $noFsr = $true
        } elseif ($line -match 'no frame generation in this run') {
            $noFg = $true
        } elseif ($line -match '\b(MVFG|ChanceFrame|DLSS|FSR|DittoSR) frame generation: on\b') {
            # В INFO и DEBUG у общего счётчика Present подписан режим в конце интервала.
            # После смены режима первый интервал может включать кадры обоих генераторов.
            if ($sawMode) { $skipInfo = $skipDebug = $true }
            $sawMode = $true
            $name = $Matches[1]
            if ($name -eq 'ChanceFrame') { $explicitChance = $true }
            if ($generators.ContainsKey($name)) { $generators[$name].On = $true }
        } elseif ($line -match '\bframe generation: off\b') {
            $sawMode = $true
        } elseif ($line -match '\b(MVFG|ChanceFrame) frame generation: context made') {
            if ($Matches[1] -eq 'ChanceFrame') { $explicitChance = $true }
            $generators[$Matches[1]].Context = $true
            $sawMode = $true
        } elseif ($line -match '\b(MVFG|ChanceFrame): (\d+(?:\.\d+)?) Present calls/s, (\d+(?:\.\d+)?) title frames/s') {
            if ($Matches[1] -eq 'ChanceFrame') { $explicitChance = $true }
            $g = $generators[$Matches[1]]
            $g.On = $sawMode = $true
            if ($skipInfo) { $skipped = $true; $skipInfo = $false; continue }
            $g.Calls.Add([double]$Matches[2])
            $g.Bases.Add([double]$Matches[3])
            if ($heavy) {
                $g.HeavyCalls.Add([double]$Matches[2])
                $g.HeavyBases.Add([double]$Matches[3])
            }
        } elseif ($line -match 'swap chain: Present did not plainly succeed') {
            $presentWarning = $true
        } elseif ($line -match 'frame generation by (MVFG|ChanceFrame): per second (\d+(?:\.\d+)?) frames generated') {
            # Отладочная сборка печатает обе строки, даже для неактивного режима.
            if ($Matches[1] -eq 'ChanceFrame') { $explicitChance = $true }
            $g = $generators[$Matches[1]]
            $g.Generated = [Math]::Max([double]$g.Generated, [double]$Matches[2])
        } elseif ($line -match "frame generation (MVFG|ChanceFrame) \d+x: .*? (\d+(?:\.\d+)?) presented by it, (\d+(?:\.\d+)?) of the title's frames") {
            if ($Matches[1] -eq 'ChanceFrame') { $explicitChance = $true }
            $g = $generators[$Matches[1]]
            $g.On = $sawMode = $true
            if ($skipDebug) { $skipped = $true; $skipDebug = $false; continue }
            if ([double]$Matches[2] -ge [double]$g.Presented) {
                $g.Presented = [double]$Matches[2]
                $g.BaseRate = [double]$Matches[3]
            }
        } elseif ($line -match 'pipeline warm manifest: ') {
            if ($line -match 'made under another build') { $manifest = 'Список прогрева отброшен из-за смены сборки, драйвера или настроек.' }
            elseif ($line -match 'manifest: loaded') { $manifest = 'Список прогрева загружен.' }
        } elseif ($line -match 'in earlier runs are queued .*?\bqueued=(\d+).*?\bms=(\d+)') {
            $enqueued = "Пайплайнов из прошлых запусков поставлено в очередь — $($Matches[1]). Постановка заняла $(Format-Metric ([double]$Matches[2] / 1000)) с."
        } elseif ($line -match 'shader_cache_hits=(\d+)\s+shader_cache_misses=(\d+)') {
            $cache = "Кэш шейдеров — попаданий $($Matches[1]), промахов $($Matches[2])."
            if ($line -match '\bmade=(\d+).*?pipeline_queue_peak=(\d+)') {
                $queue = "Пайплайнов при прогреве — $($Matches[1]). Пик очереди — $($Matches[2])."
            }
        } elseif ($line -match 'render phases are built.*queued_at_its_start=(\d+) ms=(\d+)') {
            $hold = "Перед отрисовкой в очереди было $($Matches[1]). Ожидание на этом этапе — $(Format-Metric ([double]$Matches[2] / 1000)) с."
        } elseif ($line -match 'waited for its pipeline in play ms=(\d+) made_by_this_thread=(true|false)') {
            $peakWait = [Math]::Max($peakWait, [int]$Matches[1])
            if ($Matches[2] -eq 'true') { $own++ } else { $other++ }
            if ($line -match '\bnth=(\d+)') { $waits = [Math]::Max($waits, [int]$Matches[1]) }
            if ($line -match 'created_in_play_from_blob=(\d+).*?created_in_play_compiled=(\d+)') {
                $psos = "К последней такой записи из сохранённых данных создано пайплайнов — $($Matches[1]), с компиляцией — $($Matches[2])."
            }
        }
    }
} catch { throw 'Не удалось разобрать журнал AURA.' }
finally {
    if ($null -ne $reader) { $reader.Dispose() }
    $stream.Dispose()
}

if ($failed) {
    $chance = 'движок сообщил об отказе'
    if ($native) { $chance += ' из-за масштаба 1,0. Для 720p → 1080p выберите масштаб 2/3' }
} elseif ($cubic) {
    $ratio = if ($sizes -match '1728x976 → 1920x1080') { 'масштаб 0,9, ' } else { '' }
    $chance = $ratio + "кубическая интерполяция Catmull-Rom без модели$sizes"
}
elseif ($pass) { $chance = "зафиксирован проход модели$sizes" }
elseif ($stretch) { $chance = "зафиксировано растяжение$sizes. Проход модели не подтверждён" }
elseif ($cubicReady) { $chance = 'выбран Catmull-Rom без модели, выполнение прохода не подтверждено' }
elseif ($model) { $chance = 'модель найдена, запуск прохода не подтверждён' }
$lines.Add("ChanceScale — $chance.")
if ($desktop) { $lines.Add($desktop) }
if ($null -ne $firstMax) {
    $lines.Add("Самый долгий кадр в первом замере после запуска апскейлера — $(Format-Metric $firstMax) мс. Сюда может попасть загрузка мира.")
}
if ($temporal) { $lines.Add($temporal) }
if ($vrs) { $lines.Add($vrs) }
if ($tables) { $lines.Add('Таблицы ChanceScale загружены в видеопамять.') }
if ($stretch -and ($pass -or $cubic -or $failed)) { $lines.Add('Также отмечено простое растяжение кадра.') }
if ($noFsr) { $lines.Add('FSR недоступен.') }
# До появления отдельного пункта F10 у ChanceFrame все счётчики назывались MVFG.
if ($chanceFrame -and !$explicitChance) {
    $generators.ChanceFrame = $generators.MVFG
    $generators.MVFG = New-GeneratorMetrics
}
if ($chanceFrame) { $generators.ChanceFrame.Context = $true }
$anyGenerator = $anyPresent = $false
if ($noFg) { $lines.Add('Движок сообщил, что генерация кадров недоступна.') }
foreach ($generator in @('ChanceFrame','MVFG')) {
    $g = $generators[$generator]
    if (!$g.Context -and !$g.On -and $g.Generated -le 0) { continue }
    $anyGenerator = $true
    if ($generator -eq 'ChanceFrame' -and $chanceFrame) {
        $lines.Add('ChanceFrame — создан контекст с одним проходом на пару исходных кадров.')
    } elseif ($g.Context) { $lines.Add("$generator — контекст генерации создан.") }
    elseif ($g.On) { $lines.Add("$generator включался, создание контекста не подтверждено.") }
    if ($null -ne $g.Generated) {
        $lines.Add("Пик генерации $generator по отчётным интервалам — $(Format-Metric $g.Generated) кадров/с.")
    }
    if ($g.Calls.Count) {
        $scope = "по всем интервалам $generator"
        $calls = $g.Calls
        $bases = $g.Bases
        if ($g.HeavyCalls.Count) {
            $scope = "по тяжёлым сценам $generator"
            $calls = $g.HeavyCalls
            $bases = $g.HeavyBases
        }
        $lines.Add("Медианы $scope (замеров $($calls.Count)) — Present $(Format-Metric (Get-MetricMedian $calls)) выз./с, базовый FPS $(Format-Metric (Get-MetricMedian $bases)).")
        $anyPresent = $true
    } elseif ($null -ne $g.Presented) {
        $lines.Add("По отладочным счётчикам $generator пиковая частота Present — $(Format-Metric $g.Presented) выз./с, базовый FPS в том же интервале — $(Format-Metric $g.BaseRate).")
        $anyPresent = $true
    } else {
        $lines.Add("$generator. Показ дополнительных кадров не подтверждён счётчиками. В панели FPS проверьте число в скобках.")
    }
}
if (!$noFg -and !$anyGenerator) {
    if ($initialOff) { $lines.Add('При запуске генерация кадров отключена.') }
    else { $lines.Add('Включение генерации кадров не подтверждено.') }
}
if ($skipped) { $lines.Add('Из замеров Present исключены интервалы переключения генерации кадров.') }
if ($anyPresent) {
    $lines.Add('Частота Present измерена по вызовам, без умножения FPS на коэффициент генерации. В счётчик входят и неудачные вызовы. Показ каждого кадра на экране не гарантирован.')
}
if ($presentWarning) { $lines.Add('В журнале есть предупреждение о результате Present.') }
$lines.Add('')
$lines.Add("Тяжёлые сцены — $($fps.Count) из $samples интервалов с замерами FPS (от 2000 вызовов отрисовки на кадр).")
if ($fps.Count) {
    $lines.Add("Медиана базового FPS — $(Format-Metric (Get-MetricMedian $fps)).")
    if ($weightSeconds -gt 0 -and $weightFrames -eq $timedFrames -and $withTiming -eq $fps.Count) {
        $lines.Add("Средний базовый FPS с учётом длины интервалов — около $(Format-Metric ($weightFrames / $weightSeconds)).")
    }
    if ($dropFrames -gt 0) {
        $lines.Add("По $dropFrames кадрам пропущено вызовов без пайплайна — $missed, косвенных вызовов — $indirect.")
    }
    $lines.Add("От 24 FPS — $reached24 из $($fps.Count) интервалов. От 30 FPS — $reached30 из $($fps.Count).")
    if ($timedFrames) {
        $lines.Add("Измерено кадров — $timedFrames. От 100 мс — $late, из них от 250 мс — $stalls, от 1 с — $freezes.")
        if ($withTiming -lt $fps.Count) { $lines.Add("Счётчики задержек доступны для $withTiming из $($fps.Count) интервалов.") }
    }
    if ($p99.Count) {
        $lines.Add("Медиана p99 по интервалам — $(Format-Metric (Get-MetricMedian $p99)) мс, худший p99 — $(Format-Metric $peak99) мс.")
        $lines.Add("Самый длинный интервал между кадрами — $(Format-Metric $worst) мс.")
    }
    if ($busy.Count) { $lines.Add("Медианная загрузка GPU — $(Format-Metric (Get-MetricMedian $busy))%.") }
    if ($over.Count) {
        $lines.Add("По данным Windows медиана расхода видеопамяти — $(Format-Metric (Get-MetricMedian $used)) МиБ, медиана бюджета — $(Format-Metric (Get-MetricMedian $budget)) МиБ.")
        if ($overCount -gt 0) {
            $lines.Add("Бюджет VRAM превышен в $overCount из $($over.Count) замеров. Превышение по всем замерам тяжёлых сцен — медиана $(Format-Metric (Get-MetricMedian $over)) МиБ, максимум $maxOver МиБ.")
        } else {
            $lines.Add("Все замеры в пределах бюджета VRAM ($($over.Count) из $($over.Count)).")
        }
    }
    if ($pools.stream_mib.Count) {
        $lines.Add('')
        $lines.Add('Видеопамять по категориям AURA · медианы, МиБ')
        $parts = @()
        foreach ($pair in @('stream_mib|Подгрузка','textures_mib|Другие текстуры','geometry_mib|Геометрия','copies_mib|Копии данных','framegen_mib|Генерация кадров')) {
            $key, $label = $pair.Split('|')
            if ($pools[$key].Count) { $parts += "$label — $(Format-Metric (Get-MetricMedian $pools[$key]))" }
        }
        $lines.Add($parts -join '   ·   ')
        if ($pools.kept_mips.Count) {
            $lines.Add("Из подгрузки на сохранённые уровни текстур приходится $(Format-Metric (Get-MetricMedian $pools.kept_mips)) МиБ.")
        }
        if ($pools.free_stream.Count) {
            $lines.Add("Свободно внутри выделенных блоков подгрузки — $(Format-Metric (Get-MetricMedian $pools.free_stream)) МиБ. Эти блоки уже занимают память.")
        }
    }
} else { $lines.Add('Недостаточно данных для оценки тяжёлых сцен.') }
$lines.Add('')
$lines.Add('Прогрев и ожидание пайплайнов')
foreach ($s in @($manifest, $enqueued, $queue, $hold, $cache, $shaderfront, $psopack)) { if ($s) { $lines.Add($s) } }
if ($localIndex) { $lines.Add($localIndex) }
if ($storageSample) {
    if ($storageSample[0] -gt 0) {
        $lines.Add("Чтений PSO из отдельных файлов за сеанс — $($storageSample[0]), самое долгое — $(Format-Metric $storageSample[1]) мс.")
    }
    if ($storageSample[2] -gt 0) {
        $lines.Add("Чтений PSO из системной копии за сеанс — $($storageSample[2]), самое долгое — $(Format-Metric $storageSample[3]) мс.")
    }
}
if ($waitSamples -gt 0) {
    $lines.Add("Ожидание PSO в тяжёлых сценах — $(Format-Metric $blocked) мс за $waitSamples из $($fps.Count) интервалов. Время потоков суммируется и может перекрываться.")
}
if (!$queue -and $maxBuilding) { $lines.Add("Пик числа готовящихся пайплайнов по замерам FPS — $maxBuilding.") }
if (!$cache) { $lines.Add('Статистики кэша шейдеров нет.') }
if ($own + $other) {
    $waits = [Math]::Max($waits, $own + $other)
    $lines.Add("Ожиданий от 250 мс в игре — не менее $waits. Максимум в записанной выборке — $peakWait мс.")
    $lines.Add("В записанной выборке сам поток создавал пайплайн в $own случаях, ждал другой поток в $other случаях.")
    if ($psos) { $lines.Add($psos) }
} else { $lines.Add('Долгие ожидания пайплайнов в игре не зафиксированы.') }
$report = $lines -join [Environment]::NewLine
if ($ReportPath) {
    try {
        $dest = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportPath)
        if ($dest -eq $source) { throw 'Нельзя заменить журнал отчётом.' }
        if ([IO.File]::Exists($dest) -and ([IO.File]::GetAttributes($dest) -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Путь отчёта указывает на ссылку.'
        }
        [IO.File]::WriteAllText($dest, $report + [Environment]::NewLine, [Text.UTF8Encoding]::new($true))
    } catch { throw 'Не удалось сохранить отдельный файл отчёта.' }
}
$report
