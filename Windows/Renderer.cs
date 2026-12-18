using Microsoft.ML.OnnxRuntime;

namespace Kehai;

public sealed record Pose(int Mood, double X, double Y, double Size, int Opacity, int Color, bool Mirror=false, int Rate=6)
{
    public static readonly double[] Rates = [.1,.2,.5,1,5,15,30];
    public static Pose Preset(int i, bool flip=false)
    {
        var (x,s,a,c) = i switch {
            0 => (.69,.624,90,80), 1 => (.808,.576,70,70),
            2 => (.872,.384,60,50), 3 => (.915,.240,25,0),
            _ => throw new ArgumentOutOfRangeException(nameof(i))
        };
        return new(i,x,1-s/2,s,a,c,flip);
    }
    public bool Valid => Mood is >=0 and <4 && X is >=0 and <=1 && Y is >=0 and <=1
        && Size is >=.12 and <=2 && Opacity is >=0 and <=100 && Color is >=0 and <=200 && Rate is >=0 and <7;
    public Pose Move(double x,double y) => this with {X=Math.Clamp(x,0,1),Y=Math.Clamp(y,0,1)};
    public Pose Resize(double size, Bounds b)
    {
        double edge=X<.48 ? (Mirror?1-b.Right:b.Left) : X>.52 ? (Mirror?1-b.Left:b.Right) : .5;
        double dx=(Math.Clamp(X+(edge-.5)*Size,0,1)-X)/Size;
        double dy=(Math.Clamp(Y+(b.Bottom-.5)*Size,0,1)-Y)/Size;
        size=Math.Clamp(size,.12,2);
        return Move(X+dx*(Size-size),Y+dy*(Size-size)) with {Size=size};
    }
}
public readonly record struct Bounds(double Left,double Right,double Bottom)
{
    public static Bounds Full => new(0,1,1);
}

// Only composited BGRA leaves this class. A missing or invalid mask yields white.
public sealed class Renderer : IDisposable
{
    public const int W=1280,H=720,N=256;
    readonly InferenceSession session;
    readonly float[] rgb=new float[3*N*N];
    readonly OrtValue input;
    readonly Dictionary<string,OrtValue> feeds;
    readonly RunOptions run=new();
    public Renderer(string path)
    {
        using var opts=new SessionOptions { IntraOpNumThreads=2, InterOpNumThreads=1 };
        session=new(path,opts);
        input=OrtValue.CreateTensorValueFromMemory<float>(rgb,[1,3,N,N]);
        feeds=new() { ["image"]=input };
    }
    public void Dispose() { run.Dispose(); input.Dispose(); session.Dispose(); }
    public Bounds Render(byte[] pixels,int w,int h,Pose p,byte[] dst)
    {
        if(w<=0 || h<=0 || pixels.LongLength!=4L*w*h || !p.Valid) {
            Array.Fill(dst,(byte)255);return Bounds.Full;
        }
        for(int y=0;y<N;y++)
        for(int x=0;x<N;x++){
            int k=4*((y*h/N)*w+x*w/N), j=y*N+x;
            rgb[j]=pixels[k+2]/255f; rgb[j+N*N]=pixels[k+1]/255f; rgb[j+2*N*N]=pixels[k]/255f;
        }
        using var result=session.Run(run,feeds,session.OutputNames);
        return Compose(pixels,w,h,result.First().GetTensorDataAsSpan<float>(),p,dst);
    }
    public static Bounds Compose(byte[] src,int w,int h,ReadOnlySpan<float> mask,Pose p,byte[] dst)
    {
        Array.Fill(dst,(byte)255);
        if(dst.Length!=W*H*4 || !p.Valid || w<=0 || h<=0 || src.LongLength!=4L*w*h || mask.Length!=N*N) return Bounds.Full;
        // Keep soft edges near a confident region, reject isolated background patches.
        Span<byte> supported=stackalloc byte[N*N];
        supported.Clear();
        int l=N,r=0,b=0,count=0;
        for(int i=0;i<mask.Length;i++){
            float m=mask[i];
            if(!float.IsFinite(m) || m<0 || m>1) return Bounds.Full;
            if(m<.8f) continue;
            supported[i]=1;
            count++; l=Math.Min(l,i%N); r=Math.Max(r,i%N+1); b=Math.Max(b,i/N+1);
        }
        if(count<100 || count>N*N*.98) return Bounds.Full;
        // Grow out from high confidence pixels without clipping soft edges into blocks.
        var queue=System.Buffers.ArrayPool<int>.Shared.Rent(N*N);
        try {
            int tail=0;
            for(int i=0;i<N*N;i++) if(supported[i]!=0) queue[tail++]=i;
            ReadOnlySpan<int> offsets=[-1,1,-N,N];
            for(int head=0;head<tail;head++){
                int i=queue[head];
                foreach(int offset in offsets){
                    int j=i+offset;
                    if((uint)j>=N*N || (offset==-1 && i%N==0) || (offset==1 && i%N==N-1))continue;
                    if(supported[j]!=0 || mask[j]<=.35f) continue;
                    supported[j]=1;queue[tail++]=j;
                }
            }
        } finally { System.Buffers.ArrayPool<int>.Shared.Return(queue,clearArray:true); }
        double sw=Math.Min(W,H*(double)w/h)*p.Size, sh=sw*h/w;
        double left=p.X*W-sw/2, top=p.Y*H-sh/2;
        for(int y=Math.Max(0,(int)top); y<Math.Min(H,top+sh);y++){
            double v=Math.Clamp((y+.5-top)/sh,0,1);
            float fy=Math.Clamp((float)(v*N-.5),0,N-1);
            int row=(int)fy*N,next=Math.Min(row+N,N*(N-1));
            fy-=(int)fy;
            for(int x=Math.Max(0,(int)left);x<Math.Min(W,left+sw);x++){
                double u=Math.Clamp((x+.5-left)/sw,0,1);
                if(p.Mirror) u=1-u;
                float fx=Math.Clamp((float)(u*N-.5),0,N-1);
                int a=(int)fx,c=Math.Min(a+1,N-1); fx-=a;
                float m=(mask[row+a]*(1-fx)+mask[row+c]*fx)*(1-fy)+(mask[next+a]*(1-fx)+mask[next+c]*fx)*fy;
                if(m<=.35f) continue;
                if((supported[row+a]|supported[row+c]|supported[next+a]|supported[next+c])==0) continue;
                float t=Math.Clamp((m-.35f)/.5f,0,1),alpha=t*t*(3-2*t)*p.Opacity*.01f;
                int i=4*(Math.Min(h-1,(int)(v*h))*w+Math.Min(w-1,(int)(u*w))),j=4*(y*W+x);
                float gray=.0722f*src[i]+.7152f*src[i+1]+.2126f*src[i+2];
                for(int k=0;k<3;k++){
                    float value=Math.Clamp(gray+(src[i+k]-gray)*p.Color*.01f,0,255);
                    dst[j+k]=(byte)MathF.Round(255-(255-value)*alpha);
                }
            }
        }
        return new((double)l/N,(double)r/N,(double)b/N);
    }
}
