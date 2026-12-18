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
