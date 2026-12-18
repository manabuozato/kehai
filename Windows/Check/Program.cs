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
for(int y=180;y<190;y++)for(int x=175;x<185;x++)mask[y*N+x]=.65f;
Compose(raw,W,H,mask,Pose.Preset(0) with{X=.5,Y=.5,Size=1},output);
Check(output[4*(694*W+1190)]==255,"isolated background");
for(int i=0;i<raw.Length;i+=4) raw[i+2]=240;
foreach(bool mirror in new[]{false,true}){
    Compose(raw,W,H,mask,pose with {Mirror=mirror,Color=0},output);
    int index=4*(H*4/5*W+(mirror?1180:930));
    Check(output[index]<255 && output[index]==output[index+2] && output[0]==255,"mask and mirror");
}
Console.WriteLine("PASS presets, anchors, invalid masks, mirror, saturation");
// Synthetic gradients exercise channel order, clipping, feathering and mirroring.
{
    var gradient = new byte[320*240*4];
    for (int i=0; i<gradient.Length; i++) gradient[i]=(byte)(i*37+i/1280);
    var soft = new float[N*N];
    for (int y=30; y<180; y++)
    for (int x=15; x<170; x++)
        soft[y*N+x] = x<20 ? .36f : x<25 ? .8f : 1f;
    using var hash = System.Security.Cryptography.IncrementalHash.CreateHash(
        System.Security.Cryptography.HashAlgorithmName.SHA256);
    for (int mood=0; mood<4; mood++)
    foreach (bool mirrored in new[]{false,true}) {
        var bounds = Compose(gradient,320,240,soft,Pose.Preset(mood,mirrored),output);
        Check(bounds == new Bounds(20d/N,170d/N,180d/N), "confident bounds");
        hash.AppendData(output);
    }
    // Reference output from the 192-by-192 prototype compositor.
    const string expected = "ACAC6301DFD5BE313F8075351B60CF1E4FEFA4CDF7F12D8B69451DA6BBE8CA07";
    Check(Convert.ToHexString(hash.GetHashAndReset()) == expected, "composite pixel regression");
    Console.WriteLine("PASS all pixels and bounds for 4 moods x 2 mirror settings");
    soft[^1] = float.PositiveInfinity;
    Compose(gradient,320,240,soft,pose,output);
    Check(output.All(v=>v==255), "invalid mask must clear previous frame");
}
using var render=new Renderer(Path.Combine(AppContext.BaseDirectory,"Models","pphumanseg.onnx"));
Array.Clear(raw);
render.Render(raw,W,H,pose,output);
Check(output.All(v=>v==255),"blank frame");
Console.WriteLine("PASS real inference on blank input");
if(args.Length==2 && args[0]=="--clip"){
    // Optional, local 96-frame 768x432 BGRA fixture. Never open a camera here.
    const int cw=768,ch=432;
    using var clip=File.OpenRead(args[1]);
    Check(clip.Length==96L*cw*ch*4,"fixture size");
    var frame=new byte[cw*ch*4];
    var normal=Pose.Preset(0);
    render.Reset();
    int start=render.Inferences;
    for(int i=0;i<96;i++){
        clip.ReadExactly(frame);
        render.RenderAt(frame,cw,ch,normal,output,i*1000/12);
        Check(output.Any(v=>v<245),"lost subject at "+i);
    }
    int updates=render.Inferences-start;
    Check(updates>=48 && updates<96,"adaptive refresh");
    Console.WriteLine($"PASS 96 frames, {updates} inferences, no missing subject");
    render.Reset();
    start=render.Inferences;
    for(int i=0;i<30;i++) render.RenderAt(frame,cw,ch,normal,output,10000+i*1000/30);
    Check(render.Inferences-start==6,"static refresh at 30 fps");
    var before=System.Security.Cryptography.SHA256.HashData(output);
    var original=(byte[])frame.Clone();
    for(int i=0;i<frame.Length;i+=4)frame[i]^=7;
    render.RenderAt(frame,cw,ch,normal,output,10980);
    Check(render.Inferences-start==6 && !before.SequenceEqual(System.Security.Cryptography.SHA256.HashData(output)),"current pixels during mask reuse");
    Array.Fill(frame,(byte)177);
    render.RenderAt(frame,cw,ch,normal,output,10981);
    Check(output.All(v=>v==255),"scene cut");
    render.RenderAt(original,cw,ch,normal,output,10982);
    Check(output.Any(v=>v<245),"return after cut");
    render.RenderAt([],cw,ch,normal,output,11002);
    Check(output.All(v=>v==255),"invalid input after detection");
    start=render.Inferences;
    render.RenderAt(original,cw,ch,normal,output,11003);
    render.Reset();
    render.RenderAt(original,cw,ch,normal,output,11004);
    Check(render.Inferences==start+2,"invalid input and restart invalidate mask");
    render.RenderAt(original,cw,ch,normal with{Rate=0},output,21004);
    Check(render.Inferences==start+3,"manual slow fps");
    render.RenderAt(raw,W,H,normal,output,21005);
    Check(render.Inferences==start+4 && output.All(v=>v==255),"resolution switch");
    Console.WriteLine("PASS still, fresh pixels, scene cut, missing frame, reset, low fps, resolution switch");
}else if(args.Length>0){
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

// Exercise the white fast path, including a single odd pixel at a row boundary.
// The reference is the original full-frame BT.601 calculation.
var random = new Random(17);
for(int sample=0; sample<7; sample++){
    Array.Fill(raw,(byte)255);
    if(sample==6) random.NextBytes(raw);
    else if(sample>0){
        int[] indices=[0, W-1, W, 2*W-1, W*H-1];
        raw[4*indices[sample-1]+1]=0;
        if(sample==5){
            raw[4*(W*H-2*W)]=0;
            raw[4*(17*W+13)]=0;
            raw[4*(16*W+17)+2]=0;
        }
    }
    bus.Publish(raw,20,600);
    bus.CopyTo(data,21);
    for(int y=0;y<H;y+=2)
    for(int x=0;x<W;x+=2){
        int r=0,g=0,b=0;
        for(int dy=0;dy<2;dy++)
        for(int dx=0;dx<2;dx++){
            int pos=(y+dy)*W+x+dx;
            int red=raw[4*pos+2],green=raw[4*pos+1],blue=raw[4*pos];
            Check(data[pos]==16+((66*red+129*green+25*blue+128)>>8),"Y mismatch");
            r+=red;g+=green;b+=blue;
        }
        int uv=W*H+y/2*W+x;
        Check(data[uv]==128+((-38*r-74*g+112*b+512)>>10) &&
              data[uv+1]==128+((112*r-94*g-18*b+512)>>10),"UV mismatch");
    }
}
Console.WriteLine("PASS NV12 white, sparse edges, row pairs and full-color reference");

var cadence=new CaptureRate();
int CountFrames(double source,double goal,int seconds){
    int count=0;
    for(int i=0;i<source*seconds;i++){
        long ticks=(long)Math.Round(i*TimeSpan.TicksPerSecond/source);
        if(cadence.Accept(ticks,goal))count++;
    }
    return count;
}
Check(CountFrames(30,30,60)==1800,"30 fps");
Check(CountFrames(29.97,30,60)==1799,"29.97 fps");
Check(CountFrames(60,30,60)==1800,"60 to 30");
Check(CountFrames(30,15,60)==900 && CountFrames(30,5,60)==300,"manual rate");
Check(CountFrames(30,.1,60)==6,"one frame per ten seconds");
Check(cadence.Accept(0,30) && cadence.Accept(320000,30) && cadence.Accept(665000,30),"early arrival");
Check(cadence.Accept(100000000,30) && !cadence.Accept(100001000,30),"no backlog");
bus.Publish(raw,100,600);
var serial=bus.CopyTo(data,101);
Check(serial>0 && bus.CopyTo(data,102)==serial,"duplicate read");
bus.Publish(raw,103,600);
Check(bus.CopyTo(data,104)>serial && bus.CopyTo(data,703)==0,"new and expired reads");
bus.Clear();Check(bus.CopyTo(data,104)==0,"clear sequence");
Console.WriteLine("PASS fractional cadence, manual rates, restart, unique and repeated deliveries");
var guard=new Presence();
bool Chair(int x,int y)=>true;
Check(!guard.Allow(0,null,Chair),"empty start with confident chair");
Check(!guard.Allow(100,(20,30),(_,_)=>false),"face outside mask");
Check(guard.Allow(200,(50,40),Chair),"arrival");
Check(guard.Allow(700,null,Chair),"brief head turn");
Check(!guard.Allow(950,null,Chair),"chair after departure");
Check(guard.Allow(980,(50,40),Chair),"return");
Check(!guard.Allow(990,null,(_,_)=>false) && !guard.Allow(995,null,Chair),"abrupt departure");
guard.Allow(1000,(40,50),Chair);guard.Reset();
Check(!guard.Allow(1001,null,Chair),"no state across cameras");
bus.Publish(raw,1000,11000);bus.SealWhite();bus.Publish(raw,1002,11000);
Check(bus.CopyTo(data,1003)==0 && data.Take(W*H).All(x=>x==235) && data.Skip(W*H).All(x=>x==128),"quit defeats late publish");
Console.WriteLine("PASS empty, chair, turn, departure, return, restart, sealed white");
