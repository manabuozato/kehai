namespace Kehai;

// BT.601 limited range, Y plane followed by interleaved U,V samples at half resolution.
sealed class Frames
{
    public const int Width=Renderer.W,Height=Renderer.H,Length=Width*Height*3/2;
    readonly byte[] latest=new byte[Length];
    readonly object sync=new();
    long expires;
    public void Clear(){ lock(sync){expires=0;Array.Clear(latest);} }
    public static void White(Span<byte> frame){
        frame[..(Width*Height)].Fill(235);frame[(Width*Height)..].Fill(128);
    }
    public void CopyTo(Span<byte> output,long now){
        lock(sync){
            if(expires==0 || now>=expires) White(output);
            else latest.CopyTo(output);
        }
    }
    public void Publish(ReadOnlySpan<byte> pixels,long now,int ttl){
        lock(sync){
            expires=0;
            if(pixels.Length!=Width*Height*4 || ttl<1 || ttl>11000)return;
            int uv=Width*Height;
            for(int y=0;y<Height;y+=2)
            for(int x=0;x<Width;x+=2){
                int r=0,g=0,b=0;
                for(int dy=0;dy<2;dy++){
                    int p=(y+dy)*Width+x;
                    for(int dx=0;dx<2;dx++,p++){
                        int i=p*4,blue=pixels[i],green=pixels[i+1],red=pixels[i+2];
                        latest[p]=(byte)(16+((66*red+129*green+25*blue+128)>>8));
                        r+=red;g+=green;b+=blue;
                    }
                }
                latest[uv++]=(byte)(128+((-38*r-74*g+112*b+512)>>10));
                latest[uv++]=(byte)(128+((112*r-94*g-18*b+512)>>10));
            }
            expires=now+ttl;
        }
    }
}
