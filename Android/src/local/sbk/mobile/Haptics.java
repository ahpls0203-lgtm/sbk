package local.sbk.mobile;

import android.os.Build;
import android.os.SystemClock;
import android.view.View;
import static android.view.HapticFeedbackConstants.*;

// 只经当前可见 View 请求系统触感，不使用振动权限或忽略用户偏好的标志。
final class Haptics {
    enum Touch {
        DOWN, STOP, PICK, SWITCH, LEAVE, HOLD, DROP, BACK, ACCEPT, TOGGLE_ON, TOGGLE_OFF,
        DELETE, COPY, PASTE, TAP, TWICE, RIGHT, GRAB, RELEASE, EDGE, SCROLL
    }
    private static final boolean modern=Build.VERSION.SDK_INT>=34;
    private static final int LIGHT=modern?SEGMENT_FREQUENT_TICK:CLOCK_TICK;
    private boolean enabled=true;
    private View owner;
    private Runnable echo;
    private long last=-1000;
    private long generation;

    boolean enabled(){return enabled;}
    void enable(boolean on){ reset(); enabled=on; }
    void reset(){
        generation++;
        if(owner!=null) owner.removeCallbacks(echo);
        owner=null; echo=null;
    }
    private boolean play(View v,int code){
        if(!enabled || !v.isAttachedToWindow() || !v.isShown()) return false;
        last=SystemClock.uptimeMillis();
        return v.performHapticFeedback(code);
    }
    void touch(View v,Touch gesture){
        if(!enabled) return;
        if(gesture==Touch.DOWN) reset();
        long age=SystemClock.uptimeMillis()-last;
        if(age<32 || (gesture==Touch.EDGE && age<90)) return;
        int code;
        switch(gesture){
            case DOWN: case SCROLL: case EDGE:code=LIGHT;break;
            case STOP: case RELEASE:code=GESTURE_END;break;
            case GRAB:code=modern?DRAG_START:GESTURE_START;break;
            case HOLD:code=LONG_PRESS;break;
            case TOGGLE_ON:code=modern?TOGGLE_ON:CONTEXT_CLICK;break;
            case TOGGLE_OFF:code=modern?TOGGLE_OFF:VIRTUAL_KEY_RELEASE;break;
            case PICK:code=modern?GESTURE_THRESHOLD_ACTIVATE:CLOCK_TICK;break;
            case SWITCH:code=modern?SEGMENT_TICK:CLOCK_TICK;break;
            case LEAVE:code=modern?GESTURE_THRESHOLD_DEACTIVATE:TEXT_HANDLE_MOVE;break;
            case DROP: case COPY:code=CLOCK_TICK;break;
            case BACK:code=VIRTUAL_KEY_RELEASE;break;
            case DELETE:code=KEYBOARD_PRESS;break;
            case ACCEPT: case PASTE:code=CONFIRM;break;
            case RIGHT: case TWICE:code=CONTEXT_CLICK;break;
            default:code=VIRTUAL_KEY;
        }
        play(v,code);
    }
    // 首帧和最终回执优先。新手势、切换界面、锁屏或新回执均使旧的第二拍失效。
    void cue(View v,Phone.Cue cue){
        reset();
        switch(cue){
            case START: case LOCAL: play(v,GESTURE_START);break;
            case VERIFIED: play(v,CONFIRM);break;
            case COPIED: pair(v,CLOCK_TICK,LIGHT,80);break;
            case CHECK: pair(v,CLOCK_TICK,CLOCK_TICK,155);break;
            case HELD: play(v,CONTEXT_CLICK);break;
            case CANCEL: play(v,VIRTUAL_KEY_RELEASE);break;
            case FAILED: pair(v,VIRTUAL_KEY,VIRTUAL_KEY,85);break;
            case NETWORK: pair(v,CONTEXT_CLICK,TEXT_HANDLE_MOVE,180);break;
        }
    }
    private void pair(View v,int first,int second,long gap){
        if(!play(v,first)) return;
        long token=generation,until=last+gap+60;
        owner=v;
        echo=()->{
            if(token!=generation) return;
            echo=null;owner=null;
            if(SystemClock.uptimeMillis()<=until) play(v,second);
        };
        if(!v.postDelayed(echo,gap)) reset();
    }
}
