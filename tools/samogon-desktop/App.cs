using System;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Linq;
using System.Management;
using System.Diagnostics;
using System.Threading;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Interop;
using System.Windows.Threading;
using Microsoft.Win32;
[assembly: System.Reflection.AssemblyTitle("Samogon Launcher")]
[assembly: System.Reflection.AssemblyProduct("Samogon")]
[assembly: System.Reflection.AssemblyVersion("0.6.0.0")]

namespace Samogon {
internal sealed partial class App {
    Window w;
    Session s;
    bool updating, preview, running, preloading, warmCancel, repairing;
    readonly Button[] nav=new Button[6], profiles=new Button[Session.Presets.Length], tabs=new Button[3];
    readonly ComboBox[] fields=new ComboBox[8];
    readonly string[] pages={"Home","Graphics","Advanced","Data","Guide","Statistics"}, labels={"Запуск","Графика","Параметры","Данные","Справка","Статистика"};
    int category;
    Process proc;
    string closeId;
    int reportGeneration;
    Session.PendingStop stop;
    Session.RestartTicket restartTicket;
    bool stopMissed;
    readonly DispatcherTimer timer=new DispatcherTimer {Interval=TimeSpan.FromSeconds(1.5)};
    LiveProgress live;
    readonly Stopwatch elapsed=new Stopwatch();
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h,int id,ref int value,int size);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr parent,IntPtr after,string cls,string title);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out uint pid);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern bool PostMessage(IntPtr h,uint msg,IntPtr wp,IntPtr lp);
    [STAThread] public static int Main(string[] args) {
        bool test=args.Length==2&&args[0]=="--preview";
        try {
            var application=new Application();
            // This process only hosts the launcher. The game has its own process.
            RenderOptions.ProcessRenderMode=RenderMode.SoftwareOnly;
            using (var mutex = new Mutex(false,@"Local\Samogon.Desktop.v2."+Session.PackageKey(PackageFolder()))) {
                bool acquired=test;
                try {if(!test)acquired=mutex.WaitOne(0);}catch(AbandonedMutexException){acquired=true;}
                if(!acquired) {
                    MessageBox.Show("Лаунчер уже открыт. Переключитесь на окно Samogon Launcher.","Samogon");return 0;
                }
                var a=new App();
                a.Init(test);
                if(test){a.Preview(args[1]);return 0;}
                application.DispatcherUnhandledException+=(o,e)=>{e.Handled=true;a.Error(e.Exception);};
                try {application.Run(a.w);GC.KeepAlive(a);}finally {mutex.ReleaseMutex();}
            }
            return 0;
        }catch(Exception e){
            if(test)File.WriteAllText(Path.Combine(args[1],"error.txt"),e.ToString());
            else MessageBox.Show(e.GetBaseException().Message,"Samogon Launcher");
            return 1;
        }
    }
    T Find<T>(string name) where T:class {return (T)w.FindName(name);}
    TextBlock T(string name){return Find<TextBlock>(name);}
    Button B(string name){return Find<Button>(name);}
    CheckBox C(string name){return Find<CheckBox>(name);}
    static Brush Color(string code) {return (Brush)new BrushConverter().ConvertFromString(code);}
    void Error(Exception e) {MessageBox.Show(w,e.GetBaseException().Message,"Samogon Launcher",MessageBoxButton.OK,MessageBoxImage.Warning);}
    void ActionFor(string button,Action a){B(button).Click+=(o,e)=>{try {a();}catch(Exception x){Error(x);}};}
    static string Read(string name){return Session.ReadResource(name+".xaml");}
    static string PackageFolder(){
        string folder=AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
        string local=Session.ReadResource("Package").Trim();
        if(!File.Exists(Path.Combine(folder,@"bin\perf720\aura.exe")) && Directory.Exists(local))folder=local;
        return folder;
    }
    Harbor harbor;
    bool keys;
    static readonly int CacheIndex=Array.FindIndex(Tuning.All,d=>d.Key=="SAMOGON_SHADER_CACHE");
    static readonly int MenuIndex=Array.FindIndex(Tuning.All,d=>d.Key=="SAMOGON_MENU");
    void Motion(){
        if(harbor==null)return;
        var scroll=Find<ScrollViewer>("Scroll");
        harbor.Update(Harbor.Visible(s.Effects, w.IsActive && !keys, w.WindowState!=WindowState.Minimized,
            Find<StackPanel>("Home").IsVisible && scroll.VerticalOffset<Find<Border>("Hero").ActualHeight,
            running,SystemParameters.ClientAreaAnimation && !SystemParameters.HighContrast,preview));
    }
    void Layout(){
        bool small=((FrameworkElement)w.Content).ActualHeight<654;
        Find<Border>("Hero").Height=running?(small?116:148):(small?125:190);
        T("HeroSize").FontSize=small?31:37;
        bool narrow=((FrameworkElement)w.Content).ActualWidth<1010;
        foreach(var p in profiles)if(p!=null){
            p.Height=small?73:90;
            p.Padding=new Thickness(narrow?8:12,9,narrow?8:12,9);
            var row=(DockPanel)((StackPanel)p.Content).Children[0];
            ((TextBlock)row.Children[0]).FontSize=narrow?13:15;
            ((TextBlock)row.Children[1]).FontSize=narrow?14:17;
        }
        foreach(var b in nav)if(b!=null)b.Height=small?38:46;
        Find<FrameworkElement>("ProfileHeading").Margin=small?new Thickness(0,9,0,8):new Thickness(0,19,0,12);
        var game=Find<Border>("GameBox");
        game.Padding=new Thickness(17,small?8:14,17,small?8:14);
        game.Margin=new Thickness(0,small?10:18,0,0);
        Motion();
    }
    void KeySheet(bool open){
        keys=open;
        Find<Grid>("KeySheet").Visibility=open?Visibility.Visible:Visibility.Collapsed;
        Find<Grid>("PageHeader").IsEnabled=Find<ScrollViewer>("Scroll").IsEnabled=Find<Border>("ControlBox").IsEnabled=Find<Border>("Sidebar").IsEnabled=!open;
        if(open){
            KeyText();
            B("KeysClose").Focus();
        }else B("KeysHelp").Focus();
        Motion();
    }
    void KeyText(){
        bool editable=s.Tune.Pick[MenuIndex]==0;
        C("MenuEdit").IsChecked=editable;
        C("MenuEdit").Visibility=running?Visibility.Collapsed:Visibility.Visible;
        C("MenuEdit").IsEnabled=!running;
        bool available=running&&!preloading&&stop==null;
        B("KeysOpen").Visibility=B("BindingsOpen").Visibility=available?Visibility.Visible:Visibility.Collapsed;
        if(running && stop!=null){
            T("KeyNote").Text="Дождитесь выхода из игры.";
            return;
        }
        if(preloading) {
            T("KeyNote").Text="Дождитесь окончания прогрева. Настройки доступны при обычном запуске игры.";
            return;
        }
        if(running) {
            T("KeyNote").Text="Лаунчер свернётся. Вернитесь в игру через Alt + Tab, если окно осталось на заднем плане.";
            return;
        }
        T("KeyNote").Text=(editable?"Если вкладок нет, переключите стиль меню с классического на новый.":"Часть параметров закреплена профилем лаунчера.")+
            " Переключатель действует со следующего запуска.";
    }
    void OpenGameMenu(){OpenGamePage(false);}
    void OpenGamePage(bool bindings){
        if(!running||preview||preloading||stop!=null)return;
        if(bindings?Session.SignalBindings(closeId):Session.SignalMenu(closeId)){
            KeySheet(false);
            w.WindowState=WindowState.Minimized;
            return;
        }
        KeySheet(true);
        T("KeyNote").Text=bindings?"Команда недоступна. После загрузки откройте F10 в игре и перейдите на «Клавиши» с помощью Q или E.":
            "Движок пока не принял команду. После загрузки нажмите F10 в игре или повторите попытку.";
    }
    void SetupHarbor(){
        harbor=new Harbor(Find<Panel>("Illustration"));
        w.Activated+=delegate{Motion();};w.Deactivated+=delegate{Motion();};
        w.StateChanged+=delegate{Motion();};
        w.SizeChanged+=delegate{Layout();};
        w.Closed+=delegate{harbor.Dispose();if(restartTicket!=null)restartTicket.Dispose();};
        Find<ScrollViewer>("Scroll").ScrollChanged+=delegate{Motion();};
        Find<StackPanel>("Home").IsVisibleChanged+=delegate{Motion();};
        ActionFor("KeysHelp",()=>KeySheet(true));ActionFor("KeysClose",()=>KeySheet(false));
        ActionFor("KeysOpen",OpenGameMenu);
        ActionFor("BindingsOpen",()=>OpenGamePage(true));
        w.PreviewKeyDown+=(o,e)=>{
            var key=e.Key==System.Windows.Input.Key.System?e.SystemKey:e.Key;
            if(System.Windows.Input.Keyboard.Modifiers!=System.Windows.Input.ModifierKeys.None)return;
            if(key==System.Windows.Input.Key.F10 || (keys && key==System.Windows.Input.Key.Escape)){
                if(!e.IsRepeat){
                    if(!keys && running && !preloading && key==System.Windows.Input.Key.F10)OpenGameMenu();
                    else KeySheet(!keys);
                }
                e.Handled=true;
            }
        };
        C("Effects").Click+=delegate{
            if(updating)return;
            s.Effects=C("Effects").IsChecked==true;
            Motion();if(!preview)s.Save();
        };
        C("MenuEdit").Click+=delegate{
            if(running||updating)return;
            s.Tune.Pick[MenuIndex]=C("MenuEdit").IsChecked==true?0:1;
            ShowGroup(category);Refresh(true);
        };
    }
    void Init(bool test) {
        preview=test; updating=true;
        string folder=PackageFolder();
        s=new Session(folder);s.Load();
        w=(Window)XamlReader.Parse(Read("Shell").Replace("THEME_RESOURCES",Read("Theme")));
        var icon=(DrawingImage)XamlReader.Parse(Read("Still"));icon.Freeze();
        w.Icon=icon;Find<Image>("Logo").Source=icon;
        w.SourceInitialized+=delegate {
            if(SystemParameters.HighContrast)return;
            try{
                var hwnd=new WindowInteropHelper(w).Handle;
                int dark=1,caption=0x161210,text=0xF9F7F6; // COLORREF: 0x00BBGGRR
                DwmSetWindowAttribute(hwnd,20,ref dark,4);
                DwmSetWindowAttribute(hwnd,35,ref caption,4);
                DwmSetWindowAttribute(hwnd,36,ref text,4);
            }catch(DllNotFoundException){}catch(EntryPointNotFoundException){}
        };
        w.StateChanged+=delegate{
            if(!preview && w.WindowState!=WindowState.Minimized){
                if(running)Poll();else PaintHistory();
            }
        };
        var area=SystemParameters.WorkArea;
        w.Width=Math.Min(w.Width,area.Width-12);w.Height=Math.Min(w.Height,area.Height-12);
        var art=(DrawingImage)XamlReader.Parse(Read("Horizon"));art.Freeze();
        var bg=new ImageBrush(art){Stretch=Stretch.UniformToFill,AlignmentX=AlignmentX.Right};
        bg.Freeze();Find<Border>("Hero").Background=bg;
        Find<ContentControl>("Guide").Content=XamlReader.Parse(Read("Help"));
        string[] glyphs={"\uE768","\uE7F4","\uE713","\uE8B7","\uE897","\uE9D9"};
        for(int i=0;i<pages.Length;i++) {
            int idx=i;
            var row=new StackPanel {Orientation=Orientation.Horizontal};
            row.Children.Add(new TextBlock{Text=glyphs[i],FontFamily=new FontFamily("Segoe MDL2 Assets"),FontSize=17,VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,13,0)});
            row.Children.Add(new TextBlock {Text=labels[i],FontSize=15,FontWeight=FontWeights.SemiBold});
            nav[i]=new Button {Style=(Style)w.FindResource("NavButton"),Content=row,Height=46,Margin=new Thickness(0,0,0,5)};
            nav[i].Click+=delegate{Show(idx);};
            var menu=Find<StackPanel>("Menu").Children;
            if(i==StatsIndex)menu.Insert(3,nav[i]);else menu.Add(nav[i]);
        }
        SetupStatistics();
        string[] desc={"720p   ·   2×","864p   ·   3×","624p   ·   2×","544p   ·   2×","448p   ·   1×"};
        string[] tip={"Масштаб 2/3 и снижение детализации текстур на один уровень.","Масштаб 80% и две промежуточные картинки. Больше нагрузка на GPU.","Масштаб 58%, меньше памяти под текстуры, резерв для системы.",
            "544p → эффекты 720p → экран 1080p. Снижает детализацию поверхностей, включает ChanceFrame 2× и быстрый кэш на системном диске. Прежние настройки можно вернуть в разделе «Графика».",
            "800 × 448 → эффекты 720p → экран 1080p. Без генерации и контактных теней. Мягче картинка, быстрее отклик. Вернуть прежний профиль можно в разделе «Графика»."};
        for(int i=0;i<profiles.Length;i++){
            int idx=i;
            var p=new StackPanel();
            var line=new DockPanel();
            var mark=new TextBlock {Text="\uE73E",FontFamily=new FontFamily("Segoe MDL2 Assets"),FontSize=15,Foreground=Color("#FF916E"),VerticalAlignment=VerticalAlignment.Center};
            DockPanel.SetDock(mark,Dock.Right);line.Children.Add(mark);
            line.Children.Add(new TextBlock {Text=Session.Names[i],FontSize=17,FontWeight=FontWeights.SemiBold});
            p.Children.Add(line);p.Children.Add(new TextBlock{Text=desc[i],FontSize=12.5,Foreground=Color("#B4BBC7"),Margin=new Thickness(0,7,0,0),TextTrimming=TextTrimming.CharacterEllipsis});
            var b=profiles[i]=new Button{Style=(Style)w.FindResource("ProfileButton"),Content=p,ToolTip=tip[i],Height=90,Padding=new Thickness(12,9,12,9),Margin=new Thickness(i==0?0:4,0,i==profiles.Length-1?0:4,0)};
            b.Click+=delegate { Choose(idx); };
            Find<Panel>("Profiles").Children.Add(b);
        }
        for(int i=0;i<fields.Length;i++){
            int k=i;
            var col=new StackPanel{Margin=new Thickness(7,12,7,0)};
            col.Children.Add(new TextBlock{Text=Session.Labels[i],FontSize=13,Foreground=Color("#BFC8D6"),Margin=new Thickness(0,0,0,6)});
            var cb=fields[i]=new ComboBox{ItemsSource=Session.Options[i],FontSize=13.5,MinHeight=36};
            cb.SelectionChanged+=delegate{if(!updating&&cb.SelectedIndex>=0){s.Pick[k]=cb.SelectedIndex;Refresh(true);}};
            col.Children.Add(cb);Find<Panel>(i<4?"ImageOptions":"PerfOptions").Children.Add(col);
        }
        for(int i=0;i<tabs.Length;i++){
            int idx=i;
            var tab=tabs[i]=new Button {Style=(Style)w.FindResource("ProfileButton"),Content=Tuning.Groups[i],FontSize=14,FontWeight=FontWeights.SemiBold,HorizontalContentAlignment=HorizontalAlignment.Center,
                Height=44,Padding=new Thickness(4),Margin=new Thickness(i==0?0:4,0,i==2?0:4,0)};
            tab.Click+=delegate{ShowGroup(idx);};
            Find<Panel>("TuningGroups").Children.Add(tab);
        }
        ShowGroup(0);
        ActionFor("ResetGroup",delegate{
            foreach(var d in Tuning.GroupsData[category])s.Tune.Pick[Array.IndexOf(Tuning.All,d)]=0;
            ShowGroup(category);Refresh(true);
        });
        ActionFor("More",()=>Show(2));
        foreach (string key in new[]{"Reserve","Reserve2","GpuProfile","Stripes"}) {
            CheckBox c=C(key);
            c.Click+=delegate{if(!updating){if(c==C("GpuProfile"))s.Detailed=c.IsChecked==true;else if(c==C("Stripes"))s.Stripes=c.IsChecked==true;else s.Reserve=c.IsChecked==true;Refresh(true);}};
        }
        ActionFor("Edit",()=>Show(1)); ActionFor("Reset",()=>Choose(0));
        ActionFor("UndoVideo",delegate{
            if(!running&&s.CanUndo){s.UndoVideo();ShowGroup(category);Refresh(true);}
        });
        ActionFor("Pick",PickGame);ActionFor("Run",Run);
        var cacheMode=Find<ComboBox>("CacheMode");
        cacheMode.ItemsSource=Tuning.All[CacheIndex].Items;
        cacheMode.SelectionChanged+=delegate{
            if(updating||running||cacheMode.SelectedIndex<0||s.Tune.Pick[CacheIndex]==cacheMode.SelectedIndex)return;
            s.Tune.Pick[CacheIndex]=cacheMode.SelectedIndex;
            ShowGroup(category);Refresh(true);
        };
        ActionFor("Preload",delegate{if(!running&&!preview)StartSession(true);});
        ActionFor("BrowseSaves",()=>Browse(Path.Combine(s.Data,"saves")));
        ActionFor("BrowseCopies",()=>Browse(s.Copies));ActionFor("BrowseLogs",()=>Browse(s.Logs));
        ActionFor("Backup",delegate{string dst=s.Backup();FillData();T("SaveInfo").Text="Копия сохранена  ·  "+Path.GetFileName(dst);});
        timer.Tick+=delegate{Poll();};
        w.Closing+=(o,e)=>{
            if(running && MessageBox.Show(w,"Игра продолжит работу. Автоматический отчёт за этот сеанс не будет создан. Закрыть лаунчер?","Samogon",MessageBoxButton.YesNo,MessageBoxImage.Question,MessageBoxResult.No)!=MessageBoxResult.Yes)e.Cancel=true;
        };
        SetupHarbor();
        updating=false;Show(0);Refresh(false);
        if(test)Hardware(true); else ThreadPool.QueueUserWorkItem(delegate{Hardware(false);});
    }
    void ShowGroup(int group){
        category=group;
        Find<Border>("PilotCard").Visibility=group==2?Visibility.Visible:Visibility.Collapsed;
        var panel=Find<Panel>("Details");
        panel.Children.Clear();
        for(int i=0;i<tabs.Length;i++)tabs[i].Tag=i==group?"active":"";
        foreach(var d in Tuning.GroupsData[group]){
            int k=Array.IndexOf(Tuning.All,d);
            var col=new StackPanel{Margin=new Thickness(7,12,7,0),ToolTip=d.Hint};
            col.Children.Add(new TextBlock{Text=d.Label,FontSize=13,Foreground=Color("#BFC8D6"),Margin=new Thickness(0,0,0,6),TextWrapping=TextWrapping.Wrap});
            var cb=new ComboBox{ItemsSource=d.Items,SelectedIndex=s.Tune.Pick[k],FontSize=13.5,MinHeight=36};
            cb.SelectionChanged+=delegate{if(!updating&&cb.SelectedIndex>=0){s.Tune.Pick[k]=cb.SelectedIndex;Refresh(true);}};
            col.Children.Add(cb);panel.Children.Add(col);
        }
        T("TuningNote").Text=Tuning.Notes[group];
        Find<ScrollViewer>("Scroll").ScrollToHome();
    }
    static string Machine(string type,string field) {
        string fallback="";
        try {using(var q=new ManagementObjectSearcher("SELECT "+field+" FROM "+type))
        using(var rows=q.Get())foreach(ManagementObject row in rows){using(row){
            var v=Convert.ToString(row[field]).Trim();
            if(type!="Win32_VideoController"||Regex.IsMatch(v,"GeForce|Radeon RX|Quadro|Arc A",RegexOptions.IgnoreCase))return v;
            if(fallback==""||!Regex.IsMatch(v,"virtual|remote|mirror",RegexOptions.IgnoreCase))fallback=v;
        }}}
        catch{}return fallback;
    }
    void Hardware(bool sync) {
        string gpu=Machine("Win32_VideoController","Name").Replace("NVIDIA GeForce ","GeForce ");
        string cpu=Regex.Replace(Machine("Win32_Processor","Name"),@"(\s+\d+-Core Processor| CPU @.*| w/.*)$","").Trim();
        double ram;double.TryParse(Machine("Win32_ComputerSystem","TotalPhysicalMemory"),out ram);
        Action show=delegate {
            T("GpuName").Text=gpu.Length>0?gpu:"Графика DX12";T("CpuName").Text=cpu.Length>0?cpu:"Windows x64";
            T("Ram").Text=(ram>0?Math.Round(ram/1073741824.0)+" ГБ   ·   ":"")+Environment.ProcessorCount+" потоков";
        };
        if(sync)show();else if(!w.Dispatcher.HasShutdownStarted)w.Dispatcher.BeginInvoke(show);
    }
    void Show(int index) {
        for(int i=0;i<pages.Length;i++){Find<FrameworkElement>(pages[i]).Visibility=i==index?Visibility.Visible:Visibility.Collapsed;nav[i].Tag=i==index?"active":"";}
        T("PageTitle").Text=labels[index];
        Find<ScrollViewer>("Scroll").ScrollToHome();
        if(index==3)FillData();
        if(index==StatsIndex)OpenStatistics();
        if(index==0 && running)ShowLive();
    }
    void RefreshSaves() {
        string data=s.Data, saves=Path.Combine(data,"saves");
        B("Backup").IsEnabled=false;
        B("BrowseSaves").IsEnabled=Directory.Exists(saves); B("BrowseCopies").IsEnabled=Directory.Exists(s.Copies);
        try {
            bool saved=Session.HasFiles(saves), stored=Session.HasFiles(Path.Combine(data,"storage"));
            T("SaveInfo").Text=saved?"В папке сохранений есть файлы. Копия также включает локальное хранилище игры.":
                stored?"Пока есть только локальные данные. В папке сохранений ещё нет файлов.":"Игра пока не записала данные для копирования.";
            B("Backup").IsEnabled=!running && (saved||stored);
        }catch(IOException){T("SaveInfo").Text="Не удалось проверить папки сохранений.";}
        catch(UnauthorizedAccessException){T("SaveInfo").Text="Нет доступа к папкам сохранений.";}
    }
    void FillData() {
        RefreshSaves();
        T("CacheInfo").Text=s.CacheCount();
        bool available=s.CanPreload;
        var problem=s.Problem();
        var cache=Find<ComboBox>("CacheMode");
        cache.IsEnabled=!running;
        cache.SelectedIndex=s.Tune.Pick[CacheIndex];
        bool local=cache.SelectedIndex>0;
        bool full=cache.SelectedIndex==2;
        T("LocalSpace").Text=!local?"Все данные остаются рядом с движком.":
            s.Plan().EnvironmentVariables["SAMOGON_SHADER_DIR"]==null?"Быстрый кэш недоступен. Используется папка игры. Проверьте, есть ли 8 ГиБ на системном диске.":
            full?"Шейдеры до 2 ГиБ, эффекты до 3 ГиБ. Первое копирование с HDD может занять 15 минут и дольше. Если часть эффектов повреждена, движок откроется повторно.":
            "До 2 ГиБ на системном диске для быстрого чтения шейдеров.";
        B("Preload").IsEnabled=!running&&available&&problem==null;
        T("WarmNote").Text=running?(preloading?"Ход прогрева виден в разделе «Запуск».":"Сначала закройте игру."):
            problem??(!available?"После первой игры здесь можно будет заранее подготовить встреченные эффекты.":
            "Заранее подготовить знакомые эффекты. Движок откроется и закроется сам. Сохранения и последний отчёт останутся на месте.");
        T("Report").Text=File.Exists(s.Report)?File.ReadAllText(s.Report,Encoding.UTF8):"После выхода из игры здесь появятся базовый FPS, расход видеопамяти и задержки при подготовке шейдеров.";
    }
    void Browse(string dir) {
        if(!Directory.Exists(dir))throw new IOException("Эта папка ещё не создана.");
        Process.Start(new ProcessStartInfo(dir){UseShellExecute=true});
    }
    void PickGame() {
        var dlg=new OpenFileDialog{Title="Основной файл игры", Filter="Приложение Windows (*.exe)|*.exe",CheckFileExists=true};
        if(dlg.ShowDialog(w)!=true)return;
        if(!Session.ValidExe(dlg.FileName))throw new IOException("Выберите основной 64-разрядный файл игры.");
        s.Game=dlg.FileName; Refresh(true);
    }
    void Choose(int n) {if(!running){s.Preset(n);ShowGroup(category);Refresh(true);}}
    void Refresh(bool persist) {
        updating=true;
        try {
            int match=s.Matching, scale=s.Pick[0];
            Find<Border>("UndoCard").Visibility=s.CanUndo?Visibility.Visible:Visibility.Collapsed;
            B("UndoVideo").IsEnabled=!running&&s.CanUndo;
            for(int i=0;i<profiles.Length;i++){
                profiles[i].Tag=match==i?"active":"";
                ((DockPanel)((StackPanel)profiles[i].Content).Children[0]).Children[0].Visibility=match==i?Visibility.Visible:Visibility.Hidden;
                profiles[i].IsEnabled=!running;
            }
            for(int i=0;i<fields.Length;i++)fields[i].SelectedIndex=s.Pick[i];
            C("Reserve").IsChecked=C("Reserve2").IsChecked=s.Reserve;C("GpuProfile").IsChecked=s.Detailed;C("Stripes").IsChecked=s.Stripes;
            C("Reserve").IsEnabled=Find<Panel>("Advanced").IsEnabled=Find<Panel>("Graphics").IsEnabled=B("Pick").IsEnabled=!running;
            fields[6].IsEnabled=!s.Reserve;
            if(s.Reserve)fields[6].SelectedIndex=0;
            if(running)B("Backup").IsEnabled=B("Preload").IsEnabled=false;
            else if(Find<StackPanel>("Data").Visibility==Visibility.Visible)FillData();
            string mode=match<0?"Свой профиль":Session.Names[match];
            string gen=GenerationLabel();
            ProfileHero(mode,gen,false);
            T("ImageNote").Text=Session.Sizes[scale]+(s.LowPost?" → 1280 × 720":"")+" → 1920 × 1080. "+(s.Cubic?"Кубический фильтр Catmull–Rom. ":"Апскейлер ChanceScale FAST. ")+
                (s.Adaptive?"ChanceFrame выбирает множитель по базовому FPS. Ориентир можно менять в «Параметрах» и по F10.":
                s.Pick[1]==1||s.Pick[1]==2?"ChanceFrame экспериментальный. При шлейфах попробуйте MVFG.":"Генерация не повышает частоту расчёта игры.");
            T("GamePath").Text=preview?"Выбран 64-разрядный файл игры":(String.IsNullOrWhiteSpace(s.Game)?"Укажите основной EXE-файл":s.Game);
            T("GamePath").ToolTip=preview?null:s.Game;
            var err=s.Problem();
            T("State").ToolTip=err;
            T("State").Text=preloading?"Прогрев шейдеров":running?"Игра запущена":(err??"Всё готово");
            Find<System.Windows.Shapes.Ellipse>("StateDot").Fill=Color(err==null?"#68DAB2":"#FFB36B");
            T("FooterTitle").Text=preloading?"Прогрев шейдеров":running?"Игра запущена":(err??mode+"   ·   "+Session.Sizes[scale]);
            T("FooterText").Text=preloading?WarmSummary():running?live.Summary:(err==null?gen+"    /    "+(s.Reserve?"Резерв для системы":"Цель "+Session.Options[6][s.Pick[6]])+"    /    "+Session.Options[2][s.Pick[2]]:"Проверьте папку Samogon и путь к игре.");
            Find<Border>("LivePanel").Visibility=running?Visibility.Visible:Visibility.Collapsed;
            Find<StackPanel>("LaunchOptions").Visibility=running?Visibility.Collapsed:Visibility.Visible;
            C("Effects").IsChecked=s.Effects;
            T("KeysLabel").Text=running&&!preloading?"Настройки в игре":"Меню в игре";
            B("KeysHelp").ToolTip=running&&!preloading?"F10 открывает меню прямо в игре":"Как открыть настройки в окне игры";
            if(keys)KeyText();
            Layout();
            ShowStopButton(err==null);
            Find<System.Windows.Shapes.Path>("PlayIcon").Visibility=running?Visibility.Collapsed:Visibility.Visible;
            if(persist&&!preview)s.Save();
        }finally{updating=false;}
    }
    // Prefer the launch-specific suspend signal. Older engines fall back
    // to WM_CLOSE on the direct AURA child's presenter window only.
    bool CloseWindow(Process shell){
        if(shell.HasExited||shell!=proc)return false;
        const uint WM_CLOSE=0x0010;
        var beforeQuery=DateTime.UtcNow;
        using(var query=new ManagementObjectSearcher("SELECT ProcessId,ParentProcessId FROM Win32_Process WHERE Name='aura.exe' AND ParentProcessId="+shell.Id))
        using(var rows=query.Get()){
            if(rows.Count!=1)return false;
            foreach(ManagementObject row in rows)using(row)
            using(var game=Process.GetProcessById(Convert.ToInt32(row["ProcessId"]))){
                if(game.HasExited||!s.IsGameChild(shell.Id,Convert.ToInt32(row["ParentProcessId"]),
                    shell.StartTime.ToUniversalTime(),game.StartTime.ToUniversalTime(),beforeQuery,game.MainModule.FileName))return false;
                IntPtr hwnd=IntPtr.Zero;
                uint pid;
                while((hwnd=FindWindowEx(IntPtr.Zero,hwnd,"larp",null))!=IntPtr.Zero){
                    if(GetWindowThreadProcessId(hwnd,out pid)==0||pid!=game.Id)continue;
                    return !shell.HasExited&&!game.HasExited&&GetWindowThreadProcessId(hwnd,out pid)!=0&&pid==game.Id
                        &&PostMessage(hwnd,WM_CLOSE,IntPtr.Zero,IntPtr.Zero);
                }
            }
        }
        return false;
    }
    void ShowStopButton(bool launchable) {
        B("Run").IsEnabled=running?stop==null:launchable;
        T("PlayLabel").Text=stop!=null?"Завершение…":preloading?"Остановить":running?"Закрыть игру":"Запустить";
    }
    void SendStop(){
        if(stop==null||proc==null||proc.HasExited)return;
        double now=elapsed.Elapsed.TotalSeconds;
        stop.Poll(closeId,now,delegate{
            try{return CloseWindow(proc);}
            catch(ManagementException){return false;}
            catch(System.ComponentModel.Win32Exception){return false;}
            catch(InvalidOperationException){return false;}
            catch(UnauthorizedAccessException){return false;}
            catch(ArgumentException){return false;}
        });
        if(preloading&&stop.Delivered)warmCancel=true;
        if(stop.RetryAllowed(now)){
            stop=null;stopMissed=true;
            ShowStopButton(true);
        }
    }
    void Run(){
        if(preview)return;
        if(running){
            var shell=proc;
            if(stop!=null)return;
            if(MessageBox.Show(w,preloading?"Остановить прогрев? Часть эффектов придётся подготовить при запуске.":"Закрыть игру? Несохранённый прогресс может быть потерян.","Samogon",
                MessageBoxButton.YesNo,MessageBoxImage.Question,MessageBoxResult.No)!=MessageBoxResult.Yes)return;
            if(shell!=proc||shell.HasExited)return;
            stopMissed=false;
            stop=new Session.PendingStop(closeId,elapsed.Elapsed.TotalSeconds);
            ShowStopButton(true);
            SendStop();
            ShowLive();
            return;
        }
        StartSession(false);
    }
    void StartSession(bool warm,bool repair=false){
        string msg=s.Problem();if(msg!=null)throw new IOException(msg);
        if(warm&&!s.CanPreload)throw new IOException("Сначала запустите игру, чтобы собрать список эффектов.");
        if(s.Running())throw new IOException("Игра уже запущена из этого пакета.");
        if(warm)Directory.CreateDirectory(s.WarmData);
        else s.Save();
        var plan=warm?s.PreloadPlan():s.Plan();
        var ticket=warm?null:new Session.RestartTicket(plan.EnvironmentVariables[Session.CloseId]);
        try{proc=s.Launch(plan,warm);}
        catch{if(ticket!=null)ticket.Dispose();throw;}
        restartTicket=ticket;
        if(!warm){reportGeneration++;NewLog();}
        preloading=warm;repairing=warm&&repair;warmCancel=false;stop=null;stopMissed=false;
        closeId=plan.EnvironmentVariables[Session.CloseId];
        live=new LiveProgress();elapsed.Restart();running=true;
        Refresh(false);Show(0);timer.Start();
        if(!warm)w.WindowState=WindowState.Minimized;
    }
    string WarmSummary(){
        if(warmCancel)return "Ожидаем остановки прогрева…";
        if(live.Scanning)return live.Summary;
        if(live.Blocks>=0)return "Копируем эффекты на системный диск…";
        if(live.Writing)return live.SavingIndex?"Проверяем завершение записи…":"Дожидаемся записи файлов на диск…";
        if(repairing)return "Повторно проверяем пропущенные эффекты…";
        return live.Phase==LiveProgress.Stage.Menu?"Записываем готовые данные в кэш…":"Движок закроется автоматически.";
    }
    static readonly Brush NormalMeter=Color("#67D7AC");
    static readonly Brush HighMeter=Color("#FF986F");
    static readonly Brush AlertMeter=Color("#FF737E");
    void Gauge(string name,string value,double fraction,Brush tint) {
        T(name+"Level").Text=value;
        var fill=Find<Border>(name+"Fill");
        fraction=Math.Max(0,Math.Min(1,fraction));
        var scale=fill.RenderTransform as ScaleTransform;
        if(scale==null || scale.IsFrozen)fill.RenderTransform=new ScaleTransform(fraction,1);
        else if(scale.ScaleX!=fraction)scale.ScaleX=fraction;
        if(fill.Background!=tint)fill.Background=tint;
    }
    string GenerationLabel(){return s.Adaptive?"Авто до "+(s.Pick[1]+1)+"×":Session.Options[1][s.Pick[1]];}
    void ProfileHero(string mode,string gen,bool launch){
        string up=s.Cubic?"Catmull–Rom":"ChanceScale";
        T("HeroMode").Text=(launch?"ПРИ ЗАПУСКЕ   /   ":"")+mode.ToUpperInvariant();
        T("HeroSize").Text=Session.Height[s.Pick[0]]+"p → 1080p";
        T("HeroSub").Text=up+"  ·  "+gen+(s.LowPost?"  ·  Эффекты 720p":"");
    }
    void LiveHero(double now){
        string size=live.InputSize(now);
        if(size!="") {
            T("HeroMode").Text="РЕНДЕР В ИГРЕ";
            T("HeroSize").Text=size;
            T("HeroSub").Text=live.Method(now);
        }else{
            int match=s.Matching;
            ProfileHero(match<0?"Свой профиль":Session.Names[match],GenerationLabel(),!preloading);
        }
        string info=live.Detail(now);
        T("ValueB").ToolTip=info==""?null:info;
    }
    void ShowLive(){
        if(!running||w.WindowState==WindowState.Minimized)return;
        var time=elapsed.Elapsed;
        string title=preloading?(warmCancel?"Завершение":live.Blocks>=0?"Копирование эффектов":live.Phase==LiveProgress.Stage.Menu?"Запись кэша":"Прогрев шейдеров"):live.Title;
        if(preloading&&repairing&&!warmCancel)title="Восстановление кэша";
        if(preloading&&live.Scanning&&!warmCancel)title=live.Title;
        if(preloading&&live.Writing&&!warmCancel)title=live.SavingIndex?"Завершение записи":"Запись кэша";
        bool home=Find<StackPanel>("Home").Visibility==Visibility.Visible;
        T("State").Text=preloading?"Прогрев шейдеров":"Движок запущен";
        T("FooterTitle").Text=home&&!preloading?"Текущий сеанс":title;
        T("FooterText").Text=preloading?WarmSummary():live.Summary;
        if(stopMissed)T("FooterTitle").Text="Можно повторить запрос остановки";
        if(stop!=null){
            title=preloading?"Остановка прогрева":"Закрытие игры";
            T("State").Text="Завершение";
            T("FooterTitle").Text=title;
            T("FooterText").Text=stop.Delivered?"Запрос отправлен. Ждём завершения.":"Ждём готовности движка. Запрос отправится автоматически.";
        }
        if(!home){PaintHistory();return;}
        B("OpenStats").Visibility=!preloading&&live.History.Count>0&&stop==null?Visibility.Visible:Visibility.Collapsed;
        T("LiveTime").Text=time.ToString(time.TotalHours>=1?@"h\:mm\:ss":@"mm\:ss");
        T("LiveTitle").Text=title;
        LiveHero(time.TotalSeconds);
        var values=live.Stats(time.TotalSeconds);
        T("MetricA").Text=values[0];T("ValueA").Text=values[1];
        T("MetricB").Text=values[2];T("ValueB").Text=values[3];
        T("MetricC").Text=values[4];T("ValueC").Text=values[5];
        T("LiveHint").Text=!preloading||live.Scanning?live.Hint(time.TotalSeconds):live.Writing?
            "Шейдеры подготовлены. Ждём записи файлов и стартового архива. Время зависит от скорости диска.":repairing?
            "Некоторые эффекты не прошли проверку. Движок один раз пересоберёт их и обновит копию.":
            "Идёт подготовка ранее встреченных эффектов. Игра использует отдельную папку данных.";
        bool show=!preloading && stop==null && live.HaveCounters(time.TotalSeconds);
        Find<FrameworkElement>("Gauges").Visibility=show?Visibility.Visible:Visibility.Collapsed;
        if(show){
            double vram=live.Budget>0?(double)live.LocalUsed/live.Budget:0;
            Gauge("GPU",live.Busy>=0?live.Busy+" %":"—",live.Busy/100.0,live.Busy>=97?HighMeter:NormalMeter);
            Gauge("VRAM",live.VramText,vram,vram>1?AlertMeter:vram>=.95?HighMeter:NormalMeter);
            Gauge("Lag",live.StallText,live.Longest/100.0,live.Longest>=250?AlertMeter:live.Longest>=100?HighMeter:NormalMeter);
        }
        var track=Find<Grid>("LiveTrack");
        track.Visibility=live.Fraction>=0?Visibility.Visible:Visibility.Collapsed;
        if(live.Fraction>=0){
            var fill=Find<Border>("LiveFill");
            var scale=fill.RenderTransform as ScaleTransform;
            if(scale==null || scale.IsFrozen)fill.RenderTransform=new ScaleTransform(live.Fraction,1);
            else if(scale.ScaleX!=live.Fraction)scale.ScaleX=live.Fraction;
        }
    }
    void Poll(){
        if(!running)return;
        if(proc.HasExited){
            bool blockRepair=repairing||stop!=null||stopMissed;
            timer.Stop();
            int exit=proc.ExitCode;
            bool restart=restartTicket!=null&&restartTicket.Take(closeId,exit,blockRepair||preloading);
            restartTicket=null;
            proc.Dispose();proc=null;closeId=null;stop=null;stopMissed=false;
            bool warm=preloading;
            if(!warm)KeepGraph();
            running=preloading=false;elapsed.Stop();live=null;Refresh(false);
            if(restart){
                // F10 already confirmed the restart. All settings from the previous
                // launch are read afresh, with a new close token and a new log.
                try {StartSession(false);}
                catch{
                    if(w.WindowState==WindowState.Minimized)w.WindowState=WindowState.Normal;
                    throw;
                }
                return;
            }
            if(w.WindowState==WindowState.Minimized)w.WindowState=WindowState.Normal;
            if(Find<StackPanel>("Statistics").Visibility==Visibility.Visible)OpenStatistics();
            if(warm){
                bool retry;
                var result=s.PreloadStatus(exit,warmCancel,blockRepair,out retry);
                if(retry && s.Tune.Pick[CacheIndex]==2 && s.Plan().EnvironmentVariables["SAMOGON_SHADER_DIR"]!=null){
                    StartSession(true,true);
                    ShowLive();
                    return;
                }
                Show(3);
                T("FooterTitle").Text=result;
                T("FooterText").Text="Журнал прогрева   ·   preload.log";
                T("WarmNote").Text=result+". Последний отчёт об игре сохранён.";
                return;
            }
            T("FooterTitle").Text=exit==0?"Игра закрыта":"Игра завершилась с кодом "+exit;
            T("FooterText").Text="Подготовка отчёта на вкладке «Данные»…";
            int generation=reportGeneration;
            FileStream source;
            try {source=s.PinReport();}
            catch(IOException){T("FooterText").Text="Не удалось открыть журнал игры.";return;}
            catch(UnauthorizedAccessException){T("FooterText").Text="Нет доступа к журналу игры.";return;}
            ThreadPool.QueueUserWorkItem(delegate{
                string report=null;
                try {using(source)report=s.BuildReport(source);}
                catch(Exception){/* Fall back to the original log. */}
                if(!w.Dispatcher.HasShutdownStarted)w.Dispatcher.BeginInvoke((Action)delegate{
                    if(reportGeneration!=generation)return;
                    bool ok=false;
                    try{ok=s.PublishReport(report,generation,reportGeneration);}
                    catch(IOException){}catch(UnauthorizedAccessException){}
                    if(!running){
                        FillData();
                        T("FooterText").Text=ok?"Отчёт доступен на вкладке «Данные».":"Проверьте play.log в папке журналов.";
                    }
                });
            });
            return;
        }
        SendStop();
        try {live.Read(preloading?s.WarmLog:s.Log,elapsed.Elapsed.TotalSeconds);}
        catch(IOException){}catch(UnauthorizedAccessException){}
        ShowLive();
    }
    void Snapshot(string dest,string name){
        w.UpdateLayout();
        var area=(FrameworkElement)w.Content;
        var image=new RenderTargetBitmap((int)area.ActualWidth,(int)area.ActualHeight,96,96,PixelFormats.Pbgra32);
        image.Render(area);
        var png=new PngBitmapEncoder();png.Frames.Add(BitmapFrame.Create(image));
        using(var f=File.Create(Path.Combine(dest,name+".png")))png.Save(f);
    }
    void Preview(string dest){
        Directory.CreateDirectory(dest);
        s.UndoVideo();
        w.ShowInTaskbar=false;w.ShowActivated=false;w.WindowStartupLocation=WindowStartupLocation.Manual;w.Left=-12000;w.Top=-12000;w.Show();
        for(int i=0;i<128;i++){
            bool active=Harbor.Visible((i&1)!=0,(i&2)!=0,(i&4)!=0,(i&8)!=0,(i&16)!=0,(i&32)!=0,(i&64)!=0);
            if(active!=(i==47))throw new Exception("Animation visibility mismatch");
        }
        for(int j=0;j<2;j++){
            w.Width=j==0?1150:878; w.Height=j==0?785:610;
            for(int i=0;i<pages.Length+2;i++) {
                Show(i<pages.Length?i:2);
                if(i==2||i>=pages.Length)ShowGroup(i==2?0:i-pages.Length+1);
                string page=i<pages.Length?pages[i]:(i==pages.Length?"Memory":"Input");
                Snapshot(dest,page+j);
                if(i==3){
                    var cache=Find<ComboBox>("CacheMode");
                    int saved=cache.SelectedIndex;
                    cache.SelectedIndex=2;
                    if(s.Plan().EnvironmentVariables["SAMOGON_PSO_STORE"]!="local")throw new Exception("Archive option");
                    Snapshot(dest,"Cache"+j);
                    cache.SelectedIndex=saved;
                }
                if(i==0){
                    harbor.Paint(14.1);Snapshot(dest,"Lights"+j);
                    int post=Array.FindIndex(Tuning.All,k=>k.Key=="SAMOGON_COMPOSITE");
                    int savedPost=s.Tune.Pick[post], size=s.Pick[0], frames=s.Pick[1];
                    s.Tune.Pick[post]=1;s.Pick[0]=0;s.Pick[1]=1;Refresh(false);
                    if(!s.LowPost || !T("HeroSub").Text.Contains("720p"))throw new Exception("Post-processing summary");
                    Snapshot(dest,"Post"+j);
                    s.Tune.Pick[post]=savedPost;s.Pick[0]=size;s.Pick[1]=frames;Refresh(false);
                    B("KeysHelp").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    if(!keys || harbor.Active || B("BindingsOpen").IsVisible || B("KeysOpen").IsVisible)throw new Exception("Launcher help");
                    Snapshot(dest,"F10-"+j);
                    bool edit=C("MenuEdit").IsChecked==true;
                    for(int t=0;t<2;t++){
                        C("MenuEdit").IsChecked=t==0?!edit:edit;
                        C("MenuEdit").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                        if(s.Plan().EnvironmentVariables["SAMOGON_MENU"]!=(C("MenuEdit").IsChecked==true?"1":"0"))throw new Exception("Menu choice");
                    }
                    B("KeysClose").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    if(keys)throw new Exception("Launcher help close");
                }
            }
            // Synthetic snapshots exercise both widths without launching the title.
            // Exercise the new profile and real undo button in both window sizes.
            var before=s.Pick.ToArray();
            var advanced=s.Tune.Pick.ToArray();
            s.Pick[0]=4;var expected=s.Pick.ToArray();
            Show(0);profiles[Session.GTX].RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if(s.Matching!=Session.GTX || !s.CanUndo)throw new Exception("Card profile");
            Snapshot(dest,"GTX"+j);
            profiles[Session.Turbo].RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if(s.Matching!=Session.Turbo || !s.CanUndo || T("HeroSize").Text!="448p → 1080p")throw new Exception("Turbo");
            Snapshot(dest,"Turbo"+j);Show(1);Snapshot(dest,"Undo"+j);
            B("UndoVideo").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if(s.CanUndo || !s.Pick.SequenceEqual(expected) || !s.Tune.Pick.SequenceEqual(advanced))throw new Exception("Undo card profile");
            s.Pick=before;
            live=new LiveProgress();running=true;Refresh(false);Show(0);
            live.Feed("in earlier runs are queued listed=12000 queued=12000 quad_mask_variants=200\n"+
                "host: 30.0 fps, 33.3 ms/frame (copies), 14 draws/frame (4700 being made)\n",0);
            ShowLive();Snapshot(dest,"Warmup"+j);
            preloading=true;Refresh(false);ShowLive();
            if(B("Preload").IsEnabled || !B("Run").IsEnabled || T("PlayLabel").Text!="Остановить" || T("LiveTitle").Text!="Прогрев шейдеров")
                throw new Exception("Preload controls");
            Snapshot(dest,"Preload"+j);
            repairing=true;ShowLive();
            if(T("LiveTitle").Text!="Восстановление кэша" || !T("LiveHint").Text.Contains("один раз"))throw new Exception("Recovery status");
            Snapshot(dest,"Recovery"+j);repairing=false;
            stop=new Session.PendingStop(Guid.NewGuid().ToString("N"),0);
            Refresh(false);ShowLive();
            if(B("Run").IsEnabled || !T("FooterText").Text.Contains("автоматически"))throw new Exception("Stop queued");
            Snapshot(dest,"EarlyStop"+j);
            stop=null;Refresh(false);ShowLive();
            var prior=live;live=new LiveProgress();
            live.Feed("Samogon: PSO writer pending=7311 total=18803 failed=0\n",0);
            ShowLive();
            if(T("LiveTitle").Text!="Запись кэша" || !live.Writing || live.Fraction<=0)throw new Exception("Writer progress");
            Snapshot(dest,"Writer"+j);
            live.Feed("Samogon: local PSO copy shards=128 total=256 mib=1221 entries=42000\n",0);
            ShowLive();Snapshot(dest,"LocalCopy"+j);live=prior;
            KeySheet(true);
            if(B("KeysOpen").IsVisible || B("BindingsOpen").IsVisible)throw new Exception("No menu during preload");
            KeySheet(false);preloading=false;Refresh(false);ShowLive();
            if(harbor.Active || C("MenuEdit").IsEnabled && keys)throw new Exception("Running state");
            live.Feed("every queued one is made, the title gets its input made=12200\n"+
                "host: 30.0 fps, 33.3 ms/frame (copies), 14 draws/frame (2500 being made)\n",0);
            ShowLive();Snapshot(dest,"World"+j);
            live.Feed("render phases are built\nChanceScale: pass recorded for these sizes render=960x544 output=1280x720 stretch_only=false path=\"cubic (Catmull-Rom, no model)\"\nhost: times between presents over 102 frames: shortest 27.1 ms, longest 132.4; ge100ms=2 ge250ms=0 ge1000ms=0\n"+
                "host: 20.0 fps, 50.0 ms/frame (copies), 3000 draws/frame (0 being made), the card about 99% busy\n"+
                "host:   card memory, the system's count: the card's own in use 4620 MB of a budget of 5006 MB\n"+
                "host: ChanceFrame: 40.0 Present calls/s, 20.0 title frames/s (all results)\n"+
                "Samogon ChanceFrame: selected multipliers on input frames single=2 double=95 triple=2 seeded=1 target=30\n",0);
            ShowLive();Snapshot(dest,"Game"+j);
            if(T("HeroSize").Text!="960 × 544"||!T("HeroSub").Text.Contains("1280 × 720")||T("ValueB").Text!="1× / 2× / 3×"||T("ValueB").ToolTip==null)
                throw new Exception("Live graphics status");
            if(!Find<FrameworkElement>("Gauges").IsVisible || T("GPULevel").Text!="99 %" || !T("LagLevel").Text.Contains("×2"))throw new Exception("Live counters");
            B("KeysHelp").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if(!keys || !B("KeysOpen").IsVisible || !B("BindingsOpen").IsVisible || C("MenuEdit").IsVisible)throw new Exception("In-game command");
            B("BindingsOpen").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if(!keys || !running || stop!=null)throw new Exception("Preview must not signal a live command");
            Snapshot(dest,"Open-"+j);KeySheet(false);
            if(!B("Run").IsEnabled||T("PlayLabel").Text!="Закрыть игру")throw new Exception("Close button unavailable");
            for(int i=1;i<=38;i++){
                string fps=(23.5+Math.Sin(i*0.42)*2.1+Math.Cos(i*1.72)*1.3+(i>30?2.5:0)).ToString("F1",System.Globalization.CultureInfo.InvariantCulture);
                live.Feed("host: times between presents over 114 frames: shortest 27.1 ms, longest 81.7; ge100ms=0\n"+
                    "host: "+fps+" fps, 42.0 ms/frame (copies), 3000 draws/frame (0 being made), the card about 98% busy\n"+
                    "host:   card memory, the system's count: the card's own in use 4688 MB of a budget of 5006 MB\n"+
                    "Samogon memory: card_mib=3840 stream_mib=506 textures_mib=714 geometry_mib=440 copies_mib=652 bind_mib=75 ray_mib=0 alias_mib=466 framegen_mib=58 fed_mib=174 free_card=743 free_stream=357 kept_mips=57 copies_pc_mib=11\n"+
                    "Samogon PSO: reads=4 wait_ms="+(i*2)+".30 local=8\n",0);
            }
            ShowLive();
            if(!B("OpenStats").IsVisible)throw new Exception("Live statistics button");
            B("OpenStats").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Snapshot(dest,"StatsLive"+j);
            if(T("ActualWait").Text!="2 мс"||!T("EngineAmount").Text.Contains("840")||!T("AboveTarget").Text.Contains("39")||
                Find<Canvas>("FpsTrace").Children.Count<40||amounts[5].Text!="785 МиБ")throw new Exception("Statistics and resource bar");
            Find<ScrollViewer>("Scroll").ScrollToBottom();
            if(B("HintLink").IsVisible || T("HintScope").Text.Length==0)throw new Exception("Advice while running");
            Snapshot(dest,"StatsPools"+j);
            savedStats=live.History;running=false;live=null;Refresh(false);
            Show(StatsIndex);Snapshot(dest,"StatsLast"+j);
            if(T("SampleState").Text!="Последний сеанс")throw new Exception("History after closing");
            savedStats.Latest.Used=5400;savedStats.Latest.Budget=5006;chartVersion=-1;
            PaintHistory();Find<ScrollViewer>("Scroll").ScrollToBottom();
            Snapshot(dest,"StatsAdvice"+j);
            if(!T("HintText").Text.Contains("394")||!B("HintLink").IsVisible)throw new Exception("VRAM advice");
            B("HintLink").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if(!Find<StackPanel>("Graphics").IsVisible)throw new Exception("Advice navigation");
            NewLog();Show(0);
        }
        for(int i=0;i<profiles.Length;i++) {
            profiles[i].RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if(s.Matching!=i)throw new Exception("Profile mismatch");
            if(s.Plan().EnvironmentVariables["LARP_UPSCALER_SCALE"]!=s.RenderScale)throw new Exception("Scale mismatch");
        }
        s.UndoVideo();
        nav[2].RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        foreach(var tab in tabs){
            tab.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            int j=0;
            foreach(StackPanel col in Find<Panel>("Details").Children){
                var cb=(ComboBox)col.Children[1];
                int idx=Array.IndexOf(Tuning.All,Tuning.GroupsData[category][j++]);
                cb.SelectedIndex=cb.Items.Count-1;
                if(s.Tune.Pick[idx]!=cb.SelectedIndex)throw new Exception("Widget mismatch");
            }
            B("ResetGroup").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            if(Tuning.GroupsData[category].Any(k=>s.Tune.Pick[Array.IndexOf(Tuning.All,k)]!=0))throw new Exception("Reset mismatch");
        }
        C("Stripes").IsChecked=true;C("Stripes").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        if(s.Plan().EnvironmentVariables["LARP_SDR_STRIPES"]!="1")throw new Exception("Filter mismatch");
        if(s.Problem()==null&&!B("Run").IsEnabled)throw new Exception("Run button unavailable");
        w.Close();
    }
}
}
