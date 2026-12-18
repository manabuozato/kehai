namespace Kehai;

// BT.601 limited range, Y plane followed by interleaved U,V samples at half resolution.
sealed class Frames
{
    public const int Width=Renderer.W,Height=Renderer.H,Length=Width*Height*3/2;
    readonly byte[] latest=new byte[Length];
    readonly object sync=new();
    long expires,sequence;
    bool sealedWhite;
    // Irreversible for this session. An in-flight callback cannot undo Quit.
    public void SealWhite(){lock(sync){sealedWhite=true;expires=0;Array.Clear(latest);}}
    public void Clear(){ lock(sync){expires=0;Array.Clear(latest);} }
    public static void White(Span<byte> frame){
        frame[..(Width*Height)].Fill(235);frame[(Width*Height)..].Fill(128);
    }
    public long CopyTo(Span<byte> output,long now){
        lock(sync){
            if(expires==0 || now>=expires){White(output);return 0;}
            latest.CopyTo(output);
            return sequence;
        }
    }
    public void Publish(ReadOnlySpan<byte> pixels,long now,int ttl){
        lock(sync){
            expires=0;
            if(sealedWhite || pixels.Length!=Width*Height*4 || ttl<1 || ttl>11000)return;
            // White BGRA maps exactly to studio-range white. Skip only whole
            // 2x2 chroma blocks outside the non-white span of both rows.
            White(latest);
            var bgra=System.Runtime.InteropServices.MemoryMarshal.Cast<byte,uint>(pixels);
            for(int y=0;y<Height;y+=2){
                int row=y*Width;
                var pair=bgra.Slice(row,2*Width);
                int first=pair.IndexOfAnyExcept(uint.MaxValue);
                if(first<0)continue;
                int last=pair.LastIndexOfAnyExcept(uint.MaxValue);
                int left=first%Width,right=last%Width;
                if(first<Width && last>=Width){
                    left=Math.Min(left,pair[Width..].IndexOfAnyExcept(uint.MaxValue));
                    right=Math.Max(right,pair[..Width].LastIndexOfAnyExcept(uint.MaxValue));
                }
                int uv=Width*Height+row/2;
                for(int x=left&~1;x<=right;x+=2){
                    int r=0,g=0,b=0;
                    for(int dy=0;dy<2;dy++){
                        int p=row+dy*Width+x;
                        for(int dx=0;dx<2;dx++,p++){
                            int i=p*4,blue=pixels[i],green=pixels[i+1],red=pixels[i+2];
                            latest[p]=(byte)(16+((66*red+129*green+25*blue+128)>>8));
                            r+=red;g+=green;b+=blue;
                        }
                    }
                    latest[uv+x]=(byte)(128+((-38*r-74*g+112*b+512)>>10));
                    latest[uv+x+1]=(byte)(128+((112*r-94*g-18*b+512)>>10));
                }
            }
            sequence++;
            expires=now+ttl;
        }
    }
}
