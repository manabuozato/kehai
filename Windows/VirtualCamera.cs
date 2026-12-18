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
    readonly Action<bool> changed;
    readonly Action<Exception> error;
    volatile bool connected;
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
    public void Clear()=>frames.Clear();
    public void Publish(byte[] pixels,double fps){
        if(connected)frames.Publish(pixels,Environment.TickCount64,(int)Math.Max(600,1000/fps+500));
    }
    async Task Send(NamedPipeServerStream pipe,CancellationToken token){
        using(pipe){
            var data=new byte[Frames.Length];
            try{
                while(!token.IsCancellationRequested){
                    await pipe.WaitForConnectionAsync(token);
                    frames.Clear();connected=true;changed(true);
                    try {
                        using var clock=new PeriodicTimer(TimeSpan.FromSeconds(1.0/30));
                        do{
                            frames.CopyTo(data,Environment.TickCount64);
                            using var deadline=CancellationTokenSource.CreateLinkedTokenSource(token);
                            deadline.CancelAfter(500);
                            await pipe.WriteAsync(data.AsMemory(),deadline.Token);
                        }while(await clock.WaitForNextTickAsync(token));
                    }catch(IOException){}catch(OperationCanceledException) when(!token.IsCancellationRequested){}
                    finally{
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
        cancel.Cancel();
        if(handle!=IntPtr.Zero){await Task.Run(()=>StopKehai(handle));handle=IntPtr.Zero;}
        if(sending!=null)await sending;
        cancel.Dispose();frames.Clear();
    }
}
