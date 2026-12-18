namespace Kehai;

// Keep the fractional cadence. A slightly early arrival must not cost an
// entire frame at 29.97/30 Hz. Never process a burst to catch up after a pause.
sealed class CaptureRate
{
    long previous,deadline;
    double selected;
    public bool Accept(long ticks,double fps){
        long step=(long)Math.Round(TimeSpan.TicksPerSecond/fps);
        if(selected!=fps || ticks<previous || ticks>=deadline+step){
            selected=fps;
            deadline=ticks;
        }
        previous=ticks;
        if(ticks+TimeSpan.TicksPerMillisecond*3<deadline)return false;
        deadline+=step;
        return true;
    }
}
