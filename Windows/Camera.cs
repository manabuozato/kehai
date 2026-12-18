using Windows.Media.FaceAnalysis;
using Windows.Media.Capture;
using Windows.Media.Capture.Frames;
using Windows.Media.MediaProperties;
using Windows.Graphics.Imaging;
using System.Runtime.InteropServices.WindowsRuntime;

namespace Kehai;

sealed class Camera : IAsyncDisposable
{
    readonly MediaCapture capture = new();
    MediaFrameReader? reader;
    readonly object gate=new();
    Task? worker;
    readonly Queue<(MediaFrameReference? Frame,long Time)> pending=new(2);
    long? previousTime;
    bool atMostThirty;
    readonly CaptureRate rate=new();
    Renderer? renderer;
    FaceCheck? faces;
    readonly Presence presence=new();
    readonly CaptureRate display=new();
    byte[] raw=[];
    readonly byte[] output=new byte[Renderer.W*Renderer.H*4];

    volatile bool stopped;
    readonly Func<Pose> pose;
    readonly Action<byte[],Bounds> present;
    public Camera(Func<Pose> pose, Action<byte[],Bounds> present) { this.pose=pose;this.present=present; }
    public async Task Start(MediaFrameSourceGroup group)
    {
        await capture.InitializeAsync(new MediaCaptureInitializationSettings {
            SourceGroup=group, StreamingCaptureMode=StreamingCaptureMode.Video,
            MemoryPreference=MediaCaptureMemoryPreference.Cpu, SharingMode=MediaCaptureSharingMode.SharedReadOnly
        });
        var source=capture.FrameSources.Values.Where(x=>x.Info.SourceKind==MediaFrameSourceKind.Color)
            .OrderByDescending(x=>x.Info.MediaStreamType==MediaStreamType.VideoPreview).First();
        if(!FaceDetector.IsSupported || !FaceDetector.IsBitmapPixelFormatSupported(BitmapPixelFormat.Gray8))
            throw new NotSupportedException("Face detection unavailable");
        faces=new FaceCheck(await FaceDetector.CreateAsync() ?? throw new NotSupportedException());
        renderer=await Task.Run(()=>new Renderer(Path.Combine(AppContext.BaseDirectory,"Models","pphumanseg.onnx")));
        reader=await capture.CreateFrameReaderAsync(source,MediaEncodingSubtypes.Bgra8);
        reader.AcquisitionMode=MediaFrameReaderAcquisitionMode.Buffered;
        var format=source.CurrentFormat;
        atMostThirty=format.FrameRate.Denominator>0 && format.FrameRate.Numerator>0 &&
            format.FrameRate.Numerator<=30L*format.FrameRate.Denominator;
#if KEHAI_METRICS
        Metrics.Format=$"{format.VideoFormat.Width}x{format.VideoFormat.Height} {format.FrameRate.Numerator}/{format.FrameRate.Denominator}";
#endif
        worker=Task.Factory.StartNew(ProcessLatest,CancellationToken.None,
            TaskCreationOptions.LongRunning,TaskScheduler.Default);
        reader.FrameArrived+=Arrived;
        if(await reader.StartAsync()!=MediaFrameReaderStartStatus.Success) throw new InvalidOperationException();
    }
    void Arrived(MediaFrameReader sender,MediaFrameArrivedEventArgs args)
    {
        lock(gate){
            if(stopped)return;
            MediaFrameReference? frame=null;
            try {
                frame=sender.TryAcquireLatestFrame();
                // A reader callback can arrive after another callback drained the
                // same sample. No sample is not an invalid or empty image.
                if(frame==null){
#if KEHAI_METRICS
                    Metrics.Missing();
#endif
                    return;
                }
                {
                    long? stamp=frame.SystemRelativeTime?.Ticks;
                    if(stamp.HasValue && stamp==previousTime){frame.Dispose();return;}
                    previousTime=stamp;
#if KEHAI_METRICS
                    Metrics.Input(stamp);
#endif
                    if(!(atMostThirty && Pose.Rates[pose().Rate]==30) && !rate.Accept(stamp ?? System.Diagnostics.Stopwatch.GetElapsedTime(0).Ticks,
                                    Math.Max(5,Pose.Rates[pose().Rate]))){
                        frame.Dispose();return;
                    }
                }
            } catch { frame?.Dispose();frame=null; }
            // Absorb a short inference overrun, without retaining a stale backlog.
            if(frame==null)DiscardPending();
            if(pending.Count==2)pending.Dequeue().Frame?.Dispose();
            pending.Enqueue((frame,Environment.TickCount64));
            Monitor.Pulse(gate);
        }
    }
    void DiscardPending(){
        while(pending.Count>0)pending.Dequeue().Frame?.Dispose();
    }
    void ProcessLatest(){
        while(true){
            MediaFrameReference? frame;
            lock(gate){
                while(pending.Count==0 && !stopped)Monitor.Wait(gate);
                if(stopped)return;
                var item=pending.Dequeue();
                frame=item.Frame;
                if(Environment.TickCount64-item.Time>80){frame?.Dispose();frame=null;}
            }
            try {
                int w,h;
                using(frame)
                using(var image=frame?.VideoMediaFrame?.SoftwareBitmap){
                    if(image==null || image.BitmapPixelFormat!=BitmapPixelFormat.Bgra8){White();continue;}
                    w=image.PixelWidth;h=image.PixelHeight;
                    int length=checked(w*h*4);
                    if(raw.Length!=length){Array.Clear(raw);raw=new byte[length];}
                    image.CopyToBuffer(raw.AsBuffer());
                }
                var p=pose();
                long now=Environment.TickCount64;
                var face=faces!.Sample(raw,w,h,now);
                var bounds=renderer!.Render(raw,w,h,p,output);
                if(!presence.Allow(Environment.TickCount64,face,renderer.SupportsFace)){
                    Array.Fill(output,(byte)255);bounds=Bounds.Full;
                }else if(Pose.Rates[p.Rate]<5 && !display.Accept(now*TimeSpan.TicksPerMillisecond,Pose.Rates[p.Rate])){
                    continue;
                }
                if(!stopped)present(output,bounds);
#if KEHAI_METRICS
                Metrics.Composed(bounds);
#endif
            } catch(Exception) { White(); }
        }
    }
    void White(){
#if KEHAI_METRICS
        Metrics.Invalid();
#endif
        presence.Reset();faces?.Reset();renderer?.Reset();
        Array.Fill(output,(byte)255);
        if(!stopped)present(output,Bounds.Full);
    }
    public async ValueTask DisposeAsync()
    {
        lock(gate){
            stopped=true;
            DiscardPending();
            Monitor.Pulse(gate);
        }
        if(reader!=null){
            reader.FrameArrived-=Arrived;
            try { await reader.StopAsync(); } catch(Exception) { }
        }
        try { if(worker!=null)await worker; }
        finally {
            reader?.Dispose();capture.Dispose();renderer?.Dispose();
            Array.Clear(raw);Array.Clear(output);
        }
    }
}
