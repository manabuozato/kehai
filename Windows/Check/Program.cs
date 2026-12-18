using Kehai;
using static Kehai.Renderer;
static void Check(bool ok,string msg) { if(!ok) throw new Exception(msg); }
var raw=new byte[W*H*4]; var output=new byte[raw.Length];
var mask=new float[N*N];
for(int i=0;i<4;i++){
    var p=Pose.Preset(i);
    Check(p.Valid && Math.Abs(p.Y+p.Size/2-1)<1e-9,"preset");
}
foreach(double x in new[]{.2,.5,.8}){
    var p=Pose.Preset(0).Move(x,.6) with {Size=.3};
    var q=p.Resize(.15,Bounds.Full);
    Check(Math.Abs(q.Y+.075-.75)<1e-8 && Math.Abs(q.X-x-Math.Sign(x-.5)*.075)<1e-8,"anchor");
}
var pose=Pose.Preset(1);
foreach(var m in new[]{Array.Empty<float>(),mask,Enumerable.Repeat(1f,N*N).ToArray(),Enumerable.Repeat(float.NaN,N*N).ToArray()}){
    Compose(raw,W,H,m,pose,output);
    Check(output.All(v=>v==255),"white fallback");
}
for(int y=60;y<N;y++)for(int x=40;x<110;x++)mask[y*N+x]=1;
for(int y=180;y<190;y++)for(int x=185;x<195;x++)mask[y*N+x]=.65f;
Compose(raw,W,H,mask,Pose.Preset(0) with{X=.5,Y=.5,Size=1},output);
Check(output[4*(534*W+950)]==255,"isolated background");
for(int i=0;i<raw.Length;i+=4) raw[i+2]=240;
foreach(bool mirror in new[]{false,true}){
    Compose(raw,W,H,mask,pose with {Mirror=mirror,Color=0},output);
    int index=4*(H*4/5*W+(mirror?1190:880));
    Check(output[index]<255 && output[index]==output[index+2] && output[0]==255,"mask and mirror");
}
Console.WriteLine("PASS presets, anchors, invalid masks, mirror, saturation");
using var render=new Renderer(Path.Combine(AppContext.BaseDirectory,"Models","mediapipe_selfie.onnx"));
Array.Clear(raw);
render.Render(raw,W,H,pose,output);
Check(output.All(v=>v==255),"blank frame");
Console.WriteLine("PASS real inference on blank input");
if(args.Length>0){
    var sample=File.ReadAllBytes(args[0]);
    foreach(int i in Enumerable.Range(0,4)){
        var b=render.Render(sample,W,H,Pose.Preset(i),output);
        Check(b!=Bounds.Full && output.Any(v=>v<250) && output[0]==255,"portrait");
        Console.WriteLine($"PASS mood {i} {b}");
        if(args.Length==2) File.WriteAllBytes(Path.Combine(args[1],$"sample{i}.bgra"),output);
    }
}
var bus=new Frames();
byte[] data=new byte[Frames.Length];
void IsWhite(){
    Check(data.AsSpan(0,W*H).IndexOfAnyExcept((byte)235)<0 && data.AsSpan(W*H).IndexOfAnyExcept((byte)128)<0,"NV12 fallback");
}
bus.CopyTo(data,200);IsWhite();
bus.Publish(raw,201,600);bus.CopyTo(data,202);
Check(data[0]==16 && data[^1]==128,"black");
Array.Fill(raw,(byte)255);bus.Publish(raw,203,600);bus.CopyTo(data,204);IsWhite();
for(int i=0;i<raw.Length;i+=4){raw[i]=0;raw[i+1]=0;}
bus.Publish(raw,205,600);bus.CopyTo(data,206);
Check(data[0]==82 && data[W*H]==90 && data[^1]==240,"red YUV");
bus.CopyTo(data,805);IsWhite();
bus.Publish(raw,900,10500);bus.CopyTo(data,10900);Check(data[0]==82,"slow fps");
bus.Clear();bus.CopyTo(data,10901);IsWhite();
bus.Publish([],12000,600);bus.CopyTo(data,12001);IsWhite();
Console.WriteLine("PASS NV12 primaries, expiration, 0.1 fps hold, reset, malformed input");
