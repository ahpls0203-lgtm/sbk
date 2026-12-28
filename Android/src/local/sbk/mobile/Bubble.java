package local.sbk.mobile;

import android.app.*;
import android.content.*;
import android.graphics.*;
import android.net.Uri;
import android.os.*;
import android.provider.Settings;
import android.view.*;
import android.widget.Toast;

// 只管理悬浮入口。没有采音器、不接触剪贴板，点击只能唤起前台页面。
public final class Bubble extends Service {
    private static final String CHANNEL="voicepen-bubble";
    static volatile boolean visible;
    static int tone;
    private static long tapTime=-10000;
    private static boolean appVisible;
    private static java.lang.ref.WeakReference<View> overlayView=new java.lang.ref.WeakReference<>(null);
    static void foreground(boolean showing){
        appVisible=showing;
        View view=overlayView.get();
        if(view!=null) view.setVisibility(showing?View.GONE:View.VISIBLE);
    }
    private WindowManager manager;
    private View bubble;
    private WindowManager.LayoutParams layout;
    private float startX,startY;
    private int initialX,initialY;
    private boolean moved;
    static boolean takeTap(){ return takeDeadline()!=0; }
    static long takeDeadline(){
        long time=tapTime;
        tapTime=-10000;
        long age=SystemClock.uptimeMillis()-time;
        return age>=0 && age<2500 ? time+2500 : 0;
    }
    static void toggle(Activity app,boolean enabled){
        Intent service=new Intent(app,Bubble.class);
        if(!enabled){ app.stopService(service); return; }
        if(!Settings.canDrawOverlays(app)){
            Toast.makeText(app,"允许显示在其他应用上层后，请返回再次开启",Toast.LENGTH_LONG).show();
            try {
                app.startActivity(new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,Uri.parse("package:"+app.getPackageName())));
            } catch(ActivityNotFoundException ex) {
                Toast.makeText(app,"此设备不支持悬浮权限入口",Toast.LENGTH_SHORT).show();
            }
            return;
        }
        try { app.startForegroundService(service); }
        catch(RuntimeException ex){ Toast.makeText(app,"系统未允许悬浮键",Toast.LENGTH_SHORT).show(); }
    }
    @Override public IBinder onBind(Intent intent){ return null; }
    @Override public int onStartCommand(Intent intent,int flags,int id){
        if(intent==null || "close".equals(intent.getAction()) || !Settings.canDrawOverlays(this)){
            stopSelf();return START_NOT_STICKY;
        }
        if(visible) return START_NOT_STICKY;
        try {
            NotificationManager notices=getSystemService(NotificationManager.class);
            notices.createNotificationChannel(new NotificationChannel(CHANNEL,"悬浮语音键",NotificationManager.IMPORTANCE_LOW));
            PendingIntent close=PendingIntent.getService(this,0,new Intent(this,Bubble.class).setAction("close"),
                    PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
            Notification note=new Notification.Builder(this,CHANNEL).setSmallIcon(R.drawable.voicepen)
                .setContentTitle(MainActivity.APP_NAME+" · 悬浮键已开启").setContentText("轻点进入听写，拖动调整位置")
                .setOngoing(true).addAction(new Notification.Action.Builder(null,"关闭",close).build()).build();
            startForeground(11,note);
            Display display=getSystemService(android.hardware.display.DisplayManager.class).getDisplay(Display.DEFAULT_DISPLAY);
            Context overlay=createDisplayContext(display).createWindowContext(WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,null);
            manager=overlay.getSystemService(WindowManager.class);
            Glass glass=new Glass(getResources().getDisplayMetrics().density);
            int size=Math.round(glass.d(65));
            bubble=new View(overlay){
                @Override protected void onDraw(Canvas canvas){
                    float center=getWidth()/2f,r=glass.d(25);
                    glass.dark=tone==2 || (tone==0 && (getResources().getConfiguration().uiMode &
                            android.content.res.Configuration.UI_MODE_NIGHT_MASK)==android.content.res.Configuration.UI_MODE_NIGHT_YES);
                    glass.lens(canvas,center,center,r);
                    glass.mic(canvas,center,center,r*1.25f);
                }
            };
            bubble.setContentDescription(MainActivity.APP_NAME+" 悬浮语音键");
            bubble.setSoundEffectsEnabled(false);
            bubble.setOnClickListener(v->{
                if(appVisible || getSystemService(KeyguardManager.class).isKeyguardLocked()) return;
                tapTime=SystemClock.uptimeMillis();
                try {
                    startActivity(new Intent(this,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK|
                            Intent.FLAG_ACTIVITY_REORDER_TO_FRONT|Intent.FLAG_ACTIVITY_SINGLE_TOP));
                } catch(RuntimeException ex) {
                    tapTime=-10000;
                    Toast.makeText(this,"请从桌面打开"+MainActivity.APP_NAME,Toast.LENGTH_SHORT).show();
                }
            });
            bubble.setOnTouchListener(this::touch);
            layout=new WindowManager.LayoutParams(size,size,WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE|WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
                    PixelFormat.TRANSLUCENT);
            layout.gravity=Gravity.TOP|Gravity.START;
            Rect bounds=manager.getCurrentWindowMetrics().getBounds();
            layout.x=bounds.width()-size;
            layout.y=bounds.height()/2;
            overlayView=new java.lang.ref.WeakReference<>(bubble);
            foreground(appVisible);
            manager.addView(bubble,layout);
            visible=true;
        } catch(RuntimeException e){
            Toast.makeText(this,"悬浮键未开启，请检查系统限制",Toast.LENGTH_SHORT).show();
            stopSelf();
        }
        return START_NOT_STICKY;
    }
    private boolean touch(View v, MotionEvent event){
        float x=event.getRawX(),y=event.getRawY();
        if(event.getActionMasked()==MotionEvent.ACTION_DOWN){
            startX=x; startY=y;
            initialX=layout.x;initialY=layout.y;
            moved=false;
        } else if(event.getActionMasked()==MotionEvent.ACTION_CANCEL || event.getPointerCount()>1 ||
                  (event.getFlags()&MotionEvent.FLAG_CANCELED)!=0){
            moved=true;
        } else {
            if(Math.hypot(x-startX,y-startY)>ViewConfiguration.get(this).getScaledTouchSlop()) moved=true;
            if(moved){
                Rect screen=manager.getCurrentWindowMetrics().getBounds();
                layout.x=Math.max(0,Math.min(screen.width()-layout.width,initialX+Math.round(x-startX)));
                layout.y=Math.max(0,Math.min(screen.height()-layout.height,initialY+Math.round(y-startY)));
                try{ manager.updateViewLayout(bubble,layout); }
                catch(RuntimeException ex){ stopSelf(); }
            } else if(event.getActionMasked()==MotionEvent.ACTION_UP) v.performClick();
        }
        return true;
    }
    @Override public void onDestroy(){
        visible=false;
        overlayView.clear();
        tapTime=-10000;
        if(bubble!=null && bubble.isAttachedToWindow()) manager.removeView(bubble);
        stopForeground(STOP_FOREGROUND_REMOVE);
        super.onDestroy();
    }
}
