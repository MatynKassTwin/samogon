// Compile with Session.cs, csc /codepage:65001 /platform:x64 /main:Samogon.SessionTests
using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
namespace Samogon {
internal static class SessionTests {
    static int checks;
    static void Check(bool ok,string label) { checks++; if(!ok)throw new Exception(label); }
    static readonly string[] keys={"LARP_UPSCALER_SCALE","LARP_FRAME_GENERATOR","LARP_FRAME_GENERATION","LARP_DATA_DIR","LARP_CACHE_DIR","LARP_FRAME_RATE","LARP_GPU_PROFILE","LARP_TEXTURE_DETAIL"};
    static int Probe(string[] args) {
        if(Environment.GetEnvironmentVariable("SAMOGON_TEST_RESTART")=="yes"){
            string id=Environment.GetEnvironmentVariable(Session.CloseId);
            using(var signal=System.Threading.EventWaitHandle.OpenExisting(Session.RestartTicket.Prefix+id))
                return signal.Set()?Session.RestartTicket.ExitCode:1;
        }
        string[] lines = new[]{"Тест запуска ОК", Directory.GetCurrentDirectory()}
            .Concat(args).Concat(keys.Select(k=>k+"="+Environment.GetEnvironmentVariable(k))).ToArray();
        var bytes = new UTF8Encoding(false).GetBytes(string.Join("\r\n",lines)+"\r\n");
        using(var stdout=Console.OpenStandardOutput()) stdout.Write(bytes,0,bytes.Length);
        using(var stderr=Console.OpenStandardError()) stderr.Write(new byte[]{79,75,13,10},0,4);
        return 0;
    }
    static void Launch(Session s) {
        var ps=s.Plan();
        Check(!ps.UseShellExecute && ps.CreateNoWindow && ps.WorkingDirectory==s.Root,"hidden");
        string[] expected = new[]{"Тест запуска ОК",s.Root,"run",s.Game,"--execute","--console","series-s"}
            .Concat(s.Pick[5]==0 ? new string[0] : new[]{"--stream-budget",new[]{"","1800","2200","1400","1600","2000","2400"}[s.Pick[5]]})
            .Concat(new[]{"--","-skipToIIS"}).Concat(keys.Select(k=>k+"="+ps.EnvironmentVariables[k])).Concat(new[]{"OK"}).ToArray();
        using(var p=Process.Start(ps)){
            Check(p.WaitForExit(8000),"cmd timeout");
            Check(p.ExitCode==0,"cmd exit");
        }
        Check(File.Exists(s.Log),"log missing");
        string[] actual=File.ReadAllLines(s.Log,new UTF8Encoding(false,true));
        Check(expected.Length==actual.Length,"log length");
        for(int i=0;i<actual.Length;i++)Check(actual[i]==expected[i],"log line "+i);
    }
    static void Restart(Session s) {
        string last=null;
        foreach(var mode in new[]{"ok","wrong-token","stopping","failure","no-signal"}){
            var plan=s.Plan();
            string id=plan.EnvironmentVariables[Session.CloseId];
            Check(id!=last,"new token");
            using(var request=new Session.RestartTicket(id)){
                if(mode!="no-signal"){
                    plan.EnvironmentVariables["SAMOGON_TEST_RESTART"]="yes";
                    using(var p=s.Launch(plan,false)){
                        Check(p.WaitForExit(8000)&&p.ExitCode==74,"restart propagated by the shell");
                    }
                }
                bool accept=request.Take(mode=="wrong-token"?last:id,mode=="failure"?0:74,mode=="stopping");
                Check(accept==(mode=="ok"),"restart validation "+mode);
                Check(!request.Take(id,74,false),"consumed exactly once");
            }
            last=id;
        }
        Console.WriteLine("PASS launch-scoped restart, cancellation and synthetic exit code through cmd");
    }
    static void PinnedSession(Session s,string script) {
        File.Copy(script,Path.Combine(s.Root,@"bin\samogon-metrics.ps1"));
        string heavy=new string('x',262144)+"\n"+"23.4 fps, 42.7 ms/frame, 2601 draws/frame\n";
        File.WriteAllText(s.Log,heavy,Encoding.UTF8);
        using(var stream=s.PinReport()){
            using(var p=s.Launch(s.Plan(),false))Check(p.WaitForExit(8000)&&p.ExitCode==0,"launch with pending report");
            Check(!File.ReadAllText(s.Log).Contains("23.4 fps"),"new game owns play.log");
            string old=s.BuildReport(stream);
            Check(old!=null&&old.Contains("Медиана базового FPS — 23,4."),"earlier report still sees its own samples");
            Check(!s.PublishReport(old,18,19),"do not publish after relaunch");
            Check(s.PublishReport(old,18,18)&&File.ReadAllText(s.Report)==old,"new file");
            Check(s.PublishReport(old+"updated",19,19)&&!s.PublishReport(old,18,19)&&File.ReadAllText(s.Report)==old+"updated","atomic report winner");
        }
        Console.WriteLine("PASS launch while reading an archived log, redirected PowerShell and report generations");
    }
    static void Preload(Session s) {
        Check(!s.CanPreload,"no prior list");
        var dir=Path.Combine(s.Root,@"cache\pipelines");
        Directory.CreateDirectory(dir);
        File.WriteAllBytes(Path.Combine(dir,"created-pipelines.bin"),new byte[32]);
        Check(!s.CanPreload,"need shaders");
        File.WriteAllBytes(Path.Combine(dir,"created-shaders.bin"),new byte[8]);
        Check(!s.CanPreload,"empty shader list");
        File.WriteAllBytes(Path.Combine(dir,"created-shaders.bin"),new byte[32]);
        Check(s.CanPreload,"both lists");
        var plan=s.PreloadPlan();
        var a=plan.EnvironmentVariables;
        var b=s.Plan().EnvironmentVariables;
        Check(a["LARP_PRELOAD"]=="1"&&b["LARP_PRELOAD"]==null,"preload isolated");
        Check(a["LARP_CACHE_DIR"]==b["LARP_CACHE_DIR"]&&a["LARP_DATA_DIR"]==s.WarmData&&
            !s.WarmData.StartsWith(b["LARP_DATA_DIR"]),"preload leaves saves alone");
        Check(a[Session.CloseId]!=b[Session.CloseId]&&a["SAMOGON_PLAYLOG"]==s.WarmLog&&
            b["SAMOGON_PLAYLOG"]==s.Log&&s.WarmLog!=s.Log,"preload log and cancel token");
        var old=File.ReadAllBytes(s.Log);
        File.WriteAllText(s.WarmLog,"older warmup");
        var bad=s.Hidden(Path.Combine(s.Root,"missing-command.exe"),"");
        try {s.Launch(bad,false);Check(false,"invalid command");}
        catch(System.ComponentModel.Win32Exception){}
        Check(File.ReadAllBytes(s.Log).SequenceEqual(old),"restore on launch failure");
        using(var p=s.Launch(plan,true))Check(p.WaitForExit(8000)&&p.ExitCode==0,"preload command");
        string archived=Path.Combine(s.Logs,"old");
        Check(Directory.GetFiles(archived,"preload-before-*.log").Any(x=>File.ReadAllText(x)=="older warmup"),"separate warmup archive");
        using(var p=s.Launch(s.Plan(),false))Check(p.WaitForExit(8000)&&p.ExitCode==0,"normal launch");
        Check(Directory.GetFiles(archived,"play-before-*.log").Any(x=>File.ReadAllBytes(x).SequenceEqual(old)),"game log archived");
        File.WriteAllBytes(s.Log,old);
        Check(File.ReadAllLines(s.WarmLog).Contains("LARP_DATA_DIR="+s.WarmData)&&
            File.ReadAllBytes(s.Log).SequenceEqual(old),"previous launch log untouched");
        Check(s.PreloadStatus(0,false).Contains("не подтверждено"),"ordinary exit is not success");
        Check(s.PreloadStatus(0,true).Contains("остановлен"),"receive cancellation");
        const string end=" INFO pipelines: preload done, leaving \u001b[1mmade\u001b[0m=222 blobs_not_written=";
        File.WriteAllText(s.WarmLog,new string('X',128000)+end+"0\r\n");
        Check(s.PreloadStatus(0,false)=="Прогрев завершён","checked tail");
        Check(s.PreloadStatus(2,false).Contains("код 2"),"preload failure");
        File.WriteAllText(s.WarmLog,end+"0 local_complete=true writer_ready=true write_errors=0\r\n");
        Check(s.PreloadStatus(0,false)=="Прогрев завершён","writer barrier checked");
        File.WriteAllText(s.WarmLog,end+"0 local_complete=false writer_ready=false write_errors=0\r\n");
        Check(s.PreloadStatus(0,false).Contains("не успела"),"do not claim a partial archive");
        File.WriteAllText(s.WarmLog,end+"0 local_complete=true writer_ready=true write_errors=12\r\n");
        Check(s.PreloadStatus(0,false).Contains("Ошибки записи"),"write errors are not success");
        File.WriteAllText(s.WarmLog,end+"0 local_complete=false\r\n");
        Check(s.PreloadStatus(0,false).Contains("неполная"),"partial local copy");
        bool repair;
        s.PreloadStatus(0,false,false,out repair);Check(!repair,"old logs do not request repair");
        const string hole="Samogon: local PSO copy finished entries=76221 reused=0 written_shards=256 missing=253 rejected=253 mib=2697 ms=760988\r\n";
        const string partial=hole+end+"0 local_complete=false\r\n";
        File.WriteAllText(s.WarmLog,partial);
        s.PreloadStatus(0,false,false,out repair);Check(repair,"validated index has holes");
        s.PreloadStatus(0,true,false,out repair);Check(!repair,"never restart after stop");
        s.PreloadStatus(0,false,true,out repair);Check(!repair,"never repair twice");
        s.PreloadStatus(2,false,false,out repair);Check(!repair,"skip on failure");
        foreach(var skip in new[]{
            partial.Replace("253","0"),partial.Replace("253","4097"),partial.Replace("rejected=253","rejected=252"),
            partial.Replace("local_complete=false","local_complete=true"),partial.Replace("blobs_not_written=0","blobs_not_written=3"),
            end+"0 local_complete=false\r\n"+hole}){
            File.WriteAllText(s.WarmLog,skip);
            s.PreloadStatus(0,false,false,out repair);Check(!repair,"no repair for capacity or invalid counters");
        }
        var live=new LiveProgress();
        live.Feed("Samogon: local PSO scan scanned=1 total=250 entries=3\n",0);
        Check(!live.Scanning,"reject unexpected total");
        live.Feed("Samogon: local PSO scan scanned=64 total=256 entr",1);
        Check(!live.Scanning,"partial scan");
        live.Feed("ies=720\n",1);
        Check(live.Scanning && live.Fraction==0.25 && live.Stats(1)[5]=="720" && live.Title=="Проверка кэша","source scan");
        live.Feed("Samogon: local PSO scan scanned=9 total=256 entries=3\n",1);
        live.Feed("Samogon: local PSO scan scanned=120 total=256 entries=999999\n",1);
        Check(live.Fraction==0.25,"reject stale or impossible scan progress");
        live.Feed("Samogon: local PSO index ready entries=4 recheck=0\n",2);
        live.Feed("Samogon: local PSO scan scanned=100 total=256 entries=2200\n",3);
        Check(!live.Scanning && live.Fraction<0,"index ready ends scan");
        live=new LiveProgress();
        live.Feed("Samogon: local PSO scan scanned=255 total=256 entries=2540\n",1);
        live.Feed("Samogon: local PSO scan scanned=256 total=256 entries=2541\n",2);
        Check(!live.Scanning && live.Fraction<0,"source complete returns to warmup");
        live.Feed("Samogon: PSO writer pending=9 total=8 failed=0\n",0);
        Check(!live.Writing,"invalid queue");
        live.Feed("Samogon: PSO writer pending=2 total=8 fai",0);
        Check(!live.Writing,"incomplete writer status");
        live.Feed("led=0\n",1);
        Check(live.Writing && live.Fraction==.75 && live.Stats(1)[1]=="2","writer progress");
        live.Feed("Samogon: PSO writer pending=0 total=8 failed=0\n",2);
        Check(live.SavingIndex && live.Fraction<0,"empty queue still waits for archive");
        live.Feed("Samogon: PSO writer pending=0 total=8 failed=2\n",3);
        Check(live.Stats(3)[5]=="2" && live.Fraction<0,"writer failure not 100 percent");
        live.Feed("Samogon: local PSO copy shards=0 total=256\n",0);
        Check(live.Fraction==0&&!live.Writing,"starting copy");
        live.Feed("Samogon: local PSO copy shards=64 total=256 mib=544 entries=14015\n",0);
        Check(live.Fraction==0.25 && live.Stats(0)[5]=="544","copy size");
        live.Feed("Samogon: local PSO copy shards=76 total=0 mib=1\n",0);
        Check(live.Blocks==64 && live.TotalBlocks==256 && live.LocalMiB==544,"reject bad progress");
        live.Feed("Samogon: local PSO copy shards=256 total=256 mib=2231 entries=76275\n",0);
        Check(live.Fraction==1,"done copy");
        File.WriteAllText(s.WarmLog,end+"12");
        Check(s.PreloadStatus(0,false).Contains("не успела"),"incomplete writer");
        File.WriteAllText(s.WarmLog,end.Replace("222","0")+"0");
        Check(s.PreloadStatus(0,false).Contains("Нет эффектов"),"no work");
    }
    static void HistoryChecks(Session s){
        const string shot="host: 23.8 fps, 42.0 ms/frame (copies), 4000 draws/frame (0 being made), the card about 98% busy\n";
        const string menu="host: 30.0 fps, 33.3 ms/frame (copies), 14 draws/frame (0 being made)\n";
        const string present="host: ChanceFrame: 47.6 Present calls/s, 23.8 title frames/s (all results)\n";
        const string mem="Samogon memory: card_mib=3840 stream_mib=506 textures_mib=714 geometry_mib=440 copies_mib=652 bind_mib=75 ray_mib=0 alias_mib=466 framegen_mib=58 fed_mib=174 free_card=743 free_stream=357 kept_mips=57 copies_pc_mib=11\n";
        const string windows="host:   card memory, the system's count: the card's own in use 4684 MB of a budget of 5006 MB\n";
        const string wait="Samogon PSO: reads=2 wait_ms=24.17 local=18\n";
        var p=new LiveProgress();
        var h=p.History;
        p.Feed(menu+mem+wait,1);
        Check(h.Count==0,"menu doesn't create history");
        var checks=new LiveProgress();
        checks.Feed(shot+shot+shot,2);
        var probe=checks.History;
        Check(probe.Inspect().Reason==SessionHistory.Signal.Graphics,"high gpu at low base rates");
        probe.Latest.Used=4600;probe.Latest.Budget=4400;
        var vm=probe.Inspect();
        Check(vm.Reason==SessionHistory.Signal.OverBudget&&vm.Excess==200&&vm.Over==1,"measured VRAM excess");
        probe.Latest.Budget=-1;probe.Latest.Blocked=32;
        Check(probe.Inspect().Reason==SessionHistory.Signal.Graphics,"wait only is not a long frame");
        probe.Latest.Longest=870;
        Check(probe.Inspect().Reason==SessionHistory.Signal.Pipeline&&probe.Inspect().WithWait==1,"simultaneous delay");
        probe.Latest.Blocked=-1;
        Check(probe.Inspect().Reason==SessionHistory.Signal.Spike,"stall with unknown cause");
        checks.Feed(menu+shot,6);
        Check(probe.Inspect().Reason==SessionHistory.Signal.Early&&probe.Inspect().Count==1,"new section discards prior stalls");
        checks.Feed(shot+shot,9);
        for(int i=probe.Count-3;i<probe.Count;i++)probe[i].Rate=24;
        Check(probe.Inspect().Reason==SessionHistory.Signal.RateOnly,"no timing is not proof of smoothness");
        for(int i=probe.Count-3;i<probe.Count;i++)probe[i].Longest=66;
        Check(probe.Inspect().Reason==SessionHistory.Signal.Steady,"all intervals timed");
        probe.Latest.Slow=1;
        Check(probe.Inspect().Reason!=SessionHistory.Signal.Steady,"slow count also vetoes");
        probe.Latest.Rate=19;
        Check(probe.Inspect().Reason==SessionHistory.Signal.Low,"occasional dip is not sustained pressure");
        p.Feed(shot+windows+present+mem.Substring(0,27),2);
        var a=h.Latest;
        Check(h.Count==1 && a.Pools==null && a.Rate==23.8 && a.Busy==98 && a.Used==4684 && a.Budget==5006,"confirmed native sample");
        p.Feed(mem.Substring(27)+wait,3);
        Check(a.Pools.SequenceEqual(new[]{506,714,440,652,743,785}) && a.Engine==a.Pools.Sum(),"no overlap in engine memory");
        Check(a.Kept==57 && a.Generation==58 && a.Blocked<0,"subsets and first counter");
        p.Feed(shot+wait.Replace("24.17","32.57"),7);
        Check(Math.Abs(h.Latest.Blocked-8.4)<.001 && h.Latest.Budget<0 && h.Latest.Pools==null,"no carryover and process delta");
        p.Feed(menu+mem+wait+shot+wait.Replace("24.17","44.0"),12);
        Check(h.Count==3 && h.Latest.Gap && h.Latest.Blocked<0,"no bridge across menu");
        p.Feed(mem.Replace("3840","480"),12);
        Check(h.Latest.Pools==null,"bad total");
        p.Feed(mem,18);
        Check(h.Latest.Pools==null,"stale pools");
        p.Feed(shot+mem.Replace("=57 ","=7000 ").Replace("=58 ","=9900 ")+wait,22);
        Check(h.Latest.Kept<0 && h.Latest.Generation<0 && h.Latest.Blocked<0,"counter reset and invalid subset");
        p.Feed(shot+shot+wait.Replace("24.17","62.00"),28);
        Check(h.Latest.Blocked<0,"missing wait sample");
        p.Feed("render phases are built\n"+shot.Replace("4000","980")+windows+present+mem,30);
        Check(h.Latest.Used==4684 && h.Latest.Engine==3840 && h.Count==7,"light scene catches up");
        for(int i=1;i<=53;i++)p.Feed(shot.Replace("23.8",i.ToString()),30+i);
        Check(h.Count==SessionHistory.Limit && h[0].Rate==6 && h.Latest.Rate==53,"bounded graph");
        string path=Path.Combine(s.Root,"stats.log");
        File.WriteAllText(path,menu+shot+mem+wait+shot.Replace("23.8","23.9")+mem+"title: ending (suspended)\n"+shot,Encoding.UTF8);
        var past=SessionHistory.Recent(path);
        Check(past.Count==2 && past.Latest.Rate==23.9 && past.Latest.Engine==3840,"reading after exit");
        p=new LiveProgress();p.Read(path,1);
        File.WriteAllText(path,shot);
        p.Read(path,2);
        Check(p.History.Count==1 && p.History.Latest.Pools==null,"history reset on log rotation");
        File.WriteAllText(path,new string('X',(4<<20)+270)+"\n"+shot+mem);
        past=SessionHistory.Recent(path);
        Check(past.Count==1 && past.Latest.Engine==3840,"skip incomplete line of a long tail");
        File.Delete(path);
        Console.WriteLine("PASS bounded FPS and VRAM history, counter deltas, rollover and replay");
    }
    static void CardProfile(Session s){
        var test=new Session(s.Root);
        test.Game=s.Game;
        test.Preset(2);test.Detailed=true;test.Stripes=true;test.Effects=false;
        test.Tune.Read("opt.SAMOGON_HEAPS","balanced");
        test.Tune.Read("opt.MOUSE_SENS","1");
        var before=test.Pick.ToArray();
        var advanced=test.Tune.Pick.ToArray();
        test.Preset(Session.GTX);
        var env=test.Plan().EnvironmentVariables;
        Check(test.Matching==Session.GTX&&test.CanUndo&&test.Stripes&&!test.Effects&&!test.Detailed&&!test.Reserve,"GTX mode");
        Check(test.LowPost && env["SAMOGON_HEAPS"]=="compact"&&env["SAMOGON_STABILITY"]=="clean"&&
            env["SAMOGON_SHADER_CACHE"]=="full"&&env["SAMOGON_FADES"]=="defer"&&env["LARP_KEPT_MIPS_MB"]=="64","advanced profile");
        test.Preset(Session.GTX);test.Save();
        var load=new Session(s.Root);load.Load();
        Check(load.Matching==Session.GTX&&load.CanUndo,"recover previous options after restart");
        File.WriteAllLines(test.Config,File.ReadAllLines(test.Config).Where(l=>!l.StartsWith("before.mode=")),Encoding.UTF8);
        var trial=new Session(s.Root);trial.Load();
        Check(trial.Matching==Session.GTX&&trial.CanUndo,"old snapshot without mode");
        trial.Preset(Session.Turbo);trial.Save();
        trial=new Session(s.Root);trial.Load();
        env=trial.Plan().EnvironmentVariables;
        Check(trial.Matching==Session.Turbo&&trial.CanUndo&&!trial.Detailed&&!trial.Reserve&&
            trial.Stripes&&!trial.Effects&&env["LARP_UPSCALER_SCALE"]=="0.625"&&env["SAMOGON_AO"]=="off"&&
            env["LARP_RESOLUTION"]=="720p"&&env["SAMOGON_COMPOSITE"]=="hd"&&env["LARP_FRAME_GENERATION"]=="off","native tuning");
        Check((env["SAMOGON_PSO_STORE"]=="local")==!string.IsNullOrEmpty(env["SAMOGON_SHADER_DIR"]),"consistent local PSO switch");
        trial.Preset(0);
        Check(trial.Tune.Pick.SequenceEqual(advanced),"exit native preset after restart");
        trial.UndoVideo();
        Check(trial.Pick.SequenceEqual(before)&&trial.Tune.Pick.SequenceEqual(advanced)&&trial.Detailed&&trial.Reserve,"shared undo across both");
        trial.Preset(Session.Turbo);trial.Preset(Session.GTX);
        Check(trial.Matching==Session.GTX&&trial.Plan().EnvironmentVariables["SAMOGON_AO"]=="half","restore half AO");
        trial.Tune.Read("opt.SAMOGON_AO","full");
        trial.Preset(1);
        Check(trial.Plan().EnvironmentVariables["SAMOGON_AO"]=="full","custom AO preserved");
        trial.UndoVideo();trial.Preset(Session.Turbo);trial.Save();
        File.AppendAllText(trial.Config,"before.mode=broken\r\n",Encoding.UTF8);
        trial=new Session(s.Root);trial.Load();
        Check(trial.Matching==Session.Turbo&&!trial.CanUndo,"bad mode ignored");
        load.Tune.Read("opt.SAMOGON_HEAPS","classic");
        Check(load.Matching==-1,"manual change to card mode");
        load.Tune.Read("opt.LANGUAGE","en");load.Preset(1);
        Check(load.Plan().EnvironmentVariables["SAMOGON_HEAPS"]=="classic"&&
            load.Plan().EnvironmentVariables["SAMOGON_SHADER_CACHE"]=="package","don't overwrite manual changes on exit");
        load.Tune.Read("opt.SAMOGON_HEAPS","compact");
        load.Preset(0);
        Check(load.Plan().EnvironmentVariables["SAMOGON_HEAPS"]=="compact","overlay lifted once");
        load.Save();load=new Session(s.Root);load.Load();load.UndoVideo();
        int language=Array.FindIndex(Tuning.All,d=>d.Key=="LANGUAGE");
        advanced[language]=Array.IndexOf(Tuning.All[language].Values,"en");
        Check(load.Pick.SequenceEqual(before)&&load.Tune.Pick.SequenceEqual(advanced)&&load.Reserve&&
            load.Detailed&&!load.CanUndo&&load.Stripes&&!load.Effects,"restore only video");
        load.Save();
        Check(!File.ReadAllLines(load.Config).Any(line=>line.StartsWith("before.")),"drop saved snapshot after undo");
        load.Preset(Session.GTX);
        load.Preset(0);
        load.Tune.Read("opt.SAMOGON_HEAPS","classic");
        load.Preset(Session.GTX);
        load.Preset(Session.GTX);
        load.UndoVideo();
        Check(load.Matching==0 && load.Plan().EnvironmentVariables["SAMOGON_HEAPS"]=="classic","restore most recent profile before re-entering");
        test.Save();
        File.AppendAllText(test.Config,"before.opt.SAMOGON_HEAPS=invalid\r\n",Encoding.UTF8);
        load=new Session(s.Root);load.Load();Check(!load.CanUndo&&load.Matching==Session.GTX,"reject damaged snapshot");
        test.Save();
        File.WriteAllLines(test.Config,File.ReadAllLines(test.Config).Where(l=>!l.StartsWith("before.profile_v1=")),Encoding.UTF8);
        load=new Session(s.Root);load.Load();Check(!load.CanUndo,"reject incomplete snapshot");
        s.Save();
        Console.WriteLine("PASS GTX 1660, Turbo, advanced video settings, manual overrides and undo across restarts");
    }
    static void CheckOutput(Session s) {
        int post=Array.FindIndex(Tuning.All,k=>k.Key=="SAMOGON_COMPOSITE");
        int cubic=Array.FindIndex(Tuning.All,k=>k.Key=="SAMOGON_CUBIC");
        int oldSize=s.Pick[0],old=s.Tune.Pick[post],filter=s.Tune.Pick[cubic];
        for(int i=0;i<Session.Sizes.Length;i++)
        for(int p=0;p<2;p++)
        for(int c=0;c<2;c++){
            s.Pick[0]=i;s.Tune.Pick[post]=p;s.Tune.Pick[cubic]=c;
            bool hd=p==1&&(i==0||i==1||i==6);
            var e=s.Plan().EnvironmentVariables;
            Check(e["LARP_RESOLUTION"]==(hd?"720p":"1080p")&&s.LowPost==hd,"post-processing resolution");
            if(hd){
                double scale=double.Parse(e["LARP_UPSCALER_SCALE"],System.Globalization.CultureInfo.InvariantCulture);
                int w=(int)Math.Floor(1280.0*scale/16+0.5)*16;
                int h=(int)Math.Floor(720.0*scale/16+0.5)*16;
                Check(Session.Sizes[i]==w+" × "+h,"identical render grid");
                Check(e["SAMOGON_CUBIC"]==(i==1||c==1?"1":"0")&&s.Cubic==(scale>0.8||c==1),"model bounds");
            }else Check(e["LARP_UPSCALER_SCALE"]==Session.Scale[i],"normal render grid");
        }
        s.Pick[0]=oldSize;s.Tune.Pick[post]=old;s.Tune.Pick[cubic]=filter;
    }
    static void Matrix(Session s) {
        string shaders=Session.ShaderFolder(s.Root, s.Root);
        Check(shaders==Session.ShaderFolder(s.Root,s.Root.ToLowerInvariant()+Path.DirectorySeparatorChar),"shader root canonical");
        Check(shaders!=Session.ShaderFolder(s.Root,Path.Combine(s.Root,"other")),"shader roots isolated");
        Check(Path.GetFileName(shaders)=="shaders"&&shaders.StartsWith(s.Root),"shader folder");
        // dlss::render_size rounds the f32 scale on a 16-pixel grid.
        float[] scales={0.5f,0.58f,2f/3f,0.77f,0.8f,0.9f,0.42f};
        Check(Session.Options[0].Length==scales.Length,"scale option count");
        for(int i=0;i<scales.Length;i++){
            int w=(int)Math.Floor(1920.0*scales[i]/16+0.5)*16;
            int h=(int)Math.Floor(1080.0*scales[i]/16+0.5)*16;
            Check(Session.Sizes[i]==w+" × "+h && Session.Height[i]==h.ToString(),"dimensions "+i);
        }
        int[][] presets={new[]{2,1,0,0,1,0,0,1},new[]{4,2,0,0,1,0,0,1},new[]{1,1,0,0,2,4,0,1}};
        for(int i=0;i<3;i++){
            s.Preset(i);
            Check(s.Matching==i && s.Pick.SequenceEqual(presets[i]) && s.Reserve==(i==2) && !s.Detailed,"preset "+i);
            Check(s.Problem()==null,"valid profile");
            Launch(s);
        }
        for(int a=0;a<scales.Length;a++)for(int b=0;b<5;b++)for(int c=0;c<3;c++)for(int d=0;d<2;d++){
            s.Pick=new[]{a,b,c,a%3,b%3,c,(b+c)%3,(a+c)%3};
            s.Reserve=d==1; s.Detailed=(a+d)%2==1;s.Stripes=(b+c)%2==0;
            var ps=s.Plan(); var e=ps.EnvironmentVariables;
            Check(e["LARP_UPSCALER"]=="chancescale" && e["LARP_RESOLUTION"]=="1080p","upscale");
            Check(e["LARP_UPSCALER_SCALE"]==new[]{"0.5","0.58","quality","0.77","0.8","0.9","0.42"}[a],"scale");
            Check(e["LARP_FRAME_GENERATOR"]==(b<=2?"chanceframe":"mvfg"),"generator");
            Check(e["LARP_FRAME_GENERATION"]==new[]{"off","2x","3x","2x","3x"}[b],"factor");
            Check(e["LARP_FRAME_RATE"]==(s.Reserve?"30":new[]{"30","40","60"}[(b+c)%3]),"fps");
            Check(e["LARP_SDR_STRIPES"]==(s.Stripes?"1":null),"stripes");
            Check(e["SAMOGON_MENU"]=="1","menu");
            Check(e["SAMOGON_SHADER_DIR"]==null && e["SAMOGON_PSO_STORE"]==null,"no secondary shader files without opt-in");
            Check(e["LARP_LOG"]=="info","launcher logs frame metrics independently of the parent");
            Check(e["LARP_KEPT_MIPS_MB"]==new[]{null,"128","64"}[b%3],"mips");
            Check(e["LARP_TEXTURE_DETAIL"]==(b%3).ToString(),"texture");
            Check(e["LARP_MOTION_BLUR"]==new[]{"off","low",null}[a%3],"blur");
            Check(e["LARP_PERF_OVERLAY"]==new[]{"off","mini","medium"}[(a+c)%3],"overlay");
            Check(e["LARP_SHADER_REPLACE"]==(c==2?"0":Path.Combine(s.Root,@"bin\shader-replace-softrt")),"lighting");
            Check(e["LARP_SOFT_RT"]==(c==2?null:"1") && e["LARP_SOFT_RT_MISS"]==(c==2?null:"1"),"soft RT");
            Check(e["LARP_RDNA1_AMBIENT"]==new[]{"constant:0.09","0.85","0"}[c],"ambient");
            Check(e["LARP_GPU_PROFILE"]==(s.Detailed?"1":null),"profile");
            int threads=Math.Max(2,Environment.ProcessorCount);
            Check((s.Reserve?int.Parse(e["LARP_PRELOAD_THREADS"])<=Math.Min(threads,4):e["LARP_PRELOAD_THREADS"]==null) && int.Parse(e["LARP_DSTORAGE_WORKERS"])<=Math.Min(threads,s.Reserve?3:6),"threads");
            Check(e["LARP_DATA_DIR"]==Path.Combine(s.Root,"data")&&e["LARP_CACHE_DIR"]==Path.Combine(s.Root,"cache"),"directories");
            Check(e["LARP_UNEXPECTED_TEST_KEY"]==null && e["SAMOGON_UNEXPECTED_TEST_KEY"]==null,"stale variables");
            if(a==3 && b==3 && d==0) Launch(s);
        }
        s.Preset(0);
        for(int i=0;i<Session.Options[6].Length;i++)for(int j=0;j<Session.Options[1].Length;j++){
            s.Pick[6]=i;s.Pick[1]=j;s.Reserve=false;
            var env=s.Plan().EnvironmentVariables;
            string value=Session.Options[6][i].Split(' ')[0];
            Check(env["LARP_FRAME_RATE"]==(i<3?value:"30"),"game timer");
            Check(env["LARP_PACE_FPS"]==(i<3?null:value),"base pacing");
            s.Reserve=true;
            Check(s.Plan().EnvironmentVariables["LARP_PACE_FPS"]=="desktop","adaptive pacing");
        }
        s.Preset(0);
        Console.WriteLine("PASS 3 presets, 210 plan combinations, 6 synthetic cmd launches, 40 pacing pairs");
    }
    static void TuningOptions(Session s) {
        int count=0;
        s.Preset(0);s.Stripes=true;
        Check(Tuning.All.Select(k=>k.Key).Distinct().Count()==Tuning.All.Length,"unique keys");
        for(int i=0;i<Tuning.All.Length;i++) {
            Knob k=Tuning.All[i];
            for(int n=0;n<k.Items.Length;n++){
                s.Tune.Pick[i]=n;
                var test=new Tuning();
                foreach(string line in s.Tune.Lines()){int eq=line.IndexOf('=');test.Read(line.Substring(0,eq),line.Substring(eq+1));}
                Check(test.Pick.SequenceEqual(s.Tune.Pick),"round trip "+k.Key);
                var env=s.Plan().EnvironmentVariables;
                string v=k.Values[n];
                if(v.Length!=0)Check(env[k.Key.StartsWith("SAMOGON_",StringComparison.Ordinal)?k.Key:"LARP_"+k.Key]==(v=="auto"&&k.Key=="KEPT_MIPS_MB"?null:v),"apply "+k.Key);
                if(k.Key=="SAMOGON_CUBIC")Check(s.Cubic==(n==1),"cubic filter follows UI");
                count++;
            }
        }
        for(int i=0;i<5;i++){
            s.Pick[1]=i;
            foreach(string value in new[]{"0","30","40","48","60"}) {
                s.Tune.Read("opt.SAMOGON_FRAME_FLOOR",value);
                Check(s.Adaptive==((i==1||i==2)&&value!="0"),"auto factor applies to ChanceFrame only");
                Check(s.Plan().EnvironmentVariables["SAMOGON_FRAME_FLOOR"]==value,"automatic target");
            }
        }
        s.Save();var read=new Session(s.Root);read.Load();
        Check(read.Stripes && read.Tune.Pick.SequenceEqual(s.Tune.Pick),"all saved");
        read.Tune.Read("opt.DISPLAY_MODE","unknown");
        Check(read.Tune.Pick.SequenceEqual(s.Tune.Pick),"unknown ignored");
        Console.WriteLine("PASS "+Tuning.All.Length+" advanced settings / "+count+" choices");
    }
    static void Titles(Session s) {
        string manifest=Path.Combine(s.Root,"MicrosoftGame.config");
        string game=s.Game;
        s.Game="";
        Check(s.Data==Path.Combine(s.Root,@"data\7952987A"),"package fallback before selection");
        s.Game=game;
        string zero=Path.Combine(s.Root,@"data\00000000");
        Check(s.Data==zero,"missing manifest");
        foreach(string xml in new[]{
            "<Game><TitleId>0xF</TitleId></Game>",
            "<Game><TitleId>100000000</TitleId></Game>",
            "<Game><TitleId><![CDATA[ABC]]></TitleId></Game>",
            "<Game><TitleId>&#65;</TitleId></Game>",
            "<Game><TitleId>invalid</TitleId><TitleId>1</TitleId></Game>",
            "<Game><titleid>123</titleid></Game>",
            "<Game><Child><TitleId>123</TitleId></Child></Game>",
            "<Game><TitleId>../saves</TitleId></Game>",
            "<Game><TitleId>12"+'\0'+"</TitleId></Game>",
            "<!DOCTYPE Game [<!ENTITY x '42'>]><Game><TitleId>&x;</TitleId></Game>",
            "<"
        }) {
            File.WriteAllText(manifest,xml,new UTF8Encoding(false));
            Check(s.Data==zero,"invalid manifest");
        }
        File.WriteAllText(manifest,"<Game><TitleId>FF</TitleId></Game>",Encoding.Unicode);
        Check(s.Data==zero,"manifest must be UTF-8");
        File.WriteAllText(manifest,"<?xml version='1.0'?><Game xmlns='abc'><!--<TitleId>2</TitleId>--><Child/><TitleId> fFfFFFFf </TitleId></Game>", Encoding.UTF8);
        Check(s.Data==Path.Combine(s.Root,@"data\FFFFFFFF"),"unsigned title");
        File.WriteAllText(manifest,"<Game><TitleId>7952987A</TitleId></Game>",new UTF8Encoding(false));
        Check(s.Data==Path.Combine(s.Root,@"data\7952987A"),"package title");
        string second=Path.Combine(s.Root,"Второй");
        Directory.CreateDirectory(second);
        s.Game=Path.Combine(second,"Старт.exe"); File.Copy(game,s.Game);
        File.WriteAllText(Path.Combine(second,"MicrosoftGame.config"),
            "<Game><Other><TitleId>fff</TitleId></Other><TitleId type='x'> 0ac3 </TitleId><TitleId>ffff</TitleId></Game>",Encoding.UTF8);
        Check(s.Data==Path.Combine(s.Root,@"data\00000AC3"),"changed exe and first id");
        Check(new Session(s.Root).Data!=s.Data,"session isolation");
        Console.WriteLine("PASS manifest matching, title switch, missing and malformed manifests");
    }
    static void Files(Session s){
        string legacy=Path.Combine(s.Root,"game-dir.txt");
        File.WriteAllLines(legacy,new[]{s.Root,"\""+s.Game+"\""},Encoding.UTF8);
        var old=new Session(s.Root);old.Load();Check(old.Game==s.Game,"legacy two lines");
        File.WriteAllLines(legacy,new[]{"\""+Path.GetDirectoryName(s.Game)+"\""},new UTF8Encoding(false));
        File.WriteAllText(Path.Combine(s.Root,@"bin\launch-aura.ps1"),"$title = Join-Path $gameDir '"+Path.GetFileName(s.Game)+"'",Encoding.UTF8);
        old=new Session(s.Root);old.Load();Check(old.Game==s.Game,"legacy one line");
        File.WriteAllLines(legacy,new[]{s.Root,s.Game},new UTF8Encoding(false));
        old=new Session(s.Root);old.Load();Check(old.Game==s.Game,"legacy UTF-8 no BOM");
        string ansi=Encoding.Default.GetString(Encoding.Default.GetBytes(s.Game));
        File.WriteAllLines(legacy,new[]{s.Root,ansi},Encoding.Default);
        old=new Session(s.Root);old.Load();Check(old.Game==ansi,"legacy ANSI");
        File.WriteAllLines(legacy,new[]{s.Root,s.Game},new UTF8Encoding(false));
        string missing=Path.Combine(s.Root,"Temporarily unavailable.exe");
        File.WriteAllText(s.Config,"game="+missing,Encoding.UTF8);
        old=new Session(s.Root);old.Load();
        Check(old.Game==missing && old.Problem()!=null,"missing saved EXE never launches the legacy copy");
        File.WriteAllLines(legacy,new[]{s.Root,Path.Combine(s.Root,"old.exe")},Encoding.UTF8);
        Check(s.Effects,"idle effects default");
        s.Preset(2);s.Detailed=true;s.Pick[0]=5;s.Effects=false;s.Save();
        var read=new Session(s.Root);read.Load();
        Check(read.Game==s.Game && read.Data==s.Data && read.Pick.SequenceEqual(s.Pick) && read.Matching==-1 && read.Detailed && read.Reserve,"profile read");
        Check(!read.Effects,"idle effects stored");
        s.Preset(1);s.Effects=true;s.Save(); read.Load();
        Check(read.Effects,"idle effects restored");
        Check(read.Matching==1 && !read.Detailed && !read.Reserve,"profile replacement");
        File.WriteAllText(s.Config,"profile_v1=0,0,3,-2,0,0,0,0\r\nprofile_v1=0,0",Encoding.UTF8);
        read=new Session(s.Root);read.Load(); Check(read.Matching==0,"invalid profile");
        bool rejected=false;
        try{s.Backup();}catch(IOException){rejected=true;}
        Check(rejected && !Directory.Exists(s.Copies),"empty backup");
        string storage=Path.Combine(s.Data,@"storage\settings");
        Directory.CreateDirectory(storage);
        rejected=false;
        try{s.Backup();}catch(IOException){rejected=true;}
        Check(rejected && !Directory.Exists(s.Copies) && !Session.HasFiles(storage),"empty storage tree");
        string[] paths={@"saves\слот 1\сейв.bin",@"storage\data.txt"};
        foreach(string name in paths) {
            string path=Path.Combine(s.Data,name);
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            File.WriteAllText(path,"source "+name,Encoding.UTF8);
        }
        File.WriteAllText(Path.Combine(s.Data,"ignored.txt"),"test");
        string backup=s.Backup();
        Check(Directory.GetParent(backup).FullName==s.Copies && Directory.GetFiles(backup,"*",SearchOption.AllDirectories).Length==2,"backup scope");
        foreach(string name in paths) {
            Check(File.ReadAllText(Path.Combine(s.Data,name))=="source "+name,"source retained");
            File.WriteAllText(Path.Combine(s.Data,name),"later");
            Check(File.ReadAllText(Path.Combine(backup,name))=="source "+name,"independent copy");
        }
        Check(Directory.GetDirectories(s.Copies,"*.partial").Length==0,"partial");
        Console.WriteLine("PASS config roundtrip, replacement, invalid choices, saves and storage");
    }
    internal static void LiveChecks() {
        var live=new LiveProgress();
        const string menu="larp_gpu::host: 30.0 fps, 33.3 ms/frame (copies), 14 draws/frame; (0 being made)\n";
        const string scene="larp_gpu::host: 18.3 fps, 54.6 ms/frame (copies), 3480 draws/frame; (0 being made)\n";
        const string fg="larp_gpu::host: ChanceFrame: 36.6 Present calls/s, 18.3 title frames/s (all results)\n";
        live.Feed("pipelines: those of the title's creations in earlier runs are queued listed=87678 \u001b[",0);
        Check(live.Planned<0,"incomplete record");
        live.Feed("32mqueued\u001b[0m=87678 quad_mask_variants=327 ms=5038\n",1);
        live.Feed("ChanceScale: pass recorded for these sizes\n"+menu.Replace("(0 ","(87950 "),5);
        Check(live.Planned==88005 && live.Remaining==87950 && live.Fraction>0 && live.Fraction<0.001 && !live.IsLive(5),"warm start");
        live.Feed(menu.Replace("(0 ","(90000 "),10);
        Check(live.Fraction<0,"queue expansion");
        live.Feed(menu+"pipelines: every queued one is made, the title gets its input made=88476\n"+menu,11);
        Check(live.Phase==LiveProgress.Stage.Menu && live.Completed==88476 && !live.IsLive(11),"menu only");
        live.Feed(menu.Replace("(0 ","(4347 "),20);
        Check(live.Phase==LiveProgress.Stage.World && live.Remaining==4347 && live.Fraction<0,"separate world queue");
        live.Feed("pipelines: the title's render phases are built, queued_at_its_start=4347 ms=102790\n"+menu,50);
        Check(live.Phase==LiveProgress.Stage.Scene && !live.IsLive(50),"scene without gameplay");
        const string timing="larp_gpu::host: times between presents over 94 frames: shortest 30.6 ms, median 51.3, 95th percentile 60.2, 99th 95.1, longest 277.6; change from one to the next: median 3.9 ms, 95th percentile 15.9, largest 199.7; ge100ms=3 ge250ms=1 ge1000ms=0\n";
        const string card="larp_gpu::host:   card memory, the system's count: the card's own in use 5132 MB of a budget of 5006 MB, the PC's shared with the card in use 1012 MB of 15578 MB\n";
        live.Feed(timing+menu+card,51);
        Check(!live.HaveCounters(52),"no counter row in menus");
        live.Feed(timing+scene.Replace("\n"," the card about 98% busy\n")+card.Substring(0,40),54);
        Check(live.Budget<0 && live.Busy==98 && live.HaveCounters(55),"start of card row");
        live.Feed(card.Substring(40)+fg,55);
        Check(live.Slow==3 && live.Longest==277.6 && live.Budget==5006 && live.LocalUsed==5132 && live.StallText.Contains("×3"),"slow frames and process over budget");
        Check(!live.HaveCounters(71),"do not show stale counters");
        live.Feed(scene+card.Replace("5006 MB","0 MB")+fg,71);
        Check(live.Paired && live.Budget<0 && live.Busy<0 && live.Longest<0 && !live.HaveCounters(71),"missing metrics must not persist");
        live.Feed(timing,71);
        live.Feed(scene.Replace("\n"," the card about 101% busy\n")+card,75);
        Check(live.Busy<0 && live.Longest<0 && live.Budget==5006,"bad occupancy or late timing");
        live=new LiveProgress();
        live.Feed(scene+fg,55);
        Check(live.IsLive(55) && live.Paired && live.Generator=="ChanceFrame" && live.Calls==36.6 && live.Fps==18.3,"paired gameplay sample");
        Check(!live.IsLive(71) && live.Stats(71)[1]=="—","stale rate hidden");
        live.Feed(menu+fg,72);
        Check(!live.IsLive(72) && !live.Paired,"menu disarms paired samples");
        live.Feed(scene+"MVFG frame generation: on, 1 generated\n"+fg.Replace("ChanceFrame","MVFG"),73);
        Check(!live.Paired,"mixed interval");
        live.Feed(scene+fg.Replace("ChanceFrame","MVFG"),78);
        Check(live.Paired && live.Generator=="MVFG","new generator");
        live.Feed("title: constraining then suspending\n"+scene,79);
        Check(!live.IsLive(79),"shutdown");
        Console.WriteLine("PASS launch progress and frame telemetry");
    }
    public static int Main(string[] args) {
        string self=Assembly.GetExecutingAssembly().Location;
        if(Path.GetFileName(self).Equals("aura.exe",StringComparison.OrdinalIgnoreCase))return Probe(args);
        try{
            string test=Path.Combine(Path.GetDirectoryName(self),Guid.NewGuid().ToString("N").Substring(0,12),"Проба ! & %TEMP% 33%");
            Session s=new Session(test);
            var start=DateTime.UtcNow;
            var close=s.Plan().EnvironmentVariables[Session.CloseId];
            var other=s.Plan().EnvironmentVariables[Session.CloseId];
            Check(close!=other && close.Length==32 && !Session.SignalClose(null),"unique close token");
            using(var signal=new System.Threading.EventWaitHandle(false,System.Threading.EventResetMode.AutoReset,@"Local\Samogon.Close."+close)) {
                Check(!Session.SignalClose(other) && !signal.WaitOne(0),"different launch untouched");
            using(var menu=new System.Threading.EventWaitHandle(false,System.Threading.EventResetMode.AutoReset,@"Local\Samogon.Menu."+close)) {
                Check(!Session.SignalMenu(null) && !Session.SignalMenu(other) && !menu.WaitOne(0),"menu launch token");
                Check(Session.SignalMenu(close) && menu.WaitOne(1000) && !menu.WaitOne(0),"open menu once");
                Check(!signal.WaitOne(0),"open menu never requests exit");
                using(var keys=new System.Threading.EventWaitHandle(false,System.Threading.EventResetMode.AutoReset,@"Local\Samogon.Bindings."+close)) {
                    Check(!Session.SignalBindings(null) && !Session.SignalBindings(other) && !keys.WaitOne(0),"bindings launch token");
                    Check(Session.SignalBindings(close) && keys.WaitOne(1000) && !keys.WaitOne(0),"open keyboard page once");
                    Check(!signal.WaitOne(0)&&!menu.WaitOne(0),"bindings never requests exit or settings");
                    Check(Session.SignalMenu(close)&&menu.WaitOne(1000)&&!keys.WaitOne(0),"settings leaves bindings alone");
                }
                Check(!Session.SignalBindings(close),"old engine without keyboard command");
                Check(Session.SignalClose(close) && signal.WaitOne(1000) && !menu.WaitOne(0),"exit never opens menu");
            }
            Check(!Session.SignalMenu(close),"menu command unavailable");
                Check(Session.SignalClose(close) && signal.WaitOne(1000) && !signal.WaitOne(0),"one request for this launch");
            }
            Check(!Session.SignalClose(close),"old engine fallback");
        var q=new Session.PendingStop(close,0);
        int fallback=0;
        Func<bool> missing=delegate{fallback++;return false;};
        q.Poll(close,0,missing);
        q.Poll(close,5,missing);
        Check(!q.Delivered && !q.Expired && fallback==0,"early stop waits for the correct child");
        q.Poll(close,7,missing);
        q.Poll(close,9,missing);
        Check(!q.Delivered && fallback==1,"one old window probe while loading");
        using(var delayed=new System.Threading.EventWaitHandle(false,System.Threading.EventResetMode.AutoReset,@"Local\Samogon.Close."+close)) {
            var stale=new Session.PendingStop(close,0);
            stale.Poll(other,10,missing);
            Check(stale.Expired && fallback==1 && !delayed.WaitOne(0),"stale launch rejected before fallback");
            q.Poll(close,13,missing);
            Check(q.Delivered && !q.Expired && delayed.WaitOne(500),"late event receives pending request");
            q.Poll(close,18,missing);
            Check(!q.RetryAllowed(23) && q.RetryAllowed(33) && !delayed.WaitOne(0),"no duplicate delivery");
        }
        var timeout=new Session.PendingStop(close,0);
        timeout.Poll(close,91,missing);
        Check(timeout.Expired&&!timeout.Delivered&&timeout.RetryAllowed(91),"retry available after timeout");
        var oldEngine=new Session.PendingStop(close,12);
        oldEngine.Poll(close,20,delegate{return true;});
        Check(oldEngine.Delivered&&!oldEngine.Expired,"verified older window can close");
            Check(s.IsGameChild(42,42,start,start,start,s.Engine),"current game");
            Check(!s.IsGameChild(42,43,start,start,start,s.Engine),"different session");
            Check(!s.IsGameChild(42,42,start,start.AddSeconds(-1),start,s.Engine),"reused shell PID");
            Check(!s.IsGameChild(42,42,start,start.AddSeconds(1),start,s.Engine),"reused child PID");
            Check(!s.IsGameChild(42,42,start,start,start,Path.Combine(s.Root,"aura.exe")),"different engine");
            Directory.CreateDirectory(s.Logs);
            Directory.CreateDirectory(Path.GetDirectoryName(s.Engine));
            File.Copy(self,s.Engine);
            s.Game=Path.Combine(s.Root,"Игра ! & %PATH% (50%).exe");
            File.Copy(self,s.Game);
            Titles(s);
            Check(s.Problem()!=null,"missing model");
            s.Pick[0]=5; s.Pick[2]=2; Check(s.Problem()==null,"cubic without model");
            s.Preset(0);
            Directory.CreateDirectory(Path.Combine(test,@"bin\chancescale"));
            File.WriteAllText(Path.Combine(test,@"bin\chancescale\chancescale_fast.csfr"),"test");
            Check(s.Problem()!=null,"missing replacement");
            Directory.CreateDirectory(Path.Combine(test,@"bin\shader-replace-softrt"));
            Environment.SetEnvironmentVariable("LARP_UNEXPECTED_TEST_KEY","sample");
            Environment.SetEnvironmentVariable("SAMOGON_UNEXPECTED_TEST_KEY","sample");
            CheckOutput(s); Matrix(s); Preload(s); CardProfile(s); Files(s); TuningOptions(s); LiveChecks(); LiveProgressSceneTests.Run(); HistoryChecks(s);
            Restart(s);
            if(args.Length>1)PinnedSession(s,args[1]);
            Console.WriteLine("PASS "+checks+" checks"); return 0;
        }catch(Exception ex){Console.Error.WriteLine(ex.GetType().Name+" "+ex.Message);return 1;}
    }
}
}
