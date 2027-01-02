package local.sbk.mobile;

import android.animation.ValueAnimator;
import android.database.ContentObserver;
import android.hardware.*;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.view.Surface;
import android.view.View;

// 只保存本次前台握持时的重力方向。低频取样，高刷时按实际帧间隔插值。
final class Tilt implements SensorEventListener {
    private final View target;
    private final Glass glass;
    private final Runnable changed;
    private final SensorManager sensors;
    private final float[] matrix=new float[9];
    private boolean watching,active;
    private int rotation=-1;
    private long last;
    private float neutralX,neutralY,goalX,goalY;
    private final ContentObserver preference=new ContentObserver(new Handler(Looper.getMainLooper())){
        @Override public void onChange(boolean self){sync();}
    };
    Tilt(Home home){
        this(home,home.glass,home::lightChanged);
    }
    Tilt(View view,Glass material,Runnable onChange){
        target=view;glass=material;changed=onChange;
        sensors=target.getContext().getSystemService(SensorManager.class);
    }
    void watch(boolean visible){
        if(visible==watching) return;
        watching=visible;
        if(visible) target.getContext().getContentResolver().registerContentObserver(
                Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE),false,preference);
        else target.getContext().getContentResolver().unregisterContentObserver(preference);
        sync();
    }
    private void sync(){
        boolean enabled=watching && ValueAnimator.areAnimatorsEnabled() &&
                Settings.Global.getFloat(target.getContext().getContentResolver(),Settings.Global.ANIMATOR_DURATION_SCALE,1)>0;
        if(!enabled){
            if(active) sensors.unregisterListener(this);
            active=false;
            last=0;rotation=-1;goalX=goalY=0;
            glass.tilt(0,0);
            changed.run();
        }else if(!active && sensors!=null){
            for(int type:new int[]{Sensor.TYPE_GRAVITY,Sensor.TYPE_GAME_ROTATION_VECTOR,Sensor.TYPE_ROTATION_VECTOR}){
                Sensor sensor=sensors.getDefaultSensor(type);
                if(sensor!=null && sensors.registerListener(this,sensor,32000)){
                    active=true;break;
                }
            }
        }
    }
    private static float tilt(float angle){
        float size=Math.max(0,Math.abs(angle)-.006f);
        return Math.copySign((float)Math.tanh(size*6.6f),angle);
    }
    @Override public void onSensorChanged(SensorEvent event){
        if(!active || target.getDisplay()==null || event.values.length<3) return;
        float x,y,z;
        if(event.sensor.getType()==Sensor.TYPE_GRAVITY){
            x=event.values[0];y=event.values[1];z=event.values[2];
        }else{
            SensorManager.getRotationMatrixFromVector(matrix,event.values);
            x=matrix[6];y=matrix[7];z=matrix[8];
        }
        if(!Float.isFinite(x+y+z) || x*x+y*y+z*z<.1f) return;
        int rot=target.getDisplay().getRotation();
        float u=x,v=y;
        switch(rot){
            case Surface.ROTATION_90:u=y;v=-x;break;
            case Surface.ROTATION_180:u=-x;v=-y;break;
            case Surface.ROTATION_270:u=-y;v=x;break;
            default:break;
        }
        float roll=(float)Math.atan2(u,Math.hypot(v,z));
        float pitch=(float)Math.atan2(v,z);
        if(rotation!=rot){
            rotation=rot;neutralX=roll;neutralY=pitch;
        }
        float dx=tilt(roll-neutralX),dy=tilt((float)Math.IEEEremainder(pitch-neutralY,Math.PI*2));
        if(Math.abs(dx-goalX)+Math.abs(dy-goalY)<.019f && (dx!=0 || dy!=0 || goalX==0 && goalY==0)) return;
        goalX=dx;goalY=dy;
        target.postInvalidateOnAnimation();
    }
    boolean frame(long now,boolean reduced){
        if(!active || reduced) return false;
        Glass g=glass;
        float dx=goalX-g.tiltX,dy=goalY-g.tiltY;
        float distance=Math.abs(dx)+Math.abs(dy);
        if(distance==0) return false;
        float dt=last==0?12:Math.max(1,Math.min(32,now-last));
        float k=distance<.004f?1:1-(float)Math.exp(-dt/51);
        last=k==1?0:now;
        g.tilt(g.tiltX+k*dx,g.tiltY+k*dy);
        changed.run();
        return k!=1;
    }
    @Override public void onAccuracyChanged(Sensor sensor,int accuracy){}
}
