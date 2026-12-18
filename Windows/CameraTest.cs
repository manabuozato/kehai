using Windows.Media.Capture;
using Windows.Media.Capture.Frames;
using Windows.Media.MediaProperties;
using System.Runtime.InteropServices.WindowsRuntime;

namespace Kehai;

// Windows-only integration check. Never select a device by position or friendly name.
sealed class CameraTest : Form
{
    readonly TextBox log=new(){Dock=DockStyle.Fill,Multiline=true,ReadOnly=true,ScrollBars=ScrollBars.Vertical};
    bool finished;
    public CameraTest(){
        Text="kehai wo kese · Camera test";ClientSize=new Size(620,240);Controls.Add(log);
        FormClosing+=(_,e)=>{ if(!finished && e.CloseReason==CloseReason.UserClosing)e.Cancel=true; };
        Shown+=async(_,_)=>{
            try { await Verify();log.AppendText("PASS: NV12 via Windows camera service, white fallback, disconnected.\r\n"); }
            catch(Exception e){Environment.ExitCode=1;log.AppendText($"FAIL 0x{e.HResult:X8} {e.Message}\r\n");}
            finally{finished=true;}
        };
    }
    async Task Verify(){
        log.AppendText("Registering a session camera. Only synthetic frames are used.\r\n");
        var ended=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var arrived=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var white=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        await using var output=new VirtualCamera(on=>{if(!on && arrived.Task.IsCompletedSuccessfully)ended.TrySetResult();},ex=>arrived.TrySetException(ex));
        await output.StartAsync();
        var id=await Task.Run(output.DeviceId);
        if(string.IsNullOrWhiteSpace(id))throw new InvalidOperationException("Missing symbolic link.");
        log.AppendText("Registration succeeded. Opening the exact returned device ID.\r\n");
        using var capture=new MediaCapture();
        await capture.InitializeAsync(new MediaCaptureInitializationSettings{
            VideoDeviceId=id,StreamingCaptureMode=StreamingCaptureMode.Video,MemoryPreference=MediaCaptureMemoryPreference.Cpu,
            SharingMode=MediaCaptureSharingMode.SharedReadOnly
        });
        var source=capture.FrameSources.Values.First(x=>x.Info.SourceKind==MediaFrameSourceKind.Color);
        using var reader=await capture.CreateFrameReaderAsync(source,MediaEncodingSubtypes.Bgra8);
        int expectWhite=0;
        reader.FrameArrived+=(r,_)=>{
            try{
                using var frame=r.TryAcquireLatestFrame();
                using var bitmap=frame?.VideoMediaFrame?.SoftwareBitmap;
                if(bitmap==null || bitmap.PixelWidth!=Renderer.W || bitmap.PixelHeight!=Renderer.H)return;
                var pixels=new byte[Renderer.W*Renderer.H*4];bitmap.CopyToBuffer(pixels.AsBuffer());
                int a=Renderer.W*Renderer.H*2+Renderer.W,b=a+Renderer.W*2;
                if(Volatile.Read(ref expectWhite)==0 && pixels[a+2]>200 && pixels[a]<50 && pixels[b]>200 && pixels[b+2]<50)
                    arrived.TrySetResult();
                if(Volatile.Read(ref expectWhite)!=0 && pixels[a]>245 && pixels[a+2]>245 && pixels[b]>245 && pixels[b+2]>245)
                    white.TrySetResult();
            }catch(Exception e){arrived.TrySetException(e);white.TrySetException(e);}
        };
        if(await reader.StartAsync()!=MediaFrameReaderStartStatus.Success)throw new InvalidOperationException("Reader start failed.");
        try{
            var test=new byte[Renderer.W*Renderer.H*4];
            for(int i=0;i<test.Length;i+=4)test[i+(i/4%Renderer.W<Renderer.W/2?2:0)]=255;
            for(int i=0;i<100&&!arrived.Task.IsCompleted;i++){output.Publish(test,30);await Task.Delay(60);}
            await arrived.Task.WaitAsync(TimeSpan.FromSeconds(1));
            log.AppendText("Received 1280 x 720 red and blue test frame. Waiting for stale frame expiry.\r\n");
            await Task.Delay(850);Volatile.Write(ref expectWhite,1);
            await white.Task.WaitAsync(TimeSpan.FromSeconds(4));
        }finally{await reader.StopAsync();}
        reader.Dispose();capture.Dispose();
        await ended.Task.WaitAsync(TimeSpan.FromSeconds(8));
    }
}
