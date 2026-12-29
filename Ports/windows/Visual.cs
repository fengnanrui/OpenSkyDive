using System;
using System.IO;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace OpenSkyDive {
    // Window-scoped capture. Never fall back to a desktop screenshot.
    internal sealed class Visual {
        [StructLayout(LayoutKind.Sequential)] struct Bounds { public int x,y,r,b; }
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h,out Bounds rect);
        [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr h,IntPtr dc,uint flags);
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
        [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h,uint kind);
        [DllImport("user32.dll")] static extern bool SetCursorPos(int x,int y);
        [DllImport("user32.dll")] static extern void mouse_event(uint flags,int x,int y,uint data,UIntPtr extra);
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
        internal void Activate(){
            if(GetForegroundWindow()!=hwnd && !SetForegroundWindow(hwnd))
                System.Windows.Automation.AutomationElement.FromHandle(hwnd).SetFocus();
        }
        readonly Rectangle rect;
        readonly Rectangle? cropRect;
        readonly IntPtr hwnd;
        internal readonly string jpeg;
        internal static Node Surface(){return new Node{id=0,name="Window",role="Image",actions=new[]{"gesture"}};}
        internal Visual(IntPtr window,Rectangle? viewport=null) {
            hwnd=window;cropRect=viewport;
            Bounds b;
            if(!GetWindowRect(hwnd,out b))throw new InvalidOperationException();
            rect=Rectangle.FromLTRB(b.x,b.y,b.r,b.b);
            if(rect.Width<20 || rect.Height<20 || (long)rect.Width*rect.Height>24000000)throw new InvalidOperationException();
            var area=viewport??rect;
            if(!rect.Contains(area) || area.Width<20 || area.Height<20)throw new InvalidOperationException();
            area.Offset(-rect.X,-rect.Y);
            double scale=Math.Min(1,1152.0/Math.Max(area.Width,area.Height));
            using(var raw=new Bitmap(rect.Width,rect.Height,PixelFormat.Format24bppRgb))
            using(var g=Graphics.FromImage(raw)){
                var dc=g.GetHdc();
                try {if(!PrintWindow(hwnd,dc,2))throw new InvalidOperationException();}
                finally{g.ReleaseHdc(dc);}
                using(var crop=raw.Clone(area,raw.PixelFormat))
                using(var small=new Bitmap(crop,(int)(area.Width*scale),(int)(area.Height*scale)))
                using(var stream=new MemoryStream()){
                    small.Save(stream,ImageFormat.Jpeg);jpeg=Convert.ToBase64String(stream.ToArray());
                }
            }
        }
        Point Map(int x,int y){var r=cropRect??rect;return new Point(r.X+x*(r.Width-1)/1000,r.Y+y*(r.Height-1)/1000);}
        internal bool Preview(int[] path,string share=null) {
            using(var bytes=new MemoryStream(Convert.FromBase64String(jpeg)))
            using(var img=Image.FromStream(bytes))
            using(var view=new Form {Text="OpenSkyDive · 本次窗口图像",ClientSize=new Size(760,500),StartPosition=FormStartPosition.CenterParent})
            using(var pic=new PictureBox {Image=img,SizeMode=PictureBoxSizeMode.Zoom,Dock=DockStyle.Fill}){
                if(path!=null)using(var graphics=Graphics.FromImage(img))
                using(var pen=new Pen(Color.OrangeRed,4)){
                    var pt=new Point(path[0]*img.Width/1000,path[1]*img.Height/1000);
                    graphics.DrawEllipse(pen,pt.X-8,pt.Y-8,16,16);
                    for(int i=2;i<path.Length;i+=2){
                        var next=new Point(path[i]*img.Width/1000,path[i+1]*img.Height/1000);
                        graphics.DrawLine(pen,pt,next);pt=next;
                    }
                }
                view.Controls.Add(pic);
                if(share!=null){
                    var button=new Button {Text=share,Dock=DockStyle.Bottom,Height=42,DialogResult=DialogResult.OK};
                    view.Controls.Add(button);
                }
                return view.ShowDialog()==DialogResult.OK;
            }
        }
        internal void Dispatch(int[] path,CancellationToken token) {
            if(cropRect.HasValue && GetForegroundWindow()!=hwnd)throw new InvalidOperationException("Target not active");
            var fresh=new Visual(hwnd,cropRect);
            if(fresh.rect!=rect || jpeg!=fresh.jpeg)throw new InvalidOperationException("Window image changed");
            bool down=false;
            var previous=Map(path[0],path[1]);
            try {
                for(int i=0;i<path.Length;i+=2) {
                    var dest=Map(path[i],path[i+1]);
                    int count=Math.Max(1,Math.Max(Math.Abs(dest.X-previous.X),Math.Abs(dest.Y-previous.Y))/6);
                    for(int n=1;n<=count;n++) {
                        token.ThrowIfCancellationRequested();
                        var point=new Point(previous.X+(dest.X-previous.X)*n/count,previous.Y+(dest.Y-previous.Y)*n/count);
                        if(GetAncestor(WindowFromPoint(point),2)!=hwnd || (down && GetForegroundWindow()!=hwnd) ||
                            !SetCursorPos(point.X,point.Y))throw new InvalidOperationException("Covered target");
                        if(!down){
                            if(GetAncestor(WindowFromPoint(Cursor.Position),2)!=hwnd)throw new InvalidOperationException();
                            token.ThrowIfCancellationRequested();
                            mouse_event(2,0,0,0,UIntPtr.Zero);down=true;
                        }
                        Thread.Sleep(8);
                    }
                    previous=dest;
                }
            } finally {if(down)mouse_event(4,0,0,0,UIntPtr.Zero);}
        }
    }
}
