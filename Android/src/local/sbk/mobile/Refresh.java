package local.sbk.mobile;

import android.os.Build;
import android.view.*;
import java.util.function.Consumer;

// 仅在运动开始和结束时投票，系统可按电量和显示能力调度。静止不另设定时器。
final class Refresh implements Runnable {
    private final View view;
    private final Consumer<Float> windowRate;
    private boolean high;
    Refresh(View view,Consumer<Float> windowRate){this.view=view;this.windowRate=windowRate;}
    void request(boolean moving){
        if(moving==high) return;
        high=moving;
        if(Build.VERSION.SDK_INT>=35){
            view.setRequestedFrameRate(high?120f:View.REQUESTED_FRAME_RATE_CATEGORY_DEFAULT);
        }else{
            view.removeCallbacks(this);
            view.post(this);
        }
    }
    @Override public void run(){
        if(!view.isAttachedToWindow()) return;
        float rate=0;
        Display display=view.getDisplay();
        if(high && view.isShown() && display!=null){
            Display.Mode current=display.getMode();
            for(Display.Mode mode:display.getSupportedModes()){
                if(mode.getPhysicalWidth()==current.getPhysicalWidth() && mode.getPhysicalHeight()==current.getPhysicalHeight()
                        && mode.getRefreshRate()<=120.5f && mode.getRefreshRate()>60.5f)
                    rate=Math.max(rate,mode.getRefreshRate());
            }
        }
        windowRate.accept(rate);
    }
}
