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
    readonly SemaphoreSlim gate = new(1);
    Renderer? renderer;
    byte[] raw=[];
    readonly byte[] output=new byte[Renderer.W*Renderer.H*4];
    long last;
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
        renderer=await Task.Run(()=>new Renderer(Path.Combine(AppContext.BaseDirectory,"Models","mediapipe_selfie.onnx")));
        reader=await capture.CreateFrameReaderAsync(source,MediaEncodingSubtypes.Bgra8);
        reader.AcquisitionMode=MediaFrameReaderAcquisitionMode.Realtime;
        reader.FrameArrived+=Arrived;
        if(await reader.StartAsync()!=MediaFrameReaderStartStatus.Success) throw new InvalidOperationException();
    }
    void Arrived(MediaFrameReader sender,MediaFrameArrivedEventArgs args)
    {
        if(stopped || !gate.Wait(0)) return;
        try {
            if(stopped) return;
            var p=pose();
            long now=Environment.TickCount64;
            if(now-last<1000/Pose.Rates[p.Rate]-2) return;
            last=now;
            using var frame=sender.TryAcquireLatestFrame();
            using var image=frame?.VideoMediaFrame?.SoftwareBitmap;
            if(image==null || image.BitmapPixelFormat!=BitmapPixelFormat.Bgra8) { White();return; }
            int w=image.PixelWidth,h=image.PixelHeight;
            int length=checked(w*h*4);
            if(raw.Length!=length) raw=new byte[length];
            image.CopyToBuffer(raw.AsBuffer());
            var bounds=renderer!.Render(raw,w,h,p,output);
            present(output,bounds);
        } catch(Exception) { White(); }
        finally { gate.Release(); }
    }
    void White(){ Array.Fill(output,(byte)255);present(output,Bounds.Full); }
    public async ValueTask DisposeAsync()
    {
        stopped=true;
        if(reader!=null) {
            reader.FrameArrived-=Arrived;
            try { await reader.StopAsync(); } catch(Exception) { }
        }
        await gate.WaitAsync();
        try { reader?.Dispose(); capture.Dispose();renderer?.Dispose();Array.Clear(raw); }
        finally {gate.Release();}
    }
}
