using Windows.Graphics.Imaging;
using Windows.Media.FaceAnalysis;
using System.Runtime.InteropServices.WindowsRuntime;

namespace Kehai;

sealed class FaceCheck(FaceDetector detector)
{
    long next;
    public void Reset()=>next=0;
    // Called only on the capture worker, never on the UI or FrameArrived thread.
    public (int X,int Y)? Sample(byte[] pixels,int w,int h,long now){
        if(now<next)return null;
        next=now+200;
        int width=Math.Min(w,360),height=Math.Max(1,(int)((long)h*width/w));
        var gray=new byte[width*height];
        try{
            for(int j=0;j<height;j++)
            for(int i=0;i<width;i++){
                int k=4*((int)((long)j*h/height)*w+(int)((long)i*w/width));
                gray[j*width+i]=(byte)((29*pixels[k]+150*pixels[k+1]+77*pixels[k+2])>>8);
            }
            using var image=SoftwareBitmap.CreateCopyFromBuffer(gray.AsBuffer(),BitmapPixelFormat.Gray8,width,height);
            var faces=detector.DetectFacesAsync(image).AsTask().GetAwaiter().GetResult();
            if(faces.Count==0)return null;
            var box=faces.MaxBy(f=>(long)f.FaceBox.Width*f.FaceBox.Height)!.FaceBox;
            return ((int)((box.X+box.Width/2)*Renderer.N/width),(int)((box.Y+box.Height/2)*Renderer.N/height));
        }finally{Array.Clear(gray);}
    }
}
