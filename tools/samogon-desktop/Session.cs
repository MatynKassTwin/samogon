using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;

namespace Samogon {
internal sealed class Session {
    internal readonly string Root, Engine, Logs, Copies, Config;
    internal string Data {get {return Path.Combine(Root,"data",TitleId().ToString("X8",CultureInfo.InvariantCulture));}}
    internal string Game = "";
    internal bool Reserve, Detailed, Stripes;
    internal bool Effects=true;
    internal readonly Tuning Tune=new Tuning();
    internal int[] Pick = new int[8];
    internal static readonly string[] Names = {"Баланс", "Качество", "Лёгкий", "GTX 1660", "Турбо"};
    internal const int GTX=3, Turbo=4;
    internal static readonly string[] Sizes = {"960 × 544", "1120 × 624", "1280 × 720", "1472 × 832", "1536 × 864", "1728 × 976", "800 × 448"};
    internal static readonly string[] Scale = {"0.5","0.58","quality","0.77","0.8","0.9","0.42"};
    internal static readonly string[] Height = {"544","624","720","832","864","976","448"};
    internal static readonly string[] Labels = {"Масштаб рендера", "Генерация кадров", "Освещение", "Размытие в движении",
        "Текстуры", "Бюджет подгрузки", "Целевой базовый FPS", "Панель по F9"};
    internal static readonly string[][] Options = {
        new [] {"50%  ·  960 × 544","58%  ·  1120 × 624","67%  ·  1280 × 720","77%  ·  1472 × 832","80%  ·  1536 × 864","90%  ·  1728 × 976  ·  Кубический","42%  ·  800 × 448  ·  Турбо"},
        new [] {"Без генерации","ChanceFrame 2×","ChanceFrame 3×","MVFG 2×","MVFG 3×"},
        new [] {"Простой свет","Динамический свет","Без замен шейдеров"},
        new [] {"Выключено","Лёгкое  ·  25%","Из настроек игры"},
        new [] {"Полная детализация","На уровень ниже","На два уровня ниже"},
        new [] {"Авто / настройки игры","1800 МБ","2200 МБ","1400 МБ","1600 МБ","2000 МБ","2400 МБ"},
        // Append, never reorder. Old ini files store these three indices.
        new [] {"30 FPS","40 FPS","60 FPS","15 FPS","18 FPS","20 FPS","24 FPS","25 FPS"},
        new [] {"Выключена","Компактная","Подробная"}
    };
    // These are targets. Frame generation is evaluated independently in the log.
    internal static readonly int[][] Presets = {
        new [] {2,1,0,0,1,0,0,1}, new [] {4,2,0,0,1,0,0,1}, new [] {1,1,0,0,2,4,0,1},
        new [] {0,1,0,0,2,3,0,1}, new [] {6,0,0,0,2,3,0,1}
    };
    // These are the only advanced values the card profile owns. Controls,
    // language, global accessibility options and the chosen game stay put.
    static readonly Dictionary<int,int> Optimized=VideoOptions(new Dictionary<string,string>{
        {"SAMOGON_HEAPS","compact"},{"SAMOGON_TERRAIN","low"},{"SAMOGON_SHADOWS","low"},
        {"SAMOGON_WATER","simple"},{"SAMOGON_TEXTURE_STEPS","5"},{"SAMOGON_TEXTURE_RANGE","low"},
        {"SAMOGON_SHADER_CACHE","full"},{"SAMOGON_VRS","wide"},{"SAMOGON_PSO_PACK","large"},
        {"SAMOGON_CUBIC","1"},{"SAMOGON_STABILITY","clean"},{"SAMOGON_FADES","defer"},
        {"SAMOGON_COMPOSITE","hd"},{"KEPT_MIPS_MB","64"},{"SAMOGON_LIGHT_GUARD","all"},
        {"SAMOGON_HDR_GUARD","1"},{"DYN_LOD","24,29,0.5,0.5"},{"SAMOGON_AO","half"},
        {"KEEP_DRAWN_PIPELINES","1"},{"KEEP_WORLD_LOAD","1"},{"WARM_MANIFEST","1"}
    });
    static Dictionary<int,int> VideoOptions(Dictionary<string,string> config){
        var result=new Dictionary<int,int>();
        foreach(var option in config){
            int k=Array.FindIndex(Tuning.All,d=>d.Key==option.Key);
            int i=k<0?-1:Array.IndexOf(Tuning.All[k].Values,option.Value);
            if(i<0)throw new InvalidOperationException("Неизвестная настройка "+option.Key);
            result.Add(k,i);
        }
        return result;
    }

    static readonly Dictionary<int,int> Native=NativeOptions();
    static Dictionary<int,int> NativeOptions(){
        var values=new Dictionary<int,int>(Optimized);
        foreach(var pair in VideoOptions(new Dictionary<string,string>{{"SAMOGON_AO","off"}})) {
            if(!values.ContainsKey(pair.Key))throw new InvalidOperationException("Проверьте параметры восстановления.");
            values[pair.Key]=pair.Value;
        }
        return values;
    }
    static bool IsCard(int mode){return mode==GTX||mode==Turbo;}
    static Dictionary<int,int> CardOptions(int mode){return mode==Turbo?Native:Optimized;}
    sealed class Previous {
        internal int Active=GTX;
        internal int[] Main;
        internal bool Reserve, Detailed, Applied;
        internal readonly Dictionary<int,int> Options=new Dictionary<int,int>();
        internal IEnumerable<string> Lines(){
            yield return "before.applied="+(Applied?"1":"0");
            yield return "before.mode="+(Active==Turbo?"turbo":"gtx");
            yield return "before.profile_v1="+string.Join(",",Main);
            yield return "before.reserve="+(Reserve?"1":"0");
            yield return "before.details="+(Detailed?"1":"0");
            foreach(var pair in Options){
                var k=Tuning.All[pair.Key];
                yield return "before.opt."+k.Key+"="+k.Values[pair.Value];
            }
        }
        internal static Previous Parse(Dictionary<string,string> stored) {
            string value,reserve,details,applied;
            int[] pick;
            if(!stored.TryGetValue("applied",out applied) || (applied!="0"&&applied!="1") ||
               !stored.TryGetValue("profile_v1",out value) || !TryPicks(value,out pick) ||
               !stored.TryGetValue("reserve",out reserve) || (reserve!="0"&&reserve!="1") ||
               !stored.TryGetValue("details",out details) || (details!="0"&&details!="1"))return null;
            var prior=new Previous { Applied=applied=="1", Main=pick, Reserve=reserve=="1", Detailed=details=="1" };
            // Older snapshots only had the GTX 1660 variant.
            if(stored.TryGetValue("mode",out value)){
                if(value!="turbo"&&value!="gtx")return null;
                prior.Active=value=="turbo"?Turbo:GTX;
            }
            foreach(int k in Optimized.Keys){
                if(!stored.TryGetValue("opt."+Tuning.All[k].Key,out value))return null;
                int index=Array.IndexOf(Tuning.All[k].Values,value);
                if(index<0)return null;
                prior.Options.Add(k,index);
            }
            return prior;
        }
    }
    Previous previous;
    internal bool CanUndo {get {return previous!=null;}}
    internal void UndoVideo(){
        if(previous==null)return;
        Pick=previous.Main;Reserve=previous.Reserve;Detailed=previous.Detailed;
        foreach(var p in previous.Options)Tune.Pick[p.Key]=p.Value;
        previous=null;
    }
    internal void Preset(int i) {
        if(IsCard(i)){
            if((previous==null||!previous.Applied) && Matching!=i){
                previous=new Previous {Main=(int[])Pick.Clone(),Reserve=Reserve,Detailed=Detailed};
                foreach(int k in Optimized.Keys)previous.Options.Add(k,Tune.Pick[k]);
            }
            if(previous!=null){previous.Applied=true;previous.Active=i;}
            foreach(var p in CardOptions(i))Tune.Pick[p.Key]=p.Value;
        }else if(previous!=null&&previous.Applied){
            previous.Applied=false;
            var applied=CardOptions(previous.Active);
            // Preserve explicit overrides made since applying the profile.
            foreach(var p in previous.Options)if(Tune.Pick[p.Key]==applied[p.Key])Tune.Pick[p.Key]=p.Value;
        }
        Pick=(int[])Presets[i].Clone();Reserve=i==2;Detailed=false;
    }
    internal int Matching { get {
        int match=Array.FindIndex(Presets,x=>x.SequenceEqual(Pick));
        if(IsCard(match) && (Reserve||Detailed||CardOptions(match).Any(p=>Tune.Pick[p.Key]!=p.Value)))return -1;
        return match;
    } }
    static bool TryPicks(string text,out int[] pick){
        pick=new int[Options.Length];
        string[] fields=text.Split(',');
        if(fields.Length!=pick.Length)return false;
        for(int i=0;i<fields.Length;i++)
            if(!int.TryParse(fields[i],out pick[i])||pick[i]<0||pick[i]>=Options[i].Length)return false;
        return true;
    }
    internal static string ReadResource(string name) {
        using(var stream=Assembly.GetExecutingAssembly().GetManifestResourceStream(name)) {
            if(stream==null) return "";
            using(var sr=new StreamReader(stream,Encoding.UTF8)) return sr.ReadToEnd();
        }
    }
    internal Session(string folder) {
        Root=Path.GetFullPath(folder);
        Engine=Path.Combine(Root,@"bin\perf720\aura.exe");
        Logs=Path.Combine(Root,"logs");
        Copies=Path.Combine(Root,"save-backups");
        Config=Path.Combine(Root,"samogon-user.ini");
        Preset(0);
    }
    static readonly Encoding StrictUtf8=new UTF8Encoding(false,true);
    uint TitleId() {
        // Keep access to the original package's profile before an EXE is chosen.
        if(string.IsNullOrWhiteSpace(Game))return 0x7952987A;
        try {
            string path=Path.Combine(Path.GetDirectoryName(Path.GetFullPath(Game)),"MicrosoftGame.config");
            if(!File.Exists(path))return 0;
            return ParseTitleId(StrictUtf8.GetString(File.ReadAllBytes(path)));
        } catch(IOException) {} catch(UnauthorizedAccessException) {} catch(ArgumentException) {} catch(NotSupportedException) {}
        return 0;
    }
    // Match larp-hle runtime::elements. Only the first direct Game/TitleId
    // counts. Read the text up to '<', without expanding XML entities or DTDs.
    static uint ParseTitleId(string text) {
        var path=new List<string>();
        int pos=0;
        while((pos=text.IndexOf('<',pos))>=0) {
            int start=pos+1;
            string end=string.CompareOrdinal(text,pos,"<!--",0,4)==0?"-->":
                string.CompareOrdinal(text,pos,"<![CDATA[",0,9)==0?"]]>":">";
            int stop=text.IndexOf(end,start,StringComparison.Ordinal);
            if(stop<0)break;
            pos=stop+end.Length;
            string tag=text.Substring(start,stop-start);
            if(tag.Length==0 || tag[0]=='!' || tag[0]=='?')continue;
            if(tag[0]=='/') {
                int at=path.LastIndexOf(tag.Substring(1).Trim());
                if(at>=0)path.RemoveRange(at,path.Count-at);
                continue;
            }
            string name=tag.TrimEnd('/').Split((char[])null,StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
            if(path.Count==1 && path[0]=="Game" && name=="TitleId") {
                int next=text.IndexOf('<',pos);
                string value=text.Substring(pos,(next<0?text.Length:next)-pos).Trim();
                if(value.StartsWith("+",StringComparison.Ordinal))value=value.Substring(1);
                uint id;
                return value.IndexOf('\0')<0 && uint.TryParse(value,NumberStyles.AllowHexSpecifier,CultureInfo.InvariantCulture,out id)?id:0;
            }
            if(tag[tag.Length-1]!='/')path.Add(name);
        }
        return 0;
    }
    static string[] LegacyLines(string file) {
        try {return File.ReadAllLines(file,StrictUtf8);}
        catch(DecoderFallbackException) {return File.ReadAllLines(file,Encoding.Default);}
    }
    internal void Load() {
        try {
            string old=Path.Combine(Root,"game-dir.txt");
            if (File.Exists(old)) {
                var lines=LegacyLines(old);
                if(lines.Length>1) Game=lines[1].Trim().Trim('"');
                else if (lines.Length==1) {
                    string script=Path.Combine(Root,@"bin\launch-aura.ps1");
                    if(File.Exists(script)) {
                        var m=Regex.Match(string.Join("\n",LegacyLines(script)),@"\$title\s*=\s*Join-Path\s+\$gameDir\s+'([^']+\.exe)'");
                        if(m.Success)Game=Path.Combine(lines[0].Trim().Trim('"'),Path.GetFileName(m.Groups[1].Value));
                    }
                }
            }
        } catch(IOException) {} catch(UnauthorizedAccessException) {} catch(ArgumentException) {}
        previous=null;
        if(!File.Exists(Config))return;
        var stored=new Dictionary<string,string>();
        foreach(string l in File.ReadAllLines(Config,Encoding.UTF8)) {
            int p=l.IndexOf('=');
            if(p<0)continue;
            string key=l.Substring(0,p),v=l.Substring(p+1);
            // A temporarily missing drive must not silently switch the user's
            // explicit selection back to a different game-dir.txt executable.
            // Problem() still validates the PE before allowing a launch.
            if(key=="game" && ExeName(v)) Game=v;
            if(key=="reserve")Reserve=v=="1";
            if(key=="details")Detailed=v=="1";
            if(key=="stripes")Stripes=v=="1";
            if(key=="effects")Effects=v!="0";
            Tune.Read(key,v);
            int[] candidate;
            if(key=="profile_v1" && TryPicks(v,out candidate))Pick=candidate;
            if(key.StartsWith("before.",StringComparison.Ordinal))stored[key.Substring(7)]=v;
        }
        previous=Previous.Parse(stored);
    }
    internal void Save() {
        string tmp=Config+"."+Guid.NewGuid().ToString("N")+".tmp";
        File.WriteAllLines(tmp,new[]{"profile_v1="+string.Join(",",Pick),"reserve="+(Reserve?"1":"0"),
            "details="+(Detailed?"1":"0"),"stripes="+(Stripes?"1":"0"),"effects="+(Effects?"1":"0"),"game="+Game}.Concat(Tune.Lines())
            .Concat(previous==null?Enumerable.Empty<string>():previous.Lines()),Encoding.UTF8);
        if(File.Exists(Config)) File.Replace(tmp,Config,null); else File.Move(tmp,Config);
    }
    static bool ExeName(string file) {
        return !string.IsNullOrEmpty(file) && file.IndexOfAny(new[]{'"','\r','\n','\0'})<0
            && file.EndsWith(".exe",StringComparison.OrdinalIgnoreCase);
    }
    internal static bool ValidExe(string file) {
        try {
            if(!ExeName(file)||!File.Exists(file))return false;
            using(var r=new BinaryReader(File.Open(file,FileMode.Open,FileAccess.Read,FileShare.ReadWrite))) {
                if(r.ReadUInt16()!=0x5a4d)return false;
                r.BaseStream.Position=60;uint pos=r.ReadUInt32();
                if(pos<64||pos+26L>r.BaseStream.Length)return false;
                r.BaseStream.Position=pos;
                if(r.ReadUInt32()!=0x4550||r.ReadUInt16()!=0x8664)return false;
                r.BaseStream.Position+=18;
                return r.ReadUInt16()==0x20b;
            }
        }catch{return false;}
    }
    internal bool Adaptive {
        get {return (Pick[1]==1||Pick[1]==2) && Tune.Pick[Array.FindIndex(Tuning.All,k=>k.Key=="SAMOGON_FRAME_FLOOR")]!=0;}
    }
    internal bool LowPost {get {return (Pick[0]==0||Pick[0]==1||Pick[0]==6)
        && Tune.Pick[Array.FindIndex(Tuning.All,k=>k.Key=="SAMOGON_COMPOSITE")]==1;}}
    internal string RenderScale {get {return !LowPost?Scale[Pick[0]]:Pick[0]==6?"0.625":Pick[0]==0?"0.75":"0.875";}}
    internal bool Cubic {get {return Pick[0]==5 || (LowPost&&Pick[0]==1) || Tune.Pick[Array.FindIndex(Tuning.All,k=>k.Key=="SAMOGON_CUBIC")]==1;}}
    internal string Problem() {
        if(!ValidExe(Engine))return "Не найден движок Samogon";
        if(!Cubic && !File.Exists(Path.Combine(Root,@"bin\chancescale\chancescale_fast.csfr")))return "Нет модели ChanceScale FAST";
        if(Pick[2]!=2 && !Directory.Exists(Path.Combine(Root,@"bin\shader-replace-softrt")))return "Нет папки шейдеров освещения";
        if(!ValidExe(Game))return "Выберите файл игры";
        if(new[]{Engine,Path.Combine(Root,@"bin\aura.exe"),Assembly.GetExecutingAssembly().Location}.Any(f=>string.Equals(Path.GetFullPath(Game),f,StringComparison.OrdinalIgnoreCase)))return "Укажите игру, а не лаунчер";
        return null;
    }
    internal string Log {get {return Path.Combine(Logs,"play.log");}}
    internal string WarmLog {get {return Path.Combine(Logs,"preload.log");}}
    internal string WarmData {get {return Path.Combine(Root,@"cache\preload-data");}}
    internal bool CanPreload {
        get {
            try {
                string dir=Path.Combine(Root,@"cache\pipelines");
                return new FileInfo(Path.Combine(dir,"created-pipelines.bin")).Length>8 &&
                    new FileInfo(Path.Combine(dir,"created-shaders.bin")).Length>8;
            }catch(IOException){}catch(UnauthorizedAccessException){}
            return false;
        }
    }
    // A close request also exits cleanly. The success marker from *this*
    // launch, not its exit code alone, tells us the writer really drained.
    internal string PreloadStatus(int code,bool cancelled) {
        bool repair;
        return PreloadStatus(code,cancelled,true,out repair);
    }
    internal string PreloadStatus(int code,bool cancelled,bool blockRepair,out bool repair) {
        repair=false;
        if(code!=0)return "Ошибка прогрева · код "+code;
        try {
            using(var stream=File.Open(WarmLog,FileMode.Open,FileAccess.Read,FileShare.ReadWrite)){
                stream.Position=Math.Max(0,stream.Length-65536);
                using(var reader=new StreamReader(stream,Encoding.UTF8)){
                    var text=Regex.Replace(reader.ReadToEnd(),@"\x1b\[[0-?]*[ -/]*[@-~]","");
                    var row=Regex.Match(text,@"pipelines: preload done, leaving\b[^\r\n]*\bmade=(\d+)\b[^\r\n]*\bblobs_not_written=(\d+)\b[^\r\n]*");
                    if(row.Success){
                        if(row.Groups[2].Value!="0" || row.Value.Contains("writer_ready=false"))return "Часть кэша не успела записаться";
                        if(Regex.IsMatch(row.Value,@"\bwrite_errors=[1-9]\d*\b"))return "Ошибки записи кэша · проверьте свободное место и журнал";
                        if(row.Value.Contains("local_complete=false")){
                            // Reopen the engine at most once, after it has published a checked
                            // index. A capacity limit or an unrelated I/O failure is not repairable.
                            if(!cancelled && !blockRepair && row.Groups[1].Value!="0"){
                                var copy=Regex.Match(text,@"Samogon: local PSO copy finished\b[^\r\n]*\bmissing=(\d+)\b[^\r\n]*\brejected=(\d+)\b");
                                int missing,rejected;
                                repair=copy.Success && copy.Index<row.Index &&
                                    int.TryParse(copy.Groups[1].Value,out missing) &&
                                    int.TryParse(copy.Groups[2].Value,out rejected) &&
                                    rejected>0 && missing==rejected && rejected<=4096;
                            }
                            return "Копия на SSD неполная";
                        }
                        return row.Groups[1].Value=="0"?"Нет эффектов для прогрева":"Прогрев завершён";
                    }
                }
            }
        }catch(IOException){}catch(UnauthorizedAccessException){}
        return cancelled?"Прогрев остановлен":"Завершение прогрева не подтверждено";
    }
    internal string Report {get {return Path.Combine(Logs,"samogon-report.txt");}}
    // Pin the completed log before a new launch can rotate it. The worker never
    // opens play.log by name and cannot read a different session's samples.
    internal FileStream PinReport(){
        return new FileStream(Log,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete,65536,FileOptions.SequentialScan);
    }
    internal string BuildReport(FileStream finished) {
        string script=Path.Combine(Root,@"bin\samogon-metrics.ps1");
        string path=Path.Combine(Environment.SystemDirectory,@"WindowsPowerShell\v1.0\powershell.exe");
        var plan=Hidden(path,"-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \""+script+"\" -FromLauncher");
        plan.RedirectStandardInput=plan.RedirectStandardOutput=true;
        plan.StandardOutputEncoding=new UTF8Encoding(false,true);
        using(var metrics=Process.Start(plan)){
            var output=metrics.StandardOutput.ReadToEndAsync();
            var input=metrics.StandardInput;
            var feed=System.Threading.Tasks.Task.Run(delegate{using(input)finished.CopyTo(input.BaseStream);});
            if(!metrics.WaitForExit(30000)||metrics.ExitCode!=0||!feed.Wait(2000)||!output.Wait(2000))return null;
            var report=output.Result;
            if(report.Length>65536||!report.StartsWith("Samogon — отчёт об одном запуске",StringComparison.Ordinal))return null;
            return report;
        }
    }
    internal bool PublishReport(string text,int id,int active){
        if(id!=active||String.IsNullOrEmpty(text))return false;
        string tmp=Report+"."+Guid.NewGuid().ToString("N")+".tmp";
        using(var file=new FileStream(tmp,FileMode.CreateNew,FileAccess.Write,FileShare.None))
        using(var writer=new StreamWriter(file,new UTF8Encoding(true)))writer.Write(text);
        try {
            if(File.Exists(Report)){
                if((File.GetAttributes(Report)&FileAttributes.ReparsePoint)!=0)return false;
                File.Replace(tmp,Report,null);
            }else File.Move(tmp,Report);
            return true;
        }finally{if(File.Exists(tmp))File.Delete(tmp);}
    }
    internal const string CloseId = "SAMOGON_CLOSE_ID";
    // Loading the engine from a slow drive can take longer than the
    // launcher window. A confirmed stop stays bound to its launch token.
    // Retry from the existing UI timer, even when minimized. Never create
    // the event here: that would look like success on older engines.
    // A restart is a request from the current game. Neither an exit code
    // alone nor an event from an earlier process can start a session.
    internal sealed class RestartTicket : IDisposable {
        internal const int ExitCode=74;
        internal const string Prefix=@"Local\Samogon.Restart.";
        readonly string token;
        System.Threading.EventWaitHandle signal;
        internal RestartTicket(string id) {
            Guid guid;
            if(!Guid.TryParseExact(id,"N",out guid))throw new ArgumentException("launch ID");
            token=id;
            bool made;
            signal=new System.Threading.EventWaitHandle(false,System.Threading.EventResetMode.AutoReset,Prefix+guid.ToString("N"),out made);
            if(!made){Dispose();throw new IOException("Повторный идентификатор запуска.");}
        }
        internal bool Take(string id,int exit,bool blocked){
            try{return !blocked&&id==token&&exit==ExitCode&&signal!=null&&signal.WaitOne(0);}
            finally{Dispose();}
        }
        public void Dispose(){
            if(signal!=null){signal.Dispose();signal=null;}
        }
    }
    internal sealed class PendingStop {
        readonly string token;
        readonly double since;
        bool triedWindow;
        internal bool Delivered {get;private set;}
        internal bool Expired {get;private set;}
        double sent;
        internal PendingStop(string id,double seconds){
            Guid parsed;
            if(!Guid.TryParseExact(id,"N",out parsed))throw new ArgumentException("launch ID");
            token=id;since=seconds;
        }
        internal bool RetryAllowed(double seconds) {
            return Expired || (Delivered && seconds-sent>=20);
        }
        internal void Poll(string current,double seconds,Func<bool> window){
            if(Delivered||Expired)return;
            if(token!=current){Expired=true;return;}
            double age=seconds-since;
            bool posted=SignalClose(token);
            if(!posted && window!=null && ((!triedWindow && seconds>=6)||age>=90)){
                triedWindow=true;
                posted=window();
            }
            if(posted){Delivered=true;sent=seconds;}
            else if(age>=90)Expired=true;
        }
    }
    internal static bool SignalClose(string id) {return Signal(id,@"Local\Samogon.Close.");}
    internal static bool SignalMenu(string id) {return Signal(id,@"Local\Samogon.Menu.");}
    internal static bool SignalBindings(string id) {return Signal(id,@"Local\Samogon.Bindings.");}
    static bool Signal(string id,string prefix) {
        Guid guid;
        if(!Guid.TryParseExact(id,"N",out guid))return false;
        try {
            using(var signal=System.Threading.EventWaitHandle.OpenExisting(prefix+guid.ToString("N"),
                System.Security.AccessControl.EventWaitHandleRights.Modify))return signal.Set();
        } catch(System.Threading.WaitHandleCannotBeOpenedException){} catch(UnauthorizedAccessException){} catch(IOException){}
        return false;
    }
    internal static string PackageKey(string installation) {
        string full=Path.GetFullPath(installation).TrimEnd(Path.DirectorySeparatorChar,Path.AltDirectorySeparatorChar).ToUpperInvariant();
        using(var sha=System.Security.Cryptography.SHA256.Create()){
            string key=BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(full)),0,12).Replace("-","");
            return key;
        }
    }
    internal static string ShaderFolder(string appData,string installation) {
        return Path.Combine(appData,"Samogon","Warm",PackageKey(installation),"shaders");
    }
    // Never let the first poll of a new child consume the previous game's counters.
    internal Process Launch(ProcessStartInfo plan,bool warm) {
        Directory.CreateDirectory(Logs);
        string log=warm?WarmLog:Log;
        if(!File.Exists(log))return Process.Start(plan);
        string dir=Directory.CreateDirectory(Path.Combine(Logs,"old")).FullName;
        string stem=warm?"preload":"play";
        string old=Path.Combine(dir,stem+"-before-"+DateTime.Now.ToString("yyyyMMdd-HHmmssfff")+"-"+Guid.NewGuid().ToString("N").Substring(0,8)+".log");
        File.Move(log,old);
        try{return Process.Start(plan);}
        catch{
            if(!File.Exists(log))File.Move(old,log);
            throw;
        }
    }
    internal ProcessStartInfo PreloadPlan() {
        var ps=Plan();
        var e=ps.EnvironmentVariables;
        e["LARP_PRELOAD"]="1";
        e["LARP_DATA_DIR"]=WarmData;
        e["SAMOGON_PLAYLOG"]=WarmLog;
        return ps;
    }
    internal ProcessStartInfo Plan() {
        // The command is constant apart from an enumerated budget. Paths only
        // travel in environment variables, quoted and with delayed expansion off.
        string budget=Pick[5]==0?"":" --stream-budget "+new[]{"","1800","2200","1400","1600","2000","2400"}[Pick[5]];
        string command="\"%SAMOGON_AURA%\" run \"%SAMOGON_GAME%\" --execute --console series-s"+budget+
            " -- -skipToIIS > \"%SAMOGON_PLAYLOG%\" 2>&1";
        var ps=Hidden(Path.Combine(Environment.SystemDirectory,"cmd.exe"),"/d /v:off /s /c \""+command+"\"");
        var e=ps.EnvironmentVariables;
        // The dashboard consumes INFO lines even if a parent shell uses RUST_LOG=warn.
        e["LARP_LOG"]="info";
        e[CloseId]=Guid.NewGuid().ToString("N");
        e["SAMOGON_AURA"]=Engine;e["SAMOGON_GAME"]=Game;e["SAMOGON_PLAYLOG"]=Log;
        e["LARP_CACHE_DIR"]=Path.Combine(Root,"cache");e["LARP_DATA_DIR"]=Path.Combine(Root,"data");
        e["LARP_CHANCESCALE_PATH"]=Path.Combine(Root,@"bin\chancescale");
        e["LARP_UPSCALER"]="chancescale";e["LARP_UPSCALER_SCALE"]=RenderScale;
        e["LARP_RESOLUTION"]=LowPost?"720p":"1080p";e["LARP_DISPLAY_MODE"]="borderless";
        // The game clock only accepts 30, 40 or 60. Apply the lower caps to
        // real frames in AURA, before any extra presents from the generator.
        bool paced=!Reserve && Pick[6]>=3;
        e["LARP_FRAME_RATE"]=Reserve||paced?"30":new[]{"30","40","60"}[Pick[6]];
        if(paced)e["LARP_PACE_FPS"]=new[]{"15","18","20","24","25"}[Pick[6]-3];
        e["LARP_FRAME_GENERATION"]=new[]{"off","2x","3x","2x","3x"}[Pick[1]];
        // Explicit generator also overrides the package's saved XeSS choice.
        // Turning generation on later in F10 should start with the pair
        // interpolator. Keep MVFG as its own explicit selection.
        e["LARP_FRAME_GENERATOR"]=Pick[1]<=2?"chanceframe":"mvfg";
        e["LARP_TEXTURE_DETAIL"]=Pick[4].ToString();
        if(Pick[3]!=2)e["LARP_MOTION_BLUR"]=Pick[3]==0?"off":"low";
        e["LARP_PERF_OVERLAY"]=new[]{"off","mini","medium"}[Pick[7]];
        if(Detailed)e["LARP_GPU_PROFILE"]="1";
        if(Stripes)e["LARP_SDR_STRIPES"]="1";
        if(Pick[4]>0)e["LARP_KEPT_MIPS_MB"]=Pick[4]==2?"64":"128";
        e["LARP_ALLOW_NO_RT"]="1";
        if(Pick[2]==2){e["LARP_SHADER_REPLACE"]="0";e["LARP_RDNA1_AMBIENT"]="0";}
        else {
            e["LARP_SHADER_REPLACE"]=Path.Combine(Root,@"bin\shader-replace-softrt");
            e["LARP_SOFT_RT"]="1";e["LARP_SOFT_RT_MISS"]="1";
            e["LARP_RDNA1_AMBIENT"]=Pick[2]==0?"constant:0.09":"0.85";
            if(Pick[2]==1){e["LARP_RDNA1_AMBIENT_REFLECT"]="1.0";e["LARP_RDNA1_AMBIENT_SHADE"]="0.85,0.35";}
        }
        foreach(var k in new[]{"DS_TRIGGERS","AUDIO_DECODE_THREAD","SSE4A_PATCH","CLZERO_PATCH","CLZERO_PTR_LOOP","MWAITX_PATCH",
            "KEEP_DRAWN_PIPELINES","KEEP_WORLD_LOAD","WARM_MANIFEST"})e["LARP_"+k]="1";
        int threads=Math.Max(2,Environment.ProcessorCount);
        if(Reserve) {
            e["LARP_PACE_FPS"]="desktop";e["LARP_PRELOAD_THREADS"]=Math.Min(4,Math.Max(1,threads/3)).ToString();e["LARP_DSTORAGE_WORKERS"]=Math.Min(3,Math.Max(1,threads/4)).ToString();
        } else {
            // Let AURA use its memory-aware menu/in-game worker counts.
            // Manual overrides in Tune.Apply take precedence in either profile.
            e["LARP_DSTORAGE_WORKERS"]=Math.Min(6,Math.Max(2,threads/2)).ToString();
            e["LARP_FRAME_THREAD_PRIORITY"]="1";e["LARP_WAIT_SPIN_US"]="50";
        }
        Tune.Apply(e);
        if(LowPost && Pick[0]==1)e["SAMOGON_CUBIC"]="1";
        bool playCopy=e["SAMOGON_SHADER_CACHE"]=="full";
        if(playCopy || e["SAMOGON_SHADER_CACHE"]=="local"){
            try {
                string app=Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                if(Path.IsPathRooted(app)) {
                    var drive=new DriveInfo(Path.GetPathRoot(app));
                    if(drive.DriveType==DriveType.Fixed && drive.AvailableFreeSpace>=8L*1024*1024*1024) {
                        e["SAMOGON_SHADER_DIR"]=ShaderFolder(app,Root);
                        if(playCopy)e["SAMOGON_PSO_STORE"]="local";
                    }
                }
            } catch(IOException){} catch(UnauthorizedAccessException){} catch(ArgumentException){}
        }
        return ps;
    }
    internal ProcessStartInfo Hidden(string exe,string args) {
        var p=new ProcessStartInfo(exe,args){UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=Root};
        var e=p.EnvironmentVariables;
        foreach(string k in e.Keys.Cast<string>().ToArray())
            if(k.StartsWith("LARP_",StringComparison.OrdinalIgnoreCase)||k.StartsWith("SAMOGON_",StringComparison.OrdinalIgnoreCase)
                ||k.Equals("GH_TOKEN",StringComparison.OrdinalIgnoreCase)||k.Equals("GITHUB_TOKEN",StringComparison.OrdinalIgnoreCase))e.Remove(k);
        return p;
    }
    internal bool IsGameChild(int shellId,int parentId,DateTime shellStart,DateTime childStart,DateTime beforeQuery,string image) {
        return shellId==parentId && childStart>=shellStart && childStart<=beforeQuery &&
            string.Equals(image,Engine,StringComparison.OrdinalIgnoreCase);
    }
    internal bool Running() {
        foreach (Process p in Process.GetProcessesByName("aura")) {
            using(p) {try {
                if(p.MainModule.FileName.StartsWith(Root+Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase))return true;
            }catch {if(!p.HasExited)return true;}}
        }
        return false;
    }
    static void CheckDir(string src) {
        if((File.GetAttributes(src)&FileAttributes.ReparsePoint)!=0)throw new IOException("Ссылка в папке профиля. Резервное копирование остановлено.");
    }
    // Rust creates storage before the game writes anything. Empty directories
    // alone are not backup data. Never follow a junction to find a file.
    internal static bool HasFiles(string dir) {
        if(!Directory.Exists(dir))return false;
        CheckDir(dir);
        return Directory.EnumerateFiles(dir).Any() || Directory.EnumerateDirectories(dir).Any(HasFiles);
    }
    static void CopyTree(string src,string dest) {
        CheckDir(src);Directory.CreateDirectory(dest);
        foreach (var f in Directory.GetFiles(src)) {
            CheckDir(f);
            File.Copy(f,Path.Combine(dest,Path.GetFileName(f)));
        }
        foreach(var d in Directory.GetDirectories(src))CopyTree(d,Path.Combine(dest,Path.GetFileName(d)));
    }
    internal string Backup() {
        if(Running())throw new IOException("Сначала закройте игру.");
        string data=Data;
        string[] entries={"saves","storage"};
        if(Directory.Exists(data))CheckDir(data);
        if(!entries.Any(n=>HasFiles(Path.Combine(data,n))))throw new IOException("Пока нет данных для копирования.");
        Directory.CreateDirectory(Copies);CheckDir(Copies);
        string target=Path.Combine(Copies,DateTime.Now.ToString("yyyy-MM-dd_HH-mm-ss-fff"));
        string tmp=target+".partial";
        if(Directory.Exists(tmp)||Directory.Exists(target))throw new IOException("Такая копия уже есть.");
        foreach(var name in entries) {
            string src=Path.Combine(data,name);
            if(Directory.Exists(src))CopyTree(src,Path.Combine(tmp,name));
        }
        Directory.Move(tmp,target);
        return target;
    }
    internal string CacheCount() {
        string p=Path.Combine(Root,@"cache\pipelines\drawn-pipelines.txt");
        if(!File.Exists(p))return "Список эффектов появится после игры.";
        int n=File.ReadLines(p).Where(l=>Regex.IsMatch(l,"^[a-fA-F0-9]{32}$")).Distinct().Count();
        return String.Format("Ранее использовано объектов рендера — {0:N0}.",n);
    }
}
}
