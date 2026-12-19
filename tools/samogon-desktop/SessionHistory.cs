using System;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Collections.Generic;
using System.Globalization;

namespace Samogon {
// Only confirmed title FPS samples enter this window. A gap (pause, load,
// return to menu) breaks the line and invalidates deltas of process totals.
internal sealed class SessionHistory {
    internal const int Limit=48;
    internal sealed class Point {
        internal double Rate, Longest, Blocked=-1, WaitTotal=-1;
        internal int Busy, Used, Budget, Slow;
        internal bool Gap;
        internal int[] Pools;
        internal int Engine, Kept=-1, Generation=-1;
    }
    readonly List<Point> samples=new List<Point>(Limit);
    internal int Count {get{return samples.Count;}}
    internal int Version {get;private set;}
    internal Point Latest {get{return Count>0?samples[Count-1]:null;}}
    internal Point this[int i] {get{return samples[i];}}
    internal enum Signal { Early, OverBudget, Pipeline, Spike, Graphics, Low, Steady, RateOnly }
    internal sealed class Window {
        internal Signal Reason;
        internal int Count, Below, Over, Excess, BusySlow, Pauses, WithWait, Timed;
        internal double Worst=-1;
    }
    // Only the last uninterrupted stretch on the graph. Wait totals are
    // summed over threads. A coincidence is not proof of the cause.
    internal Window Inspect(){
        var x=new Window();
        for(int i=Count-1;i>=0;i--){
            var p=samples[i];
            x.Count++;
            if(p.Rate<24){x.Below++;if(p.Busy>=95)x.BusySlow++;}
            if(p.Used>=0&&p.Budget>0&&p.Used>p.Budget){
                x.Over++;x.Excess=Math.Max(x.Excess,p.Used-p.Budget);
            }
            if(p.Longest>=0)x.Timed++;
            x.Worst=Math.Max(x.Worst,p.Longest);
            if(p.Longest>=100||p.Slow>0){
                x.Pauses++;
                if(p.Blocked>=25)x.WithWait++;
            }
            if(p.Gap)break;
        }
        x.Reason=x.Over>0?Signal.OverBudget:
            x.WithWait>0?Signal.Pipeline:
            x.Worst>=250||x.Pauses>1?Signal.Spike:
            x.Count<3?Signal.Early:
            x.BusySlow>=3&&x.BusySlow*2>=x.Count?Signal.Graphics:
            x.Below>0?Signal.Low:
            x.Timed==x.Count&&x.Pauses==0?Signal.Steady:Signal.RateOnly;
        return x;
    }
    bool pending, gap;
    internal void Next(){
        if(pending)gap=true;
        pending=true;
    }
    internal void Add(LiveProgress p){
        if(!pending || p.Phase!=LiveProgress.Stage.Playing || p.Fps<=0 || p.Fps>2000)return;
        if(Count==Limit)samples.RemoveAt(0);
        samples.Add(new Point{Rate=p.Fps, Busy=p.Busy, Used=p.LocalUsed, Budget=p.Budget,
            Longest=p.Longest, Slow=p.Slow, Gap=gap});
        pending=gap=false;
        Version++;
    }
    internal void Card(int used,int budget){
        if(pending || Latest==null)return;
        Latest.Used=used;Latest.Budget=budget;Version++;
    }
    // AURA counts pool contents plus heap slack. Retained mips already
    // belong to streamed textures. Windows reports a separate process budget.
    static readonly Regex Memory=new Regex(@"\bSamogon memory: card_mib=([0-9]{1,7}) stream_mib=([0-9]{1,7}) textures_mib=([0-9]{1,7}) geometry_mib=([0-9]{1,7}) copies_mib=([0-9]{1,7})\b");
    static readonly Regex Free=new Regex(@"\bfree_card=([0-9]{1,7})\b");
    static readonly Regex Kept=new Regex(@"\bkept_mips=([0-9]{1,7})\b");
    static readonly Regex Generation=new Regex(@"\bframegen_mib=([0-9]{1,7})\b");
    static readonly Regex Blocked=new Regex(@"\bwait_ms=([0-9]{1,12}(?:\.[0-9]{1,4})?)(?:\s|$)");
    static int Read(Group g){return int.Parse(g.Value,CultureInfo.InvariantCulture);}
    internal void Pools(string line){
        var sample=Latest;
        if(pending || sample==null)return;
        var m=Memory.Match(line);
        var f=Free.Match(line);
        if(!m.Success || !f.Success)return;
        int all=Read(m.Groups[1]), stream=Read(m.Groups[2]), textures=Read(m.Groups[3]);
        int geo=Read(m.Groups[4]), copies=Read(m.Groups[5]), free=Read(f.Groups[1]);
        int rest=all-stream-textures-geo-copies-free;
        if(all==0 || rest<0)return;
        var kept=Kept.Match(line);
        var gen=Generation.Match(line);
        int k=kept.Success?Read(kept.Groups[1]):-1, g=gen.Success?Read(gen.Groups[1]):-1;
        sample.Engine=all;sample.Kept=k<=stream?k:-1;sample.Generation=g<=rest?g:-1;
        sample.Pools=new[]{stream,textures,geo,copies,free,rest};
        Version++;
    }
    internal void Wait(string line){
        var sample=Latest;
        if(pending || sample==null)return;
        var m=Blocked.Match(line);
        if(!m.Success)return;
        double now=double.Parse(m.Groups[1].Value,CultureInfo.InvariantCulture);
        double previous=Count>1 && !sample.Gap?samples[Count-2].WaitTotal:-1;
        sample.Blocked=previous<0||now<previous?-1:now-previous;
        sample.WaitTotal=now;Version++;
    }
    // Read a bounded tail on demand while allowing writes and rotation. No
    // preload.log, no attempt to replay CPU-heavy tracing of the whole run.
    internal static SessionHistory Recent(string file){
        var p=new LiveProgress();
        using(var f=File.Open(file,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete)) {
            long end=f.Length;
            f.Position=Math.Max(0,end-(4L<<20));
            bool skip=f.Position>0;
            byte[] buf=new byte[65536];
            while(f.Position<end){
                int got=f.Read(buf,0,(int)Math.Min(end-f.Position,buf.Length));
                if(got==0)break;
                int at=0;
                if(skip){
                    at=Array.IndexOf(buf,(byte)10,0,got)+1;
                    if(at==0)continue;
                    skip=false;
                }
                p.Feed(Encoding.UTF8.GetString(buf,at,got-at),0);
            }
        }
        return p.History;
    }
}
}
