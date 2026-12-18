using System;
using System.Windows;
using System.Windows.Media;
using System.Windows.Threading;

namespace Samogon {
// Two small WPF drawing surfaces over the static, frozen illustration. Only
// refresh the water and sky strips, never transform the full software canvas.
internal sealed class Harbor : IDisposable {
    readonly FrameworkElement surface;
    readonly Strip sea=new Strip(true), sky=new Strip(false);
    readonly DispatcherTimer timer=new DispatcherTimer(DispatcherPriority.Background) { Interval=TimeSpan.FromMilliseconds(100) };
    readonly System.Diagnostics.Stopwatch clock=new System.Diagnostics.Stopwatch();
    internal Harbor(System.Windows.Controls.Panel parent) {
        surface=parent;
        parent.Children.Add(sea);parent.Children.Add(sky);
        surface.SizeChanged+=Resize;
        timer.Tick+=Tick;
        Place();
    }
    void Resize(object sender,SizeChangedEventArgs args){ Place(); }
    void Place(){
        // Horizon.xaml is 940x200. The hero uses UniformToFill, right/centre.
        double w=surface.ActualWidth,h=surface.ActualHeight;
        if(w<=0||h<=0)return;
        double scale=Math.Max(w/940.0,h/200.0);
        double x=w-940*scale,y=(h-200*scale)*.5;
        sea.Place(x+562*scale,y+155*scale,scale,211,38);
        sky.Place(x+403*scale,y+9*scale,scale,227,37);
    }
    void Tick(object sender,EventArgs args){
        if(!timer.IsEnabled)return;
        Paint(clock.Elapsed.TotalSeconds);
    }
    internal bool Active { get {return timer.IsEnabled;} }
    internal static bool Visible(bool option,bool active,bool normal,bool home,bool running,bool motion,bool preview) {
        return option && active && normal && home && !running && motion && !preview;
    }
    internal void Update(bool enabled){
        if(enabled==Active)return;
        if(enabled){
            clock.Start();
            Paint(clock.Elapsed.TotalSeconds);
            timer.Start();
        }else{
            timer.Stop();clock.Stop();
            sea.Visibility=sky.Visibility=Visibility.Hidden;
        }
    }
    internal void Paint(double t) {
        sea.Visibility=sky.Visibility=Visibility.Visible;
        sea.Time=sky.Time=t;
        sea.InvalidateVisual();sky.InvalidateVisual();
    }
    public void Dispose(){
        Update(false);
        timer.Tick-=Tick;
        surface.SizeChanged-=Resize;
    }
    sealed class Strip : FrameworkElement {
        readonly bool water;
        readonly SolidColorBrush[] light=new SolidColorBrush[14];
        internal double Time;
        internal Strip(bool sea) {
            water=sea;
            IsHitTestVisible=false;
            Visibility=Visibility.Hidden;
            HorizontalAlignment=HorizontalAlignment.Left;
            VerticalAlignment=VerticalAlignment.Top;
            ClipToBounds=true;
            for(int j=0;j<light.Length;j++){
                var brush=new SolidColorBrush(Color.FromArgb((byte)(13*j+6),255,(byte)(water?214:222),(byte)(water?131:181)));
                brush.Freeze();light[j]=brush;
            }
        }
        internal void Place(double x,double y,double scale,int w,int h){
            Margin=new Thickness(x,y,0,0);
            Width=w*scale;Height=h*scale;
            InvalidateVisual();
        }
        protected override void OnRender(DrawingContext d){
            if(water)Waves(d);
            else Stars(d);
        }
        void Waves(DrawingContext d) {
            // Fixed positions, no per-frame random numbers or visual children.
            double k=ActualWidth/211;
            for(int i=1;i<=38;i++){
                double depth=(i*17%39)/39.0;
                double glint=.5+.5*Math.Cos(i*4.29+Time*(1.15+.87*depth));
                double horizontal=(i*47%79)/39.5-1.0;
                double x=108+horizontal*(49+42*depth)+Math.Sin(i*2.7+Time*.89)*(2+4*depth);
                double y=1+34*depth+.85*Math.Sin(i+Time*1.7);
                int tone=(int)(glint*glint*(13-7*Math.Abs(horizontal)));
                if(tone<1)continue;
                double width=(.8+(1+i%6)*glint*(1.1+depth))*k;
                d.DrawRoundedRectangle(light[tone],null,new Rect(k*x-width*.5,y*k,width,Math.Max(1,k*(.72+depth*.46))),.6*k,.6*k);
            }
        }
        void Stars(DrawingContext d){
            double k=ActualWidth/227;
            for(int i=0;i<8;i++){
                double x=(27+i*61%196)*k,y=(3+i*11%28)*k;
                double intensity=.5+.5*Math.Cos(Time*(.68+.21*(i%4))+i*3.1);
                double r=k*(.45+.56*intensity);
                d.DrawEllipse(light[(int)(10*intensity)],null,new Point(x,y),r,r);
                if(intensity>.88){
                    d.DrawEllipse(light[1],null,new Point(x,y),r*3,r*.63);
                    d.DrawEllipse(light[2],null,new Point(x,y),r*.68,r*2.7);
                }
            }
            double p=(Time%24)/17.0;
            if(p>1)return;
            double dot=(4+216*p)*k,alt=(25-18*p)*k;
            for(int i=0;i<8;i++)
                d.DrawEllipse(light[1+(7-i)],null,new Point(dot-i*1.3*k,alt+i*.11*k),k*.8,k*.42);
            d.DrawEllipse(light[13],null,new Point(dot,alt),k*1.04,k*.86);
        }
    }
}
}
