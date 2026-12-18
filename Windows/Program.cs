using Windows.Media.Capture.Frames;
using System.Globalization;
using System.Text.Json;
using System.Runtime.InteropServices;
using System.Drawing.Imaging;

namespace Kehai;

static class Program
{
    [STAThread]
    static void Main(string[] args) {
        ApplicationConfiguration.Initialize();
        using var single=new Mutex(true,@"Local\KehaiWoKese-55761155",out bool first);
        if(!first){MessageBox.Show("kehai wo kese · "+(CultureInfo.CurrentUICulture.TwoLetterISOLanguageName=="ja"?"起動中です。通知領域から開いてください。":"Already running. Open from the system tray."));return;}
        if(args.Contains("--camera-test"))Application.Run(new CameraTest());
        else Application.Run(new MainWindow());
    }
}
sealed class MainWindow : Form
{
    static readonly bool Japanese=CultureInfo.CurrentUICulture.TwoLetterISOLanguageName=="ja";
    static string T(string ja,string en)=>Japanese?ja:en;
    static readonly string Folder=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"KehaiWoKese");
    static readonly string FileName=Path.Combine(Folder,"pose.json");
    static Pose LoadPose(){
        try { if(JsonSerializer.Deserialize<Pose>(File.ReadAllText(FileName)) is {Valid:true} p) return p; }catch(Exception){}
        return Pose.Preset(1);
    }
    volatile Pose pose=LoadPose();
    Bounds subject=Kehai.Bounds.Full;
    readonly TableLayoutPanel moods=new(){Dock=DockStyle.Fill,ColumnCount=2,RowCount=2};
    readonly PictureBox preview=new(){Dock=DockStyle.Fill,SizeMode=PictureBoxSizeMode.Zoom,BackColor=Color.White,Visible=false};
    readonly FlowLayoutPanel bar=new(){Dock=DockStyle.Bottom,Height=58,Padding=new Padding(4),WrapContents=false};
    readonly TableLayoutPanel details=new(){Dock=DockStyle.Bottom,Height=148,ColumnCount=2,RowCount=4,Visible=false};
    readonly ComboBox inputs=new(){DropDownStyle=ComboBoxStyle.DropDownList,Width=200};
    readonly Label message=new(){Dock=DockStyle.Bottom,Height=34,TextAlign=ContentAlignment.MiddleCenter};
    readonly TrackBar[] sliders=new TrackBar[4];
    readonly SemaphoreSlim switching=new(1);
    readonly Bitmap bitmap=new(Renderer.W,Renderer.H,PixelFormat.Format32bppRgb);
    readonly byte[] pending=new byte[Renderer.W*Renderer.H*4];
    Camera? camera;
    VirtualCamera? output;
    readonly NotifyIcon tray=new(){ Icon=SystemIcons.Application,Text="kehai wo kese" };
    bool quitting,starting,protectedStop;
    int? registrationError;
    volatile bool draw;
    MediaFrameSourceGroup? current;
    async void RestoreWindow(){if(closing || protectedStop)return;Show();WindowState=FormWindowState.Normal;Activate();await Switch();}
    void ShowStatus(){
        if(protectedStop){
            tray.Icon=SystemIcons.Application;
            tray.Text=T("撮影停止中 ・ 白画面を表示","Camera off · Showing white");
            return;
        }
        var active=camera!=null;
        var text=active?T("カメラ使用中","Camera on"):T("待機中","Ready");
        if(output?.Connected==true)text+=T(" ・ 仮想カメラ使用中"," · Virtual camera in use");
        else if(registrationError is int err)text+=T(" ・ プレビューのみ"," · Preview only")+$" (0x{err:X8})";
        else if(output!=null)text+=T(" ・ 仮想カメラ待機中"," · Virtual camera ready");
        tray.Text="kehai wo kese · "+text;
        tray.Icon=active?SystemIcons.Information:SystemIcons.Application;
        if(!moods.Visible)message.Text=text;
    }
    void Demand(bool connected){
        if(closing || !IsHandleCreated)return;
        BeginInvoke((Action)(async ()=>{if(!closing)await Switch();}));
    }
    async Task Register(){
        if(output!=null||starting||closing)return;
        starting=true;
        var candidate=new VirtualCamera(Demand,ex=>BeginInvoke((Action)(async ()=>{
            if(closing || protectedStop)return;
            registrationError=ex.HResult;
            var old=output;output=null;
            if(old!=null)await old.DisposeAsync();
            await Switch();
        })));
        try {
            await candidate.StartAsync();
            if(closing){await candidate.DisposeAsync();return;}
            output=candidate;registrationError=null;tray.Visible=true;
        }
        catch(Exception ex){registrationError=ex.HResult;await candidate.DisposeAsync();}
        finally{starting=false;}
    }
    int generation,queued;
    bool dragging,closing,done,sync;
    Point grab; Pose? original;
    static Button Btn(string text,Action action){
        var button=new Button{Text=text,AutoSize=true,Height=32,FlatStyle=FlatStyle.System};
        button.Click+=(_,_)=>action();return button;
    }
    public MainWindow(){
        Text="kehai wo kese";Font=new Font("Segoe UI",10);BackColor=Color.FromArgb(245,246,248);
        ClientSize=new Size(800,542);MinimumSize=new Size(760,490);StartPosition=FormStartPosition.CenterScreen;
        Controls.AddRange([preview,moods,details,bar,message]);
        moods.ColumnStyles.Add(new(SizeType.Percent,50));moods.ColumnStyles.Add(new(SizeType.Percent,50));
        moods.RowStyles.Add(new(SizeType.Percent,50));moods.RowStyles.Add(new(SizeType.Percent,50));
        string[] names=Japanese?["まあ ふつうに","ちょこん","すーん","けはいをけせ"]:["As usual","Tucked away","Low profile","Barely there"];
        for(int i=0;i<4;i++){
            int idx=i;
            var button=Btn(names[i],()=>Start(Pose.Preset(idx,pose.Mirror)));
            button.Dock=DockStyle.Fill;button.TextAlign=ContentAlignment.TopLeft;button.Padding=new Padding(12);
            button.FlatStyle=FlatStyle.Flat;button.FlatAppearance.BorderColor=Color.Gainsboro;button.BackColor=Color.White;
            var p=Pose.Preset(i);
            int side=(int)(240*p.Size);
            var icon=new Bitmap(side,side);
            using(var g=Graphics.FromImage(icon)){
                g.SmoothingMode=System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                using var ink=new SolidBrush(Color.FromArgb(255*p.Opacity/100,66,76,90));
                g.FillEllipse(ink,side*.30f,side*.04f,side*.40f,side*.40f);
                g.FillEllipse(ink,side*.09f,side*.48f,side*.82f,side*1.04f);
            }
            button.Image=icon;button.ImageAlign=ContentAlignment.BottomRight;
            if(i==0) button.Padding=new Padding(12,12,45,0);
            moods.Controls.Add(button,i%2,i/2);
        }
        details.ColumnStyles.Add(new(SizeType.Absolute,130));details.ColumnStyles.Add(new(SizeType.Percent,100));
        string[] labels=Japanese?["サイズ","不透明度","彩度","動き"]:["Size","Opacity","Saturation","Motion"];
        int[] max=[2000,100,200,6];
        for(int i=0;i<4;i++){
            details.RowStyles.Add(new(SizeType.Percent,25));
            var slider=sliders[i]=new TrackBar{Dock=DockStyle.Fill,Maximum=max[i],Minimum=i==0?120:0,TickStyle=TickStyle.None,AccessibleName=labels[i]};
            details.Controls.Add(new Label{Text=labels[i],Dock=DockStyle.Fill,TextAlign=ContentAlignment.MiddleCenter},0,i);
            details.Controls.Add(slider,1,i);
            int id=i;
            slider.ValueChanged+=(_,_)=>{
                if(sync)return;
                pose=id switch {0=>pose.Resize(slider.Value/1000.0,subject),1=>pose with{Opacity=slider.Value},2=>pose with{Color=slider.Value},_=>pose with{Rate=slider.Value}};
                Sync();
            };
        }
        preview.MouseDown+=(_,e)=>{ if(e.Button!=MouseButtons.Left)return; dragging=true;grab=e.Location;original=pose;preview.Capture=true;};
        preview.MouseMove+=(_,e)=>{if(!dragging || original==null)return; var rect=ImageRect();
            pose=original.Move(original.X+(e.X-grab.X)/rect.Width,original.Y+(e.Y-grab.Y)/rect.Height);};
        preview.MouseUp+=(_,e)=>{if(!dragging)return;dragging=false;preview.Capture=false;
            var rect=ImageRect();if(rect.Contains(e.Location)&&Math.Abs(e.X-grab.X)+Math.Abs(e.Y-grab.Y)<4) pose=pose.Move((e.X-rect.X)/rect.Width,(e.Y-rect.Y)/rect.Height);};
        preview.MouseWheel+=(_,e)=>{pose=pose.Resize(pose.Size*Math.Pow(1.1,e.Delta/120.0),subject);Sync();};
        inputs.SelectedIndexChanged+=async(_,_)=>{if(preview.Visible||output?.Connected==true)await Switch();};
        bool minimized=false;
        Resize+=async(_,_)=>{
            bool now=WindowState==FormWindowState.Minimized;
            if(now==minimized || closing)return;
            minimized=now;
            if(preview.Visible)await Switch();
        };
        var menu=new ContextMenuStrip();
        var open=menu.Items.Add(T("開く","Open"),null,(_,_)=>RestoreWindow());
        var quit=menu.Items.Add(T("終了","Quit"));
        quit.Click+=async(_,_)=>{
            if(closing || quitting)return;
            // Never enter FormClosing while streaming. A transient pipe loss
            // must not terminate the session while Zoom still has its preview.
            if(output is {} active && (active.Connected || active.RecentlyActive)){
                protectedStop=true;
                active.Protect();
                open.Enabled=false;
                Hide();
                await Switch();
                if(!closing)tray.ShowBalloonTip(5000,"kehai wo kese",
                    T("撮影を止めました。ビデオを閉じてから、もう一度「終了」を選んでください。",
                      "Camera off. Close video in your meeting app, then choose Quit again."),ToolTipIcon.Info);
                return;
            }
            quitting=true;Close();
        };
        menu.Opening+=(_,_)=>{
            if(!protectedStop)return;
            bool busy=output is {} v && (v.Connected || v.RecentlyActive);
            quit.Enabled=!busy;
            quit.Text=busy?T("白画面を表示中 ・ ビデオを閉じてください","Showing white · Close video first"):T("終了","Quit");
        };
        tray.ContextMenuStrip=menu;
        tray.DoubleClick+=(_,_)=>RestoreWindow();
        Choose();
        Shown+=async(_,_)=>{
            try {
                var groups=await MediaFrameSourceGroup.FindAllAsync();
                if(closing)return;
                inputs.FormattingEnabled=true;
                inputs.Format+=(_,e)=>{if(e.ListItem is MediaFrameSourceGroup device)e.Value=device.DisplayName;};
                foreach(var g in groups.Where(g=>g.SourceInfos.Any(x=>x.SourceKind==MediaFrameSourceKind.Color)&&!g.DisplayName.Contains("kehai wo kese",StringComparison.OrdinalIgnoreCase))) inputs.Items.Add(g);
                if(inputs.Items.Count>0) inputs.SelectedIndex=0;
                else message.Text=T("カメラが見つかりません","No camera found");
            }catch(Exception){message.Text=T("カメラのアクセス許可を確認してください","Check camera access in Settings");}
        };
        FormClosing+=async(_,e)=>{
            if(done)return;e.Cancel=true;if(closing)return;
            if(!quitting&&output!=null&&e.CloseReason==CloseReason.UserClosing){
                Hide();await Switch();return;
            }
            closing=true;
            output?.Protect();
            Hide();
            menu.Enabled=false;
            while(starting)await Task.Delay(40);
            await Task.Yield();await Switch();
            if(output!=null){
                tray.Text=T("撮影停止中 ・ 仮想カメラの使用が終わるまで白画面を表示","Camera off · Showing white until the virtual camera is released");
                if(output.Connected)tray.ShowBalloonTip(4000,"kehai wo kese",tray.Text,ToolTipIcon.Info);
                await output.DisposeAsync();
            }
            tray.Visible=false;
            tray.Dispose();
            try{Directory.CreateDirectory(Folder);File.WriteAllText(FileName+".tmp",JsonSerializer.Serialize(pose));File.Move(FileName+".tmp",FileName,true);}catch(IOException){}catch(UnauthorizedAccessException){}
            Array.Clear(pending);bitmap.Dispose();done=true;Close();
        };
    }
    RectangleF ImageRect(){
        float w=Math.Min(preview.Width,preview.Height*16f/9),h=w*9/16;
        return new((preview.Width-w)/2,(preview.Height-h)/2,w,h);
    }
    void Sync(){
        sync=true;
        sliders[0].Value=(int)Math.Round(pose.Size*1000);sliders[1].Value=pose.Opacity;sliders[2].Value=pose.Color;sliders[3].Value=pose.Rate;
        details.GetControlFromPosition(0,3)!.Text=T("動き ","Motion ")+Pose.Rates[pose.Rate]+" fps";
        sync=false;
    }
    async void Choose(){
        details.Visible=preview.Visible=false;moods.Visible=true;bar.Controls.Clear();
        bar.Controls.Add(Btn(T("今の設定で始める","Use current settings"),()=>Start(pose)));
        message.Text=T("今日のＷｅｂ会議。どんなかんじでいく？","How do you want to show up today?");
        await Switch();
    }
    async void Start(Pose p){
        if(starting)return;
        moods.Enabled=bar.Enabled=false;
        try{await Register();}finally{moods.Enabled=bar.Enabled=true;}
        if(closing)return;pose=p;Sync();moods.Visible=false;preview.Visible=true;bar.Controls.Clear();
        bar.Controls.AddRange([Btn(T("気分を選び直す","Change mood"),Choose),Btn(T("詳細","Details"),()=>details.Visible=!details.Visible),
            Btn(T("左右反転","Mirror"),()=>pose=pose with{Mirror=!pose.Mirror}),
            Btn(T("元に戻す","Reset"),()=>{pose=Pose.Preset(pose.Mood,pose.Mirror);Sync();}),inputs]);
        await Switch();
    }
    async Task Switch(){
        await switching.WaitAsync();
        try {
            draw=!closing && !protectedStop && preview.Visible && WindowState!=FormWindowState.Minimized;
            bool need=!closing && !protectedStop && (draw || output?.Connected==true);
            if(camera!=null && need && ReferenceEquals(current,inputs.SelectedItem)){ShowStatus();return;}
            int id=Interlocked.Increment(ref generation);
            preview.Image=null;subject=Kehai.Bounds.Full;
            output?.Clear();
            if(camera!=null){await camera.DisposeAsync();camera=null;current=null;output?.Clear();}
            ShowStatus();
            if(!need||closing||protectedStop)return;
            if(inputs.SelectedItem is not MediaFrameSourceGroup group){message.Text=T("カメラが見つかりません","No camera found");return;}
            message.Text=T("カメラを準備中","Starting camera");
            current=group;
            camera=new Camera(()=>pose,(bytes,b)=>{
                if(id!=Volatile.Read(ref generation))return;
                // A close-up can also span the full bounds. Clear only a blank image.
                if(b==Kehai.Bounds.Full && bytes.AsSpan().IndexOfAnyExcept((byte)255)<0)output?.Clear();
                else output?.Publish(bytes,Pose.Rates[pose.Rate]);
                if(!draw)return;
                if(Interlocked.Exchange(ref queued,1)!=0)return;
                Buffer.BlockCopy(bytes,0,pending,0,bytes.Length);
                BeginInvoke((Action)(()=>{
                    try{
                        if(id!=generation||closing)return;
                        var data=bitmap.LockBits(new Rectangle(0,0,Renderer.W,Renderer.H),ImageLockMode.WriteOnly,PixelFormat.Format32bppRgb);
                        try{Marshal.Copy(pending,0,data.Scan0,pending.Length);}finally{bitmap.UnlockBits(data);}
                        subject=b;preview.Image=bitmap;preview.Invalidate();
                    }finally{Volatile.Write(ref queued,0);}
                }));
            });
            await camera.Start(group);
            ShowStatus();
        } catch(Exception){
            if(camera!=null){await camera.DisposeAsync();camera=null;}
            current=null;output?.Clear();ShowStatus();generation++;preview.Image=null;message.Text=T("カメラの許可とモデルファイルを確認してください","Check camera permissions and model files");
        }finally{switching.Release();}
    }
}
