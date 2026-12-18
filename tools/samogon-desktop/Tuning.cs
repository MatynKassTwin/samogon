using System;
using System.Collections.Specialized;
using System.Linq;

namespace Samogon {
// A setting is saved by name and value. Unknown values never reach the child process.
internal sealed class Knob {
    internal readonly string Key, Label, Hint;
    internal readonly string[] Values, Items;
    internal Knob(string key,string label,string hint,string spec) {
        Key=key;Label=label;Hint=hint;
        var choices=spec.Split('|').Select(s=>s.Split('~')).ToArray();
        Items=choices.Select(a=>a[0]).ToArray();
        Values=choices.Select(a=>a[1]).ToArray();
    }
}
internal sealed class Tuning {
    internal static readonly string[] Groups={"Экран и кадры","Память и CPU","Управление"};
    internal static readonly string[] Notes={
        "По F10 можно менять масштаб ChanceScale, генератор и число кадров. При масштабе 90% кубический фильтр выбирается на старте.",
        "Чем больше потоков занято компиляцией, тем меньше их остаётся для Windows. Резерв ограничивает автоматический выбор потоков.",
        "Прямой ввод двигает камеру мышью. Эмуляция стика подходит для мини-игр. Параметры DualSense действуют при подключённом контроллере."
    };
    internal static readonly Knob[][] GroupsData={
        new[]{
            new Knob("DISPLAY_MODE","Окно игры","Переключение в игре — Alt + Enter.","Без рамки~borderless|В окне~windowed"),
            new Knob("EXPOSURE","Экспозиция","Яркость готовой картинки в ступенях EV. Доступно по F10.","Из игры~|−1 EV~-1|−0,5 EV~-0.5|−0,25 EV~-0.25|0 EV~0|+0,25 EV~0.25|+0,5 EV~0.5|+1 EV~1"),
            new Knob("REFLEX","NVIDIA Reflex","Сокращает задержку на совместимых системах. Boost может поднять энергопотребление.","Из игры~|Выключен~off|Включён~on|Включён + Boost~boost"),
            new Knob("FG_PACE_MADE","Показ промежуточных кадров","Первый вариант привязывает ритм показа к готовности первого промежуточного кадра.","По готовности на GPU~1|По времени запуска кадра~0"),
            new Knob("DYN_LOD","Дальность детализации","При низком FPS динамический режим снижает дальность до 50%.","50%  ·  минимум~24,29,0.5,0.5|50–65%  ·  динамически~20,26,0.5,0.65|50–85%  ·  динамически~20,26,0.5,0.85|75%  ·  фиксировано~20,26,0.75,0.75|Из игры~"),
            new Knob("HUD_SCALE","Размер интерфейса игры","Используется для поддерживаемых режимов HUD.","Из игры~|50%~50%|75%~75%|100%~100%|125%~125%|150%~150%"),
            new Knob("LANGUAGE","Язык меню AURA","Меняет язык панели и меню движка.","Из игры~|Русский~ru|English~en|Deutsch~de|Español~es|Français~fr"),
            new Knob("SAMOGON_MENU","Настройки в F10","Изменение графики в игре или фиксация значений из лаунчера до следующего запуска.","Разрешить изменения~1|Закрепить профиль~0"),
            new Knob("SAMOGON_CUBIC","Метод масштабирования","Авто использует ChanceScale FAST до 80% включительно. При 90% всегда работает Catmull–Rom. Если светлые участки теряют цвет, сравните эти режимы на одном масштабе.","Авто  ·  ChanceScale FAST~0|Catmull–Rom~1")
        },
        new[]{
            new Knob("PRELOAD_THREADS","Потоки компиляции","Авто учитывает ОЗУ и число потоков CPU. Пока открыт экран прогрева, движок может задействовать больше потоков. Ручной выбор действует и при загрузке, и в игре.","По профилю~|2 потока~2|4 потока~4|6 потоков~6|8 потоков~8"),
            new Knob("DSTORAGE_WORKERS","Потоки подгрузки","Фоновая подгрузка ресурсов. Избыточное число потоков может мешать игре.","По профилю~|2 потока~2|3 потока~3|4 потока~4|6 потоков~6|8 потоков~8"),
            new Knob("KEPT_MIPS_MB","Кэш уровней текстур в VRAM","Уменьшение освобождает VRAM ценой повторной подгрузки текстур.","По профилю~|Авто AURA~auto|Не хранить~0|64 МБ~64|96 МБ~96|128 МБ~128|192 МБ~192|256 МБ~256"),
            new Knob("PIPELINE_WAIT_MS","Ожидание подготовки эффектов","Меньший бюджет снижает часть задержек. Возможны пропуски отрисовки. Ноль отключает ограничение.","12 мс~12|4 мс~4|8 мс~8|16 мс~16|24 мс~24|Без лимита~0"),
            new Knob("KEEP_DRAWN_PIPELINES","Ранее встречавшиеся эффекты","Удерживает в ОЗУ объекты, уже использованные при отрисовке.","Держать в памяти~1|Освобождать~0"),
            new Knob("KEEP_WORLD_LOAD","Подготовка игрового мира","Сохраняет до 256 объектов рендера в памяти при входе в мир, пока хватает ОЗУ.","Сохранить при загрузке~1|Освобождать~0"),
            new Knob("QUAD_PREWARM","Прогрев плавных переходов","Дополнительная подготовка вариантов шейдеров увеличит время загрузки и расход ОЗУ.","По истории~|Все варианты~1"),
            new Knob("WARM_MANIFEST","Индекс кэша шейдеров","Обычный режим использует проверенный индекс. Сверка медленнее. Файлы не удаляются.","Использовать~1|Сверять заново~verify|Отключить индекс~0"),
            new Knob("FRAME_THREAD_PRIORITY","Приоритет обработки кадра","Повышает только приоритет потоков кадра, без изменения настроек Windows.","По профилю~|Обычный~0|Выше обычного~1"),
            new Knob("AUDIO_DECODE_THREAD","Декодирование звука","Отдельные потоки устраняют часть ожиданий звука, но занимают CPU.","В отдельных потоках~1|В общем потоке~0")
        },
        new[]{
            new Knob("PROMPTS","Подсказки кнопок","Какие значки показывать для управления.","Автоматически~auto|Клавиатура~keys|Xbox~xbox|PlayStation~playstation"),
            new Knob("MOUSE_CAMERA","Камера мышью","Способ преобразования движения мыши в поворот камеры.","Из игры~|Прямой ввод~direct|Эмуляция стика~stick"),
            new Knob("MOUSE_SENS","Чувствительность мыши","Множитель скорости движения камеры.","Из игры~|0,5×~0.5|0,75×~0.75|1×~1|1,25×~1.25|1,5×~1.5|2×~2|3×~3"),
            new Knob("ADS_SENS","Чувствительность прицела","Множитель во время прицеливания.","Из игры~|0,25×~0.25|0,5×~0.5|0,75×~0.75|1×~1|1,25×~1.25|1,5×~1.5"),
            new Knob("MOUSE_INVERT_Y","Вертикальная ось","Инверсия направления мыши по вертикали.","Из игры~|Обычная~0|Инверсия~1"),
            new Knob("MAP_MOUSE","Мышь на карте","Оставьте только колесо, если курсор мешает управлению.","Автоматически~|Колесо~wheel|Отключить~0"),
            new Knob("DS_TRIGGER_STRENGTH","Усилие курков DualSense","Сила сопротивления адаптивных курков.","Из игры~|Выключено~off|Слабое~weak|Среднее~medium|Сильное~strong"),
            new Knob("DS_LIGHTBAR","Подсветка DualSense","Цвет световой полосы контроллера.","Из игры~|Выключена~off|Синяя~blue|Красная~red|Янтарная~amber|Зелёная~green|Розовая~magenta|Белая~white"),
            new Knob("DS_TOUCHPAD","Сенсорная панель DualSense","Панорамирование карты и жесты в игре.","Автоматически~|Только карта~map|Две зоны~split|Выключена~off"),
            new Knob("DS_HAPTICS","Вибрация DualSense","Передача тактильных эффектов на совместимый контроллер.","Автоматически~|Выключена~0|Включена~1")
        }
    };
    internal static readonly Knob[] All=GroupsData.SelectMany(g=>g).ToArray();
    internal readonly int[] Pick=new int[All.Length];
    internal void Read(string key,string value) {
        if(!key.StartsWith("opt."))return;
        int i=Array.FindIndex(All,k=>k.Key==key.Substring(4));
        if(i<0)return;
        int n=Array.IndexOf(All[i].Values,value);
        if(n>=0)Pick[i]=n;
    }
    internal string[] Lines(){
        return All.Select((k,i)=>"opt."+k.Key+"="+k.Values[Pick[i]]).ToArray();
    }
    internal void Apply(StringDictionary env) {
        for(int i=0;i<All.Length;i++) {
            var k=All[i];string v=k.Values[Pick[i]];
            if(k.Key=="DYN_LOD" && v=="")env.Remove("LARP_DYN_LOD");
            if(k.Key=="KEPT_MIPS_MB" && v=="auto"){env.Remove("LARP_KEPT_MIPS_MB");continue;}
            if(v!="")env[k.Key.StartsWith("SAMOGON_",StringComparison.Ordinal)?k.Key:"LARP_"+k.Key]=v;
        }
    }
}
}
