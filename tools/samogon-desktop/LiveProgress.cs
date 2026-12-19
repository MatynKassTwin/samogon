using System;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;

namespace Samogon {
// Read each byte of a run at most once. Tracing may split a record across
// writes, including the ANSI escapes bracketing the field names.
internal sealed class LiveProgress {
    internal enum Stage { Starting, Warmup, Menu, World, Scene, Playing, Idle, Stopping }
    internal Stage Phase {get; private set;}
    internal int Remaining=-1, Planned=-1, Completed=-1;
    internal int Blocks=-1, TotalBlocks, LocalMiB;
    int writing=-1, writesTotal, writeErrors;
    internal bool Writing {get {return writing>=0 && Blocks<0;}}
    internal bool SavingIndex {get {return Writing && writing==0;}}
    int scanned=-1, sourceEntries;
    bool scanDone;
    internal bool Scanning {get {return !scanDone && scanned>=0 && Blocks<0 && (Phase==Stage.Starting || Phase==Stage.Warmup);}}
    internal SessionHistory History=new SessionHistory();
    internal string Generator="";
    string render="", method="", factors="", detail="";
    // A selected multiplier belongs to one source-frame interval. Present
    // calls alone cannot establish the choice (resets, drops and capture).
    internal string InputSize(double now) {return IsLive(now)?render:"";}
    internal string Method(double now) {return InputSize(now)==""?"":method;}
    internal string Choice(double now) {return IsLive(now)&&Paired&&Generator=="ChanceFrame"?factors:"";}
    internal string Detail(double now) {return Choice(now)==""?"":detail;}
    static readonly Regex PassSize=new Regex(@"\brender=([1-9]\d{1,4})x([1-9]\d{1,4})\s+output=([1-9]\d{1,4})x([1-9]\d{1,4})\b");
    static readonly Regex Chosen=new Regex(@"\bsingle=([0-9]{1,6}) double=([0-9]{1,6}) triple=([0-9]{1,6}) seeded=([0-9]{1,6}) target=(0|30|40|48|60)\b");
    void ForgetPass(){upscaled=false;render=method="";}
    void Pass(string line){
        ForgetPass();
        if(!phasesBuilt || !line.Contains("stretch_only=false"))return;
        upscaled=true;
        var m=PassSize.Match(line);
        if(!m.Success)return;
        for(int i=1;i<=4;i++) {
            int side;
            if(!int.TryParse(m.Groups[i].Value,out side)||side>16384||side<64)return;
        }
        render=m.Groups[1].Value+" × "+m.Groups[2].Value;
        string up=line.Contains("path=\"cubic ")?"Catmull–Rom":
            line.Contains("path=\"fast ")?"ChanceScale FAST":"ChanceScale";
        method=up+"  ·  Эффекты "+m.Groups[3].Value+" × "+m.Groups[4].Value;
    }
    void Factors(string line,double now){
        if(!Paired || Generator!="ChanceFrame" || !IsLive(now) || now-measured>3)return;
        var m=Chosen.Match(line);
        if(!m.Success)return;
        int a=int.Parse(m.Groups[1].Value), b=int.Parse(m.Groups[2].Value), c=int.Parse(m.Groups[3].Value);
        if(a+b+c==0)return;
        factors=(a>0?"1×":"")+(b>0?(a>0?" / ":"")+"2×":"")+(c>0?(a+b>0?" / ":"")+"3×":"");
        detail="Выбор ChanceFrame по исходным кадрам за интервал\n1× — "+Count(a)+"     2× — "+Count(b)+"     3× — "+Count(c)+
            "\nОбновлений истории без генерации — "+m.Groups[4].Value+
            (m.Groups[5].Value=="0"?"":"\nОриентир авто — "+m.Groups[5].Value+" FPS");
    }
    internal double Fps, Calls;
    internal bool Paired;
    internal int Busy=-1, LocalUsed=-1, Budget=-1, Slow=-1;
    internal double Longest=-1;
    int pendingSlow=-1;
    double pendingLongest=-1, pendingTime;
    double measured;
    void ClearMetrics() {
        Busy=LocalUsed=Budget=Slow=-1;
        Longest=-1; factors=detail="";
    }
    void DropTiming(){
        pendingSlow=-1;pendingLongest=-1;
    }
    internal bool HaveCounters(double now){
        return IsLive(now) && (Busy>=0 || Budget>0 || Longest>=0);
    }
    internal string VramText { get {
        return Budget>0?Count(LocalUsed)+" / "+Count(Budget):"—";
    }}
    internal string StallText { get {
        return Longest>=0?RateText(Longest)+" мс"+(Slow>0?"  ·  ×"+Slow:""):"—";
    }}
    bool skipPair, phasesBuilt, upscaled;
    double candidate;
    string tail="";
    long offset;
    readonly byte[] buffer=new byte[65536];
    static readonly Regex Ansi=new Regex(@"\x1b\[[0-?]*[ -/]*[@-~]");
    static readonly Regex ScanCount=new Regex(@"\bscanned=(\d{1,3})\s+total=256\s+entries=(\d{1,6})\b");
    static readonly Regex WritingCount=new Regex(@"\bpending=(\d{1,8})\s+total=(\d{1,8})\s+failed=(\d{1,8})\b");
    static readonly Regex BlockCount=new Regex(@"\bshards=(\d+)\s+total=(\d+)(?:\s+mib=(\d+))?");
    static readonly Regex Queue=new Regex(@"in earlier runs are queued .*?\bqueued=(\d+)\s+quad_mask_variants=(\d+)");
    static readonly Regex Done=new Regex(@"\bmade=(\d+)");
    static readonly Regex Rate=new Regex(@"host: ([0-9.]+) fps, [0-9.]+ ms/frame.*? (\d+) draws/frame");
    static readonly Regex Occupied=new Regex(@"the card about (\d{1,3})% busy\b");
    static readonly Regex Card=new Regex(@"host:\s+card memory, the system's count: the card's own in use (\d{1,7}) MB of a budget of (\d{1,7}) MB\b");
    static readonly Regex Timing=new Regex(@"host: times between presents over \d+ frames: .*?\blongest ([\d.]{1,10});.*?\bge100ms=(\d{1,6})\b");
    static readonly Regex Left=new Regex(@"\((\d+) being made\)");
    static readonly Regex Mode=new Regex(@"\b(ChanceFrame|MVFG|DLSS|FSR|DittoSR|XeSS) frame generation: on\b");
    static readonly Regex Present=new Regex(@"host: (ChanceFrame|MVFG): ([0-9.]+) Present calls/s, ([0-9.]+) title frames/s");
    static readonly CultureInfo Ru=CultureInfo.GetCultureInfo("ru-RU");
    static string Count(int x) {return x<0?"—":x.ToString("N0",Ru);}
    static string RateText(double x) {return x.ToString("0.#",Ru);}
    static bool Number(string s,out double v) {
        return double.TryParse(s,NumberStyles.AllowDecimalPoint,CultureInfo.InvariantCulture,out v) && v>=0 && v<100000;
    }
    internal void Read(string file,double now) {
        using(var f=File.Open(file,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete)) {
            long end=f.Length;
            if(end<offset) {
                offset=0; tail=""; Phase=Stage.Starting;
                ClearMetrics(); DropTiming(); measured=0; History=new SessionHistory();
                Blocks=-1;TotalBlocks=LocalMiB=0;
                writing=-1;writesTotal=writeErrors=0;
                scanned=-1;sourceEntries=0;scanDone=false;
                Remaining=Planned=Completed=-1; Generator=""; Calls=Fps=0; Paired=skipPair=false;
                phasesBuilt=false; ForgetPass(); candidate=0;
            }
            f.Position=offset;
            // Bound work during a burst to 256 KiB per poll. Only ASCII
            // tracing markers are parsed, never any paths or user values.
            for(int i=0;i<4 && offset<end;i++) {
                int n=f.Read(buffer,0,(int)Math.Min(end-offset,buffer.Length));
                if(n==0)break;
                offset+=n; Feed(Encoding.UTF8.GetString(buffer,0,n),now);
            }
        }
    }
    internal void Feed(string chunk,double now) {
        string text=tail+chunk;
        int start=0,end;
        while((end=text.IndexOf('\n',start))>=0) {
            if(end-start<=16384) {
                string line=text.Substring(start,end-start);
                Record(line.IndexOf('\x1b')<0?line:Ansi.Replace(line,""),now);
            }
            start=end+1;
        }
        tail=text.Length-start>16384?"":text.Substring(start);
    }
    void Record(string line,double now) {
        if(line.Contains("title: constraining then suspending")||line.Contains("title: ending (suspended)")){
            Phase=Stage.Stopping; return;
        }
        if(Phase==Stage.Stopping)return;
        int n,k;
        Match m;
        if(line.Contains("Samogon: local PSO index ready"))scanDone=true;
        if(!scanDone && line.Contains("Samogon: local PSO scan ")) {
            m=ScanCount.Match(line);
            if(m.Success && int.TryParse(m.Groups[1].Value,out n) && int.TryParse(m.Groups[2].Value,out k) &&
                n>=scanned && n<=256 && k>=sourceEntries && k<=n*2048) {
                scanned=n;sourceEntries=k;scanDone=n==256;
            }
            return;
        }
        if(line.Contains("Samogon: PSO writer ")) {
            int bad;
            m=WritingCount.Match(line);
            if(m.Success && Blocks<0 && int.TryParse(m.Groups[1].Value,out n)
                && int.TryParse(m.Groups[2].Value,out k) && int.TryParse(m.Groups[3].Value,out bad)
                && n<=k && k>=writesTotal && bad>=writeErrors) {
                writing=n;writesTotal=k;writeErrors=bad;scanDone=true;
            }
            return;
        }
        if(line.Contains("pipelines: preload done, leaving"))writing=-1;
        if(line.Contains("Samogon: local PSO copy ")) {
            m=BlockCount.Match(line);
            if(m.Success && int.TryParse(m.Groups[1].Value,out n) && int.TryParse(m.Groups[2].Value,out k) &&
                n<=k && k>0 && k<=65536) {
                Blocks=n;TotalBlocks=k;int.TryParse(m.Groups[3].Value,out LocalMiB);
            }
            return;
        }
        if(Blocks>=0)return;
        if(line.Contains("in earlier runs are queued")) {
            m=Queue.Match(line);
            if(m.Success && int.TryParse(m.Groups[1].Value,out n) && int.TryParse(m.Groups[2].Value,out k) && n<=int.MaxValue-k) {
                Planned=n+k;
                if(Planned>0)Phase=Stage.Warmup;
            }
        }else if(line.Contains("every queued one is made")) {
            m=Done.Match(line);
            Completed=m.Success && int.TryParse(m.Groups[1].Value,out n)?n:-1;
            scanDone=true;
            Remaining=0; Phase=Stage.Menu; phasesBuilt=false; ForgetPass(); candidate=0;
        }else if(line.Contains("render phases are built")||line.Contains("the world's load is over")) {
            Remaining=0; Phase=Stage.Scene; phasesBuilt=true; candidate=0;
        }else if(line.Contains("ChanceScale: pass recorded for these sizes")) {
            Pass(line);
        }else if(line.Contains("Samogon ChanceFrame: selected multipliers on input frames ")) {
            Factors(line,now);
        }else if(line.Contains("upscaler: the settings' choice taken") ||
                 (line.Contains("upscaler: the title made its FidelityFX context") && !line.Contains("upscaler=\"ChanceScale\""))) {
            ForgetPass();
        }else if(line.Contains("ChanceScale: input mode chosen by ")) {
            // Older runs print the pass record only once, while still stretching.
            // chancescale.rs calls input_mode() only on the full model path.
            upscaled=phasesBuilt;
        }else if(line.Contains("ChanceScale: given up") || line.Contains("ChanceScale cannot answer") ||
                 line.Contains("ChanceScale: a dispatch got a plain stretch")) {
            ForgetPass();
        }else if(line.Contains("frame generation: on")) {
            m=Mode.Match(line);
            if(m.Success) {
                factors=detail=""; skipPair=Generator!="";
                Generator=m.Groups[1].Value; Paired=false;
            }
        }else if(line.Contains("frame generation: off")||line.Contains("no frame generation in this run")) {
            Generator="Выкл."; Paired=skipPair=false; factors=detail=""; candidate=0;
        }else if(line.Contains("host: times between presents over ")) {
            DropTiming();
            m=Timing.Match(line);
            double ms;
            if(m.Success && Number(m.Groups[1].Value,out ms) && int.TryParse(m.Groups[2].Value,out n)){
                pendingTime=now;pendingLongest=ms;pendingSlow=n;
            }
        }else if(line.Contains("card memory, the system's count")) {
            if((Phase!=Stage.Playing && candidate<=0) || now-measured>3)return;
            m=Card.Match(line);
            if(m.Success && int.TryParse(m.Groups[1].Value,out n) && int.TryParse(m.Groups[2].Value,out k) && k>0){
                LocalUsed=n;Budget=k;
                History.Card(n,k);
            }
        }else if(line.Contains("Samogon memory: ")) {
            if(IsLive(now) && now-measured<=3)History.Pools(line);
        }else if(line.Contains("Samogon PSO: ")) {
            if(IsLive(now) && now-measured<=3)History.Wait(line);
        }else if(line.Contains(" fps, ")) {
            m=Rate.Match(line);
            double fps;
            if(!m.Success || !Number(m.Groups[1].Value,out fps) || !int.TryParse(m.Groups[2].Value,out k)){
                if(line.Contains("host: "))DropTiming();
                return;
            }
            ClearMetrics(); History.Next();
            if(pendingLongest>=0 && now-pendingTime<=3){
                Longest=pendingLongest;Slow=pendingSlow;
            }
            DropTiming();
            m=Occupied.Match(line);
            if(m.Success && int.TryParse(m.Groups[1].Value,out n) && n<=100)Busy=n;
            m=Left.Match(line); Remaining=m.Success && int.TryParse(m.Groups[1].Value,out n)?n:-1;
            Paired=false; Calls=Fps=candidate=0;
            // Keep the 2,000-draw heavy gate. For the live panel only, also
            // allow lighter 3D scenes after world load with a full upscale or
            // extra presents in THIS sample. Menu frames here have 1–14 draws.
            if(Phase==Stage.Starting && Remaining>0)Phase=Stage.Warmup;
            if(Phase==Stage.Warmup)return;
            if(Phase==Stage.Menu && Remaining>0)Phase=Stage.World;
            if(Phase==Stage.Menu || Phase==Stage.World)return;
            bool lighter=phasesBuilt && k>500 && fps>0;
            measured=now;
            if(k>=2000 || (lighter && upscaled)) {
                Phase=Stage.Playing; Fps=fps; History.Add(this);
            }else {
                if(lighter)candidate=fps;
                if(Phase==Stage.Playing)Phase=Stage.Idle;
            }
        }else if(line.Contains(" Present calls/s")) {
            m=Present.Match(line);
            if(!m.Success)return;
            if(skipPair){skipPair=false;return;}
            double calls,source;
            if(now-measured>3 || !Number(m.Groups[2].Value,out calls) ||
               !Number(m.Groups[3].Value,out source))return;
            if(candidate>0 && Math.Abs(source-candidate)<=0.05 && calls>source+0.1) {
                Phase=Stage.Playing; Fps=candidate; candidate=0; History.Add(this);
            }
            if(Phase!=Stage.Playing || Math.Abs(source-Fps)>0.05)return;
            Generator=m.Groups[1].Value; Calls=calls; Paired=true;
        }
    }
    internal bool IsLive(double now) {return Phase==Stage.Playing && now-measured<=15;}
    internal string Hint(double now) {
        if(Scanning)return "Сверяем список эффектов с файлами пакета. На жёстком диске это может занять время.";
        switch(Phase) {
            case Stage.Warmup:
                if(Remaining==0)return "Очередь пуста. Движок ещё не подтвердил завершение.";
                return "PSO — объекты рендеринга. Размер очереди может меняться.";
            case Stage.Menu:return "Показатели меню не входят в игровой FPS.";
            case Stage.World:return "Общее число объектов мира заранее неизвестно.";
            case Stage.Scene:return "Загрузка уровня может продолжаться после подготовки PSO.";
            case Stage.Idle:return "Ждём следующий замер трёхмерной сцены.";
            case Stage.Playing:
                if(!IsLive(now))return "Свежих замеров пока нет.";
                if(Paired && Calls>Fps+0.1)return "Генерация добавляет вызовы Present. Их частота может отличаться от FPS на экране.";
                if(Paired)return "В этом интервале дополнительных вызовов Present нет.";
                return Generator=="Выкл."?"Показана частота кадров самой игры.":"Ждём подтверждения работы генератора.";
            case Stage.Stopping:return "После выхода появится отчёт на вкладке «Данные».";
            default:return "Счётчики появятся после формирования очереди.";
        }
    }
    internal string Title {
        get {
            if(Scanning)return "Проверка кэша";
            switch(Phase) {
                case Stage.Warmup:return "Подготовка шейдеров";
                case Stage.Menu:return "Меню игры";
                case Stage.World:return "Загрузка мира";
                case Stage.Scene:return "Подготовка сцены";
                case Stage.Playing:return "Игра";
                case Stage.Idle:return "Меню или лёгкая сцена";
                case Stage.Stopping:return "Завершение";
                default:return "Чтение кэша";
            }
        }
    }
    internal string Summary {
        get {
            if(Scanning)return "Проверяем файлы эффектов для текущей видеокарты…";
            switch(Phase) {
                case Stage.Warmup:return Remaining==0?"Проверяем готовность к запуску…":"Игра примет ввод после прогрева.";
                case Stage.Menu:return "Прогрев завершён. Можно продолжить в окне игры.";
                case Stage.World:return "Новые объекты добавляются по мере загрузки мира.";
                case Stage.Scene:return "Очередь мира обработана. Ждём кадры сцены.";
                case Stage.Playing:return "F1   Клавиши    ·    F9   FPS    ·    F10   Меню";
                case Stage.Idle:return "Показатели появятся при возвращении к игре.";
                case Stage.Stopping:return "Ожидаем закрытия игры.";
                default:return "Ожидаем данные движка…";
            }
        }
    }
    // The initial queue may grow. Only the final made= field is exact.
    // The world has no known total, so it never gets a percentage.
    internal double Fraction {
        get {
            if(Scanning)return (double)scanned/256;
            if(Blocks>=0)return (double)Blocks/TotalBlocks;
            if(Writing)return writing>0 && writesTotal>0 && writeErrors==0 ? 1.0-(double)writing/writesTotal : -1;
            return Phase==Stage.Warmup && Planned>0 && Remaining>0 && Remaining<=Planned?1.0-(double)Remaining/Planned:-1;
        }
    }
    internal string[] Stats(double now) {
        if(Scanning)return new[]{"Проверено папок",Count(scanned),"Всего папок","256","Найдено файлов",Count(sourceEntries)};
        if(Blocks>=0)return new[]{"Обработано блоков",Count(Blocks),"Всего блоков",Count(TotalBlocks),"Объём, МиБ",Count(LocalMiB)};
        if(Writing)return new[]{"В очереди записи",Count(writing),"В начале этапа",Count(writesTotal),"Ошибок записи",Count(writeErrors)};
        if(Phase==Stage.Playing || Phase==Stage.Idle) {
            bool fresh=IsLive(now);
            string selected=Choice(now);
            return new[]{"Базовый FPS",fresh?RateText(Fps):"—",selected==""?"Генератор":"ChanceFrame · выбор",
                selected!=""?selected:Generator==""||!fresh?"—":Generator,
                "Вызовов Present/с",fresh&&Paired?RateText(Calls):"—"};
        }
        bool approx=Fraction>=0;
        return new[]{approx?"Готово PSO, оценка":"Готово при прогреве",approx?"≈ "+Count(Planned-Remaining):Count(Completed),
            Phase==Stage.World?"Осталось для мира":"Осталось PSO",Count(Remaining),"В начале прогрева",Count(Planned)};
    }
}
}
