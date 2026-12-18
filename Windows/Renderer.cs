using Microsoft.ML.OnnxRuntime;

namespace Kehai;

// Only composited BGRA leaves this class. A missing or invalid mask yields white.
public sealed class Renderer : IDisposable
{
    public const int W=1280,H=720,N=192;
    const float EdgeThreshold = .35f;
    const float ConfidenceThreshold = .8f;
    readonly InferenceSession session;
    readonly float[] rgb=new float[3*N*N];
    readonly OrtValue input;
    readonly Dictionary<string,OrtValue> feeds;
    readonly RunOptions run=new();
    public Renderer(string path)
    {
        using var opts=new SessionOptions { IntraOpNumThreads=1, InterOpNumThreads=1 };
        session=new(path,opts);
        input=OrtValue.CreateTensorValueFromMemory<float>(rgb,[1,3,N,N]);
        feeds=new() { ["x"]=input };
    }
    const int Plane=N*N;
    readonly float[] mask=new float[Plane];
    readonly byte[] supported=new byte[Plane];
    readonly byte[] previous=new byte[Plane*3];
    int sourceWidth,sourceHeight;
    long inferredAt;
    Bounds subject;
    bool cached;
    internal int Inferences { get; private set; }

    internal bool SupportsFace(int x,int y)
    {
        if(!cached || x<3 || y<3 || x>=N-3 || y>=N-3)return false;
        int count=0;
        for(int j=y-3;j<=y+3;j++)
        for(int i=x-3;i<=x+3;i++)if(mask[j*N+i]>=ConfidenceThreshold)count++;
        return count>=25;
    }

    public void Reset()
    {
        cached=false;
        Array.Clear(previous);
        Array.Clear(mask);
        Array.Clear(supported);
        Array.Clear(rgb);
    }

    public void Dispose() { Reset(); run.Dispose(); input.Dispose(); session.Dispose(); }

    // Compare with the last inference, not the previous capture. Tolerate timer jitter.
    bool NeedsMask(byte[] pixels,int w,int h,long now)
    {
        long age=now-inferredAt;
        if(!cached || w!=sourceWidth || h!=sourceHeight || age<0 || age>=164) return true;
        int changes=0,large=0;
        for(int y=0;y<N;y++)
        for(int x=0;x<N;x+=2){
            int k=4*((int)((long)y*h/N)*w+(int)((long)x*w/N)),j=3*(y*N+x);
            int delta=Math.Abs(pixels[k+1]-previous[j+1]);
            if(delta>22) changes++;
            // A scene cut or a fast movement within the old subject overrides the rate cap.
            if(supported[y*N+x]!=0 && (delta>48 || Math.Abs(pixels[k]-previous[j])>48 ||
                    Math.Abs(pixels[k+2]-previous[j+2])>48)) large++;
        }
        return large>Plane*.01 || (age>=80 && changes>Plane*.003);
    }

    public Bounds Render(byte[] pixels,int w,int h,Pose p,byte[] dst)
        => RenderAt(pixels,w,h,p,dst,Environment.TickCount64);

    internal Bounds RenderAt(byte[] pixels,int w,int h,Pose p,byte[] dst,long now)
    {
        Array.Fill(dst,(byte)255);
        if(dst.Length!=W*H*4 || w<=0 || h<=0 || pixels.LongLength!=4L*w*h || !p.Valid) {
            Reset();
            return Bounds.Full;
        }
        if(NeedsMask(pixels,w,h,now)){
            cached=false;
            for(int y=0;y<N;y++)
            for(int x=0;x<N;x++){
                int k=4*((int)((long)y*h/N)*w+(int)((long)x*w/N)),j=y*N+x;
                previous[3*j]=pixels[k]; previous[3*j+1]=pixels[k+1]; previous[3*j+2]=pixels[k+2];
                rgb[j]=pixels[k+2]/127.5f-1; rgb[j+Plane]=pixels[k+1]/127.5f-1;
                rgb[j+2*Plane]=pixels[k]/127.5f-1;
            }
            Inferences++;
            using var result=session.Run(run,feeds,session.OutputNames);
            var scores=result.First().GetTensorDataAsSpan<float>();
            if(scores.Length!=2*Plane){ Reset(); return Bounds.Full; }
            scores[Plane..].CopyTo(mask);
            Array.Clear(supported);
            if(!TryFindSubject(mask,supported,out subject)){ Reset(); return Bounds.Full; }
            GrowConnectedEdges(mask,supported);
            inferredAt=now; sourceWidth=w; sourceHeight=h; cached=true;
        }
        DrawSubject(pixels,w,h,mask,supported,p,dst);
        return subject;
    }
    public static Bounds Compose(byte[] src,int w,int h,ReadOnlySpan<float> mask,Pose p,byte[] dst)
    {
        Array.Fill(dst,(byte)255);
        if(dst.Length!=W*H*4 || !p.Valid || w<=0 || h<=0 || src.LongLength!=4L*w*h || mask.Length!=N*N) return Bounds.Full;
        Span<byte> supported = stackalloc byte[N*N];
        supported.Clear();
        if (!TryFindSubject(mask, supported, out var bounds)) return Bounds.Full;

        GrowConnectedEdges(mask, supported);
        DrawSubject(src, w, h, mask, supported, p, dst);
        return bounds;
    }

    // Use only confident pixels for resize anchors, even when the edges are soft.
    static bool TryFindSubject(ReadOnlySpan<float> mask, Span<byte> supported, out Bounds bounds)
    {
        bounds = Bounds.Full;
        int l=N,r=0,b=0,count=0;
        for(int i=0;i<mask.Length;i++){
            float m=mask[i];
            if(!float.IsFinite(m) || m<0 || m>1) return false;
            if(m<ConfidenceThreshold) continue;
            supported[i]=1;
            count++; l=Math.Min(l,i%N); r=Math.Max(r,i%N+1); b=Math.Max(b,i/N+1);
        }
        if(count<100 || count>N*N*.98) return false;
        bounds = new((double)l/N, (double)r/N, (double)b/N);
        return true;
    }

    // Keep soft edges connected to a confident region, rejecting isolated patches.
    static void GrowConnectedEdges(ReadOnlySpan<float> mask, Span<byte> supported)
    {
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
                    if(supported[j]!=0 || mask[j]<=EdgeThreshold) continue;
                    supported[j]=1;queue[tail++]=j;
                }
            }
        } finally { System.Buffers.ArrayPool<int>.Shared.Return(queue,clearArray:true); }
    }

    static void DrawSubject(byte[] src, int w, int h, ReadOnlySpan<float> mask,
                            ReadOnlySpan<byte> supported, Pose p, byte[] dst)
    {
        double sw=Math.Min(W,H*(double)w/h)*p.Size, sh=sw*h/w;
        double left=p.X*W-sw/2, top=p.Y*H-sh/2;
        // Horizontal sampling is independent of the output row.
        Span<(int Source,int A,int C,float Fraction)> columns=stackalloc (int,int,int,float)[W];
        int start=Math.Max(0,(int)left),end=Math.Min(W,(int)Math.Ceiling(left+sw));
        for(int x=start;x<end;x++){
            double u=Math.Clamp((x+.5-left)/sw,0,1);
            if(p.Mirror) u=1-u;
            float fx=Math.Clamp((float)(u*N-.5),0,N-1);
            int a=(int)fx;
            columns[x]=(Math.Min(w-1,(int)(u*w)),a,Math.Min(a+1,N-1),fx-a);
        }
        for(int y=Math.Max(0,(int)top); y<Math.Min(H,top+sh);y++){
            double v=Math.Clamp((y+.5-top)/sh,0,1);
            float fy=Math.Clamp((float)(v*N-.5),0,N-1);
            int row=(int)fy*N,next=Math.Min(row+N,N*(N-1));
            fy-=(int)fy;
            int sourceRow=Math.Min(h-1,(int)(v*h))*w;
            for(int x=start;x<end;x++){
                var (sourceX,a,c,fx)=columns[x];
                if((supported[row+a]|supported[row+c]|supported[next+a]|supported[next+c])==0) continue;
                float m=(mask[row+a]*(1-fx)+mask[row+c]*fx)*(1-fy)+(mask[next+a]*(1-fx)+mask[next+c]*fx)*fy;
                if(m<=EdgeThreshold) continue;
                float t=Math.Clamp((m-EdgeThreshold)/.5f,0,1),alpha=t*t*(3-2*t)*p.Opacity*.01f;
                int i=4*(sourceRow+sourceX),j=4*(y*W+x);
                float gray=.0722f*src[i]+.7152f*src[i+1]+.2126f*src[i+2];
                for(int k=0;k<3;k++){
                    float value=Math.Clamp(gray+(src[i+k]-gray)*p.Color*.01f,0,255);
                    dst[j+k]=(byte)MathF.Round(255-(255-value)*alpha);
                }
            }
        }
    }
}
