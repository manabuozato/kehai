using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;

namespace Kehai;

sealed class VirtualCamera : IAsyncDisposable
{
    [DllImport("KehaiSource.dll", ExactSpelling=true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory | DllImportSearchPath.System32)]
    static extern int StartKehai(in Guid channel,out IntPtr camera);
    [DllImport("KehaiSource.dll", ExactSpelling=true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory | DllImportSearchPath.System32)]
    static extern int StopKehai(IntPtr camera);
    [DllImport("KehaiSource.dll", ExactSpelling=true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory | DllImportSearchPath.System32)]
    static extern int KehaiDeviceId(IntPtr camera,out IntPtr id);
    public string DeviceId(){
        Marshal.ThrowExceptionForHR(KehaiDeviceId(handle,out var ptr));
        try {return Marshal.PtrToStringUni(ptr)??throw new InvalidOperationException();}
        finally{Marshal.FreeCoTaskMem(ptr);}
    }
    readonly Guid channel=Guid.NewGuid();
    readonly CancellationTokenSource cancel=new();
    readonly Frames frames=new();
    readonly SemaphoreSlim fresh=new(0,1);
    volatile bool fullRate;
    void Wake(){
        try { fresh.Release(); } catch(SemaphoreFullException) { }
    }
    readonly Action<bool> changed;
    readonly Action<Exception> error;
    volatile bool connected;
    long connections;
    long disconnectedAt=long.MinValue;
    public bool RecentlyActive {
        get {
            long t=Interlocked.Read(ref disconnectedAt);
            return t!=long.MinValue && Environment.TickCount64-t<2000;
        }
    }
    public bool Connected=>connected;
    IntPtr handle;
    Task? sending;
    public VirtualCamera(Action<bool> changed,Action<Exception> error){
        this.changed=changed;this.error=error;
    }
    // Never run MFCreateVirtualCamera on the UI thread (webcam consent).
    public Task StartAsync()=>Task.Run(Start);
    void Start(){
        // Only the OS camera service (and the creating user) may open this local endpoint.
        var acl=new PipeSecurity();
        using var identity=WindowsIdentity.GetCurrent();
        acl.AddAccessRule(new PipeAccessRule(identity.User!,PipeAccessRights.FullControl,AccessControlType.Allow));
        acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.LocalServiceSid,null),PipeAccessRights.Read,AccessControlType.Allow));
        acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid,null),PipeAccessRights.FullControl,AccessControlType.Deny));
        var pipe=NamedPipeServerStreamAcl.Create("kehai-"+channel.ToString("B").ToUpperInvariant(),PipeDirection.Out,1,
            PipeTransmissionMode.Byte,PipeOptions.Asynchronous,0,65536,acl);
        sending=Task.Run(()=>Send(pipe,cancel.Token));
        Marshal.ThrowExceptionForHR(StartKehai(channel,out handle));
    }
    public void Protect(){fullRate=false;frames.SealWhite();Wake();}
    public void Clear(){frames.Clear();Wake();}
    public void Publish(byte[] pixels,double fps){
        if(!connected)return;
        fullRate=fps>=30;
        frames.Publish(pixels,Environment.TickCount64,fullRate?120:(int)Math.Max(600,1000/fps+500));
        Wake();
    }
    async Task Send(NamedPipeServerStream pipe,CancellationToken token){
        using(pipe){
            var data=new byte[Frames.Length];
            try{
                while(!token.IsCancellationRequested){
                    await pipe.WaitForConnectionAsync(token);
                    frames.Clear();connected=true;Interlocked.Increment(ref connections);changed(true);
                    try {
#if KEHAI_METRICS
                        long previous=0;
#endif
                        while(!token.IsCancellationRequested){
                            // The native reader paces the pipe. Wait for fresh pixels
                            // between reads, repeating only when the producer is late.
                            await fresh.WaitAsync(fullRate?44:30,token).ConfigureAwait(false);
                            long sequence=frames.CopyTo(data,Environment.TickCount64);
                            using var deadline=CancellationTokenSource.CreateLinkedTokenSource(token);
                            deadline.CancelAfter(500);
                            await pipe.WriteAsync(data.AsMemory(),deadline.Token).ConfigureAwait(false);
#if KEHAI_METRICS
                            Metrics.Sent(sequence,previous);
                            previous=sequence;
#endif
                        }
                    }catch(IOException){}catch(OperationCanceledException) when(!token.IsCancellationRequested){}
                    finally{
                        Interlocked.Exchange(ref disconnectedAt,Environment.TickCount64);
                        connected=false;frames.Clear();Array.Clear(data);
                        changed(false);
                        try{pipe.Disconnect();}catch(IOException){}
                    }
                }
            }catch(OperationCanceledException) when(token.IsCancellationRequested){}
            catch(Exception ex){if(!token.IsCancellationRequested)error(ex);}
        }
    }
    public async ValueTask DisposeAsync(){
        Protect();
        // Stop invalidates the camera for Zoom. Keep serving white through
        // transient pipe reconnects until the consumer has released it.
        if(handle!=IntPtr.Zero){
            while(true){
                long epoch=Interlocked.Read(ref connections);
                while(connected)await Task.Delay(150);
                await Task.Delay(1800);
                if(!connected && epoch==Interlocked.Read(ref connections))break;
            }
        }
        cancel.Cancel();
        if(handle!=IntPtr.Zero){await Task.Run(()=>StopKehai(handle));handle=IntPtr.Zero;}
        if(sending!=null)await sending;
        cancel.Dispose();frames.Clear();
    }
}
