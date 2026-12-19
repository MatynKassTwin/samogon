using System;
using System.IO;
using System.Globalization;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Samogon {
internal sealed partial class App {
    const int StatsIndex=5;
    static readonly CultureInfo Russian=CultureInfo.GetCultureInfo("ru-RU");
    static readonly string[] ResourceNames={
        "Подгружаемые текстуры","Другие текстуры","Геометрия","Копии данных","Резерв в блоках","Прочие буферы"
    };
    static readonly string[] ResourceHelp={
        "Детали поверхностей и их уровни качества по мере движения.",
        "Текстуры вне потоковой подгрузки.",
        "Буферы моделей, вершин и индексов.",
        "Копии данных игры, находящиеся на видеокарте.",
        "Место внутри уже выделенных блоков. Движок может его использовать повторно.",
        "В том числе буферы генерации кадров, таблицы и разделяемые ресурсы."
    };
    static readonly Brush[] ResourceColors={Color("#FF9267"),Color("#FFC56B"),Color("#75BFFF"),Color("#65D7B3"),Color("#8894AC"),Color("#B19CF4")};
    readonly TextBlock[] amounts=new TextBlock[ResourceNames.Length];
    SessionHistory savedStats, displayed;
    int chartVersion=-1, request;
    bool readingStats;

    static string Amount(int mib){return mib.ToString("N0",Russian)+" МиБ";}
    static string Rate(double value){return value.ToString("0.#",Russian);}
    static string Millis(double value){
        return value<0?"—":value>=1000?(value/1000).ToString("0.##",Russian)+" с":
            value>0&&value<0.1?"<0,1 мс":Rate(value)+" мс";
    }
    void SetupStatistics(){
        ActionFor("StatsHome",()=>Show(0));
        ActionFor("OpenStats",()=>Show(StatsIndex));
        var bar=Find<Grid>("PoolBar");
        var keys=Find<Panel>("PoolKeys");
        for(int i=0;i<ResourceNames.Length;i++){
            var row=new DockPanel{Margin=new Thickness(0,6,18,0),ToolTip=ResourceHelp[i]};
            var swatch=new Border{Width=9,Height=9,Background=ResourceColors[i],CornerRadius=new CornerRadius(2),Margin=new Thickness(0,0,9,0)};
            row.Children.Add(swatch);
            var amount=amounts[i]=new TextBlock{FontSize=13,FontWeight=FontWeights.SemiBold};
            DockPanel.SetDock(amount,Dock.Right);
            row.Children.Add(amount);
            row.Children.Add(new TextBlock{Text=ResourceNames[i],Foreground=Color("#CDD4DF"),FontSize=13,TextTrimming=TextTrimming.CharacterEllipsis,Margin=new Thickness(0,0,6,0)});
            keys.Children.Add(row);
            bar.ColumnDefinitions.Add(new ColumnDefinition());
            var cell=new Border{Background=ResourceColors[i],BorderBrush=Color("#191D25"),BorderThickness=new Thickness(i==0?0:1,0,0,0)};
            Grid.SetColumn(cell,i);bar.Children.Add(cell);
        }
        Find<Canvas>("FpsTrace").SizeChanged+=delegate{if(displayed!=null)DrawRates(displayed);};
    }
    void NewLog(){
        request++; readingStats=false; savedStats=displayed=null; chartVersion=-1;
    }
    void KeepGraph(){
        if(live==null)return;
        try {live.Read(s.Log,elapsed.Elapsed.TotalSeconds);}
        catch(IOException){}catch(UnauthorizedAccessException){}
        savedStats=live.History.Count==0?null:live.History;
    }
    // Read the previous run only if the page is opened before the next
    // game. A generation prevents an old reader replacing a new session.
    void OpenStatistics(){
        if((!running || preloading) && savedStats==null && !preview && !readingStats){
            string path=s.Log;
            int id=++request;
            readingStats=true;
            ThreadPool.QueueUserWorkItem(delegate{
                SessionHistory found=null;
                try {found=SessionHistory.Recent(path);}
                catch(IOException){}catch(UnauthorizedAccessException){}
                if(!w.Dispatcher.HasShutdownStarted)w.Dispatcher.BeginInvoke((Action)delegate{
                    if(id!=request)return;
                    readingStats=false;savedStats=found??new SessionHistory();
                    PaintHistory();
                });
            });
        }
        PaintHistory();
    }
    void PaintHistory(){
        if(w.WindowState==WindowState.Minimized||Find<StackPanel>("Statistics").Visibility!=Visibility.Visible)return;
        bool playing=running&&!preloading&&live!=null;
        var h=playing?live.History:savedStats;
        bool any=h!=null&&h.Count>0;
        Find<FrameworkElement>("EmptyStats").Visibility=any?Visibility.Collapsed:Visibility.Visible;
        Find<FrameworkElement>("HaveStats").Visibility=any?Visibility.Visible:Visibility.Collapsed;
        if(!any) {
            displayed=null;
            T("EmptyTitle").Text=readingStats?"Читаем журнал…":playing?"Ждём первый замер":"Пока нет игровых замеров";
            T("EmptyNote").Text=playing?"Показатели появятся после загрузки трёхмерной сцены. Прогрев шейдеров и главное меню в график не входят.":
                "После запуска здесь появятся график базового FPS и расход видеопамяти. При следующем открытии Samogon прочитает последний игровой журнал.";
            return;
        }
        T("SampleState").Text=playing?(live.IsLive(elapsed.Elapsed.TotalSeconds)?"Игра запущена":"Ждём кадры игры"):"Последний сеанс";
        if(displayed==h&&chartVersion==h.Version)return;
        displayed=h;chartVersion=h.Version;
        var a=h.Latest;
        T("ActualRate").Text=Rate(a.Rate);
        T("ActualBusy").Text=a.Busy>=0?a.Busy+" %":"—";
        T("ActualWorst").Text=Millis(a.Longest);
        T("ActualWorst").Foreground=a.Longest>=250?AlertMeter:a.Longest>=100?HighMeter:Brushes.White;
        T("ActualWait").Text=Millis(a.Blocked);
        int good=0,bad=0;
        double worst=-1;
        for(int i=0;i<h.Count;i++){
            if(h[i].Rate>=24)good++;
            if(h[i].Slow>0)bad+=h[i].Slow;
            worst=Math.Max(worst,h[i].Longest);
        }
        T("HistoryCaption").Text="Замеров на графике   "+h.Count+(worst<0?"":"    ·    Худший кадр   "+Millis(worst));
        T("HistoryCaption").ToolTip=worst<0?null:"Кадров от 100 мс по доступным данным — "+bad;
        T("AboveTarget").Text="От 24 FPS    "+good+" / "+h.Count;
        bool system=a.Used>=0&&a.Budget>0;
        T("WindowsAmount").Text=system?a.Used.ToString("N0",Russian)+" / "+Amount(a.Budget):"—";
        T("WindowsAmount").Foreground=system&&a.Used>a.Budget?AlertMeter:Brushes.White;
        T("WindowsCaption").Text=!system?"Windows не передала бюджет для этого замера.":
            "Процесс в Windows / бюджет"+(a.Used>a.Budget?"    ·    Превышение на "+Amount(a.Used-a.Budget):
            "    ·    Осталось до бюджета "+Amount(a.Budget-a.Used));
        Find<StackPanel>("PoolBlock").Visibility=a.Pools==null?Visibility.Collapsed:Visibility.Visible;
        T("PoolMissing").Visibility=a.Pools==null?Visibility.Visible:Visibility.Collapsed;
        if(a.Pools!=null) {
            T("EngineAmount").Text=Amount(a.Engine);
            var bar=Find<Grid>("PoolBar");
            for(int i=0;i<amounts.Length;i++){
                bar.ColumnDefinitions[i].Width=new GridLength(a.Pools[i],GridUnitType.Star);
                ((FrameworkElement)bar.Children[i]).ToolTip=ResourceNames[i]+"  ·  "+Amount(a.Pools[i]);
                amounts[i].Text=Amount(a.Pools[i]);
            }
            T("PoolNote").Text="AURA считает свои блоки внутри процесса. Складывать эти два значения не нужно."+
                (a.Kept>0?" В подгружаемых текстурах уже учтено "+Amount(a.Kept)+" кэша.":"")+
                (a.Generation>0?" В прочих буферах — "+Amount(a.Generation)+" генератора.":"");
        }
        DrawRates(h);
    }
    static void Rule(Canvas c,double y,string label,bool target){
        var stroke=target?NormalMeter:Color("#394352");
        var line=new Line{X1=35,X2=c.ActualWidth-5,Y1=y,Y2=y,Stroke=stroke,StrokeThickness=1,Opacity=target?0.65:0.7};
        if(target)line.StrokeDashArray=new DoubleCollection{4,5};
        c.Children.Add(line);
        var text=new TextBlock{Text=label,FontSize=11.5,Foreground=target?NormalMeter:Color("#A3B0C4")};
        Canvas.SetTop(text,y-9);c.Children.Add(text);
    }
    void DrawRates(SessionHistory h){
        var canvas=Find<Canvas>("FpsTrace");
        canvas.Children.Clear();
        double width=canvas.ActualWidth-41,height=canvas.ActualHeight-20;
        if(width<32||height<30||h.Count==0)return;
        double scale=30;
        for(int i=0;i<h.Count;i++)scale=Math.Max(scale,Math.Ceiling(h[i].Rate/6.0)*6);
        Rule(canvas,10,Rate(scale),false);
        if(24*height/scale>15)Rule(canvas,10+height,"0",false);
        Rule(canvas,10+height*(1-24/scale),"24",true);
        double stride=width/Math.Max(1,h.Count-1);
        var ink=Color("#FF966F");
        var wash=new LinearGradientBrush(System.Windows.Media.Color.FromArgb(82,255,140,96),
            System.Windows.Media.Color.FromArgb(5,255,140,96),new Point(0,0),new Point(0,1));
        var points=new PointCollection();
        for(int i=0;i<h.Count;i++){
            var p=h[i];
            double x=35+(h.Count==1?width/2:i*stride);
            double y=10+height*(1-p.Rate/scale);
            points.Add(new Point(x,y));
            if(i==h.Count-1||h[i+1].Gap){
                if(points.Count>1){
                    var fill=points.Clone();
                    fill.Add(new Point(x,10+height));fill.Add(new Point(points[0].X,10+height));
                    canvas.Children.Add(new Polygon{Points=fill,Fill=wash,IsHitTestVisible=false});
                    canvas.Children.Add(new Polyline{Points=points,Stroke=ink,StrokeThickness=2,StrokeLineJoin=PenLineJoin.Round,IsHitTestVisible=false});
                }
                var dot=new Ellipse{Width=7,Height=7,Fill=ink,IsHitTestVisible=false};
                Canvas.SetLeft(dot,x-3.5);Canvas.SetTop(dot,y-3.5);canvas.Children.Add(dot);
                points=new PointCollection();
            }
            var hover=new Border{Background=Brushes.Transparent,Height=height+14,Width=stride,
                ToolTip="Замер "+(i+1)+"    ·    "+Rate(p.Rate)+" FPS"+
                   (p.Busy<0?"":"    ·    GPU "+p.Busy+" %")+(p.Used<0?"":"\nВидеопамять  "+Amount(p.Used))+
                   (p.Longest<0?"":"\nХудший кадр  "+Millis(p.Longest))};
            Canvas.SetLeft(hover,x-stride/2);
            Canvas.SetTop(hover,3);canvas.Children.Add(hover);
        }
    }
}
}
