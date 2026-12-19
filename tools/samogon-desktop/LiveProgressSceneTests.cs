using System;

namespace Samogon {
// Independent checks for the live view only. The report still uses >= 2,000 draws.
internal static class LiveProgressSceneTests {
    const string Ready="pipelines: the title's render phases are built, queued_at_its_start=0 ms=0\n";
    const string StageMenu="pipelines: every queued one is made, the title gets its input made=88005\n";
    const string Shot="host: 22.4 fps, 44.6 ms/frame (copies), 1385 draws/frame; (0 being made)\n";
    const string Present="host: ChanceFrame: 44.8 Present calls/s, 22.4 title frames/s (all results)\n";
    const string Menu="host: 30.0 fps, 33.3 ms/frame (copies), 14 draws/frame; (0 being made)\n";
    const string Stretch="ChanceScale: pass recorded for these sizes render=1280x720 output=1920x1080 stretch_only=true\n";
    const string Scale="ChanceScale: pass recorded for these sizes render=1280x720 output=1920x1080 stretch_only=false\n";
    static void Check(bool ok,string name) {if(!ok)throw new Exception(name);}
    internal static void Run() {
        var s=new LiveProgress();
        s.Feed(StageMenu+Scale+Shot+Present,0);
        Check(!s.IsLive(0),"still in menu");
        s.Feed(Ready+Menu+Present,1);
        Check(!s.IsLive(1),"render phases alone");
        s.Feed(Stretch+"ChanceScale: the model's tables are on the card\n"+Shot,2);
        Check(!s.IsLive(2),"a table upload does not prove a pass");
        s.Feed(Present.Replace("44.8","22.4"),2);
        Check(!s.IsLive(2),"equal rates do not prove extra frames");
        s.Feed(Shot+Present.Replace("22.4","18.0"),3);
        Check(!s.IsLive(3),"unrelated output report");
        s.Feed(Shot,4);
        s.Feed(Present,8);
        Check(!s.IsLive(8),"late output report");
        s.Feed(Shot+Present,10);
        Check(s.IsLive(10)&&s.Paired&&s.Fps==22.4&&s.Calls==44.8,"cutscene with additional presents");
        s.Feed(Shot,15);
        Check(!s.IsLive(15),"previous pair does not leak");
        s.Feed("ChanceScale: input mode chosen by the title's HDR context (said once)\n"+Shot,20);
        Check(s.IsLive(20)&&s.Fps==22.4&&!s.Paired,"full dispatch after a temporary stretch");
        s.Feed(Menu+"host: ChanceFrame: 60.0 Present calls/s, 30.0 title frames/s (all results)\n",25);
        Check(!s.IsLive(25)&&!s.Paired,"menu after a cutscene");
        s.Feed(Scale+Shot.Replace("1385","500")+Present,30);
        Check(!s.IsLive(30),"500 draws boundary");
        s.Feed(Shot.Replace("1385","501"),35);
        Check(s.IsLive(35),"confirmed upscale with frame generation disabled");
        s.Feed("ChanceScale: given up\n"+Shot,40);
        Check(!s.IsLive(40),"model fallback");
        s.Feed(Shot.Replace("1385","2000"),45);
        Check(s.IsLive(45),"heavy scene without upscaler");
        Console.WriteLine("PASS 14 live scene checks");
        s=new LiveProgress();
        const string factors="Samogon ChanceFrame: selected multipliers on input frames single=0 double=91 triple=7 seeded=1 target=30\n";
        s.Feed(Ready+Scale+Shot+Present+factors.Substring(0,51),1);
        Check(s.InputSize(1)=="1280 × 720" && s.Method(1).Contains("1920 × 1080") && s.Choice(1)=="","wait for complete factors");
        s.Feed(factors.Substring(51),2);
        Check(s.Choice(2)=="2× / 3×" && s.Detail(2).Contains("91") && s.Detail(2).Contains("30 FPS"),"both selected");
        Check(s.InputSize(17)=="" && s.Choice(17)=="" && s.Detail(17)=="","stale factor and scale");
        s.Feed(Shot+Present,20);
        Check(s.Choice(20)=="","clear factors on new frame count");
        s.Feed(factors,24);
        Check(s.Choice(24)=="","late factor");
        s.Feed(Shot+Present+factors.Replace("91","0").Replace("triple=7","triple=0"),26);
        Check(s.Choice(26)=="","seed alone");
        s.Feed(Shot+Present+factors.Replace("91","2000000"),30);
        Check(s.Choice(30)=="","bad counts");
        s.Feed(Shot+Present+factors.Replace("single=0","single=2"),31);
        Check(s.Stats(31)[3]=="1× / 2× / 3×","all factors");
        s.Feed("frame generation: off\n",32);
        Check(s.Choice(32)=="" && s.Stats(32)[3]=="Выкл.","off");
        s.Feed(Stretch+Shot+Present+factors,33);
        Check(s.InputSize(33)=="" && s.Choice(33)=="2× / 3×","stretch only");
        s.Feed(Scale.Replace("1280","99999")+Shot,34);
        Check(s.InputSize(34)=="","unsupported sizes");
        s.Feed(Scale+Shot+"upscaler: the settings' choice taken at the title's frame reset\n",35);
        Check(s.InputSize(35)=="","upscaler change");
        s.Feed(Scale+Shot+Present.Replace("ChanceFrame","MVFG")+factors,36);
        Check(s.Generator=="MVFG" && s.Choice(36)=="","other generator");
        Console.WriteLine("PASS 13 live render and multiplier checks");
    }
}
}
