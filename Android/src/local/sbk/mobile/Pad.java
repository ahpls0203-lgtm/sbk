package local.sbk.mobile;

import android.view.*;

final class Pad extends View {
    final Phone phone;
    private final float slop,density;
    private float x,y,sx,sy;
    private boolean dragging,second,moving,two,scrolling,interrupted;
    private long lastTap=-1000,down;
    private float tx,ty;

    Pad(MainActivity app) {
        super(app);
        phone=app.phone;
        density=getResources().getDisplayMetrics().density;
        slop=ViewConfiguration.get(app).getScaledTouchSlop();
        setContentDescription("触控板");
        setClickable(true);
    }
    void cancelGesture() {
        if(dragging) phone.pointer(Link.Action.UP,0,0);
        dragging=second=moving=two=scrolling=false;
        interrupted=true;
        lastTap=-1000;
    }
    @Override public boolean performClick() {
        super.performClick();
        return phone.pointer(Link.Action.LEFT_CLICK,0,0);
    }
    @Override public boolean onTouchEvent(MotionEvent e) {
        if(phone.mode!=Phone.Mode.PAD) return false;
        int action=e.getActionMasked();
        if(action==MotionEvent.ACTION_DOWN) interrupted=false;
        if(interrupted) return true;
        if(e.getPointerCount()>2 || (e.getFlags()&MotionEvent.FLAG_CANCELED)!=0) { cancelGesture(); return true; }
        float nx=e.getX(),ny=e.getY();
        if(e.getPointerCount()==2){
            nx=(nx+e.getX(1))/2;
            ny=(ny+e.getY(1))/2;
        }
        switch(action){
            case MotionEvent.ACTION_DOWN:
                down=e.getEventTime();
                sx=x=nx;sy=y=ny;
                second=down-lastTap<=ViewConfiguration.getDoubleTapTimeout() && Math.hypot(nx-tx,ny-ty)<slop*6;
                moving=dragging=scrolling=two=false;
                break;
            case MotionEvent.ACTION_POINTER_DOWN:
                if(dragging) { dragging=false; phone.pointer(Link.Action.UP,0,0); }
                two=true;
                scrolling=moving || e.getPointerCount()>2;
                sx=x=nx;sy=y=ny;
                break;
            case MotionEvent.ACTION_MOVE:
                if(two && e.getPointerCount()!=2) return true;
                if(!moving && Math.hypot(nx-sx,ny-sy)<slop) return true;
                moving=true;
                if(two) {
                    scrolling=true;
                    phone.pointer(Link.Action.SCROLL,(nx-x)/density,(ny-y)/density);
                } else {
                    if(second && !dragging) {
                        if(!phone.pointer(Link.Action.DOWN,0,0)) return true;
                        dragging=true;
                    }
                    phone.pointer(Link.Action.MOVE,(nx-x)/density,(ny-y)/density);
                }
                x=nx;y=ny;
                break;
            case MotionEvent.ACTION_UP:
                lastTap=-1000;
                if(two){
                    if(!scrolling && e.getEventTime()-down<450) phone.pointer(Link.Action.RIGHT_CLICK,0,0);
                } else if(dragging) {
                    dragging=false;
                    phone.pointer(Link.Action.UP,0,0);
                } else if(!moving && e.getEventTime()-down<450) {
                    lastTap=e.getEventTime();tx=nx;ty=ny;
                    performClick();
                }
                break;
            case MotionEvent.ACTION_CANCEL: cancelGesture(); break;
            default: break;
        }
        return true;
    }
}
