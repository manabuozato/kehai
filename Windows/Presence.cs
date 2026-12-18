namespace Kehai;

// No identity, face image or template. Only the last position and time survive.
sealed class Presence
{
    int x,y;
    long until;
    bool known;
    public void Reset(){known=false;until=0;x=y=0;}
    public bool Allow(long now, (int X,int Y)? face, Func<int,int,bool> supported)
    {
        if(face is {} f && supported(f.X,f.Y)){
            x=f.X;y=f.Y;known=true;until=now+750;
            return true;
        }
        if(!known || now>=until || now<until-750 || !supported(x,y)){
            Reset();return false;
        }
        return true;
    }
}
