package local.sbk.mobile;

import android.app.*;
import android.content.*;
import android.graphics.*;
import android.net.Uri;
import android.os.*;
import android.provider.Settings;
import android.view.*;
import android.animation.ValueAnimator;

// 只接管前台明确交出的同一条连接和采集会话。系统重建、外部 Intent 均不能开录。
public final class Bubble extends Service implements Phone.UI {
    private static final String CHANNEL="voicepen-dictation";
    private static final int NOTICE=11;
    static boolean visible;
    static int tone;
    private static Bubble running;
    private static java.lang.ref.WeakReference<MainActivity> request=new java.lang.ref.WeakReference<>(null);
    private static long token;
    private java.lang.ref.WeakReference<MainActivity> owner;
    private boolean appVisible=true;
    private Phone phone;
    private Cues cues;
    private final Haptics haptics=new Haptics();
    private final Handler ui=new Handler(Looper.getMainLooper());
    private Motion motion=new Motion();
    private Phone.Cue cue;
    private long feedbackAt,started,lastAudio;
    private Phone.Mode previous;
    private String waitingFor,caption;
    private final Runnable timeout=()->{if(waitingFor!=null) phone.failed(waitingFor);};
    private boolean sleeping,screenOff,soundEnabled;
    private Link.Status lastStatus;
    private int retries;
    private MainActivity.NetworkWatch networks;
    private final Runnable reconnect=this::connectIfNeeded;
    private final BroadcastReceiver screen=new BroadcastReceiver(){
        @Override public void onReceive(Context c,Intent event){
            screenOff=Intent.ACTION_SCREEN_OFF.equals(event.getAction());
            checkSession();
        }
    };
    // 前台与悬浮共用一个网络事件来源，切换界面时同一变更不能拆掉刚建立的新连接。
    static boolean watches(Phone client){
        return running!=null && running.phone==client && running.networks!=null && running.networks.active();
    }
    static boolean waitingNetwork(Phone client,MainActivity.NetworkWatch fallback){
        MainActivity.NetworkWatch watch=watches(client)?running.networks:fallback;
        return watch!=null && watch.unavailable();
    }
    private void connectIfNeeded(){
        ui.removeCallbacks(reconnect);
        if(running!=this || appVisible || sleeping || !permitted() || waitingNetwork(phone,null) ||
           phone.status!=Link.Status.OFFLINE || !(phone.link instanceof Direct)) return;
        ((Direct)phone.link).connect(null);
    }
    private void networkChanged(boolean changed){
        if(running!=this || sleeping || !permitted() || !(phone.link instanceof Direct)) return;
        if(appVisible){
            MainActivity app=owner.get();
            if(app!=null) app.networkChanged(changed);
            return;
        }
        if(changed) ((Direct)phone.link).networkChanged();
        if(phone.status==Link.Status.OFFLINE){ retries=0;connectIfNeeded(); }
    }
    // 只恢复仍由用户开启的这一个前台服务；不记忆点按，不恢复录音或上一笔发送。
    private void checkSession(){
        if(running!=this) return;
        if(!authorized() || phone.status==Link.Status.UNPAIRED){
            shutdown("权限或配对失效，悬浮听写已关闭");return;
        }
        boolean locked=screenOff || !unlocked();
        if(locked==sleeping) return;
        sleeping=locked;
        haptics.reset();
        ui.removeCallbacks(reconnect);
        cancelTouch(bubble);
        cue=null;
        if(locked){
            bubble.setVisibility(View.GONE);
            cues.close();
            phone.background();
            if(phone.link instanceof Direct) ((Direct)phone.link).disconnect();
            if(phone.pending!=null) phone.failed(phone.pending);
        } else if(!appVisible){
            if(soundEnabled) cues.prepare();
            bubble.setVisibility(View.VISIBLE);
            ui.post(reflow);
            connectIfNeeded();
        } else {
            MainActivity app=owner.get();
            if(app!=null) app.networkChanged(false);
        }
        notifyState();
    }
    private boolean watching;
    static Phone shared(){ return running==null?null:running.phone; }
    static void cancelRequest(MainActivity app){if(request.get()==app) request.clear();}
    static void closeFor(MainActivity app){
        cancelRequest(app);
        if(running!=null && running.owner.get()==app) running.shutdown(null);
    }
    static void enter(MainActivity app){
        Bubble b=running;
        if(b==null || b.phone!=app.phone) return;
        b.owner=new java.lang.ref.WeakReference<>(app);
        b.appVisible=true;
        b.haptics.reset();
        b.ui.removeCallbacks(b.reconnect);
        b.bubble.setVisibility(View.GONE);
        b.cues.close();
        b.ui.removeCallbacks(b.timeout);
        b.waitingFor=null;
        b.phone.present(app);
        b.notifyState();
    }
    static boolean leave(MainActivity app){
        Bubble b=running;
        if(b==null || b.phone!=app.phone) return false;
        if(b.owner.get()!=app) return true;
        b.checkSession();
        if(running!=b) return false;
        b.appVisible=false;
        b.haptics.enable(app.haptics.enabled());
        b.previous=null;
        b.cue=null;
        b.soundEnabled=app.getPreferences(MODE_PRIVATE).getBoolean("sounds",true);
        if(!b.sleeping){
            if(b.soundEnabled) b.cues.prepare();
            b.bubble.setVisibility(View.VISIBLE);
            b.ui.post(b.reflow);
        }
        b.phone.present(b);
        b.connectIfNeeded();
        return true;
    }
    static boolean detach(MainActivity app){
        if(shared()!=app.phone) return false;
        if(running.owner.get()==app) running.owner.clear();
        return true;
    }
    private WindowManager manager;
    private View bubble;
    private WindowManager.LayoutParams layout;
    // 左上角可移动范围，边界包含悬浮键完整热区。以窗口为原点，避免重复计算系统栏。
    private final Rect travel=new Rect();
    // travel 始终按全键计算。只改变覆盖窗口的实际宽度，不占用系统返回手势。
    private int fullWidth,railWidth;
    private float tucked,openingFrom;
    private boolean leftEdge,openingRail;
    private ValueAnimator folding;
    private boolean exploring(){
        android.view.accessibility.AccessibilityManager reader=getSystemService(android.view.accessibility.AccessibilityManager.class);
        return reader!=null && reader.isTouchExplorationEnabled();
    }
    private boolean idleEdge(){
        return running==this && !appVisible && !sleeping && bubble.isShown() &&
                pointer==MotionEvent.INVALID_POINTER_ID && phone.mode==Phone.Mode.IDLE &&
                (snap==null || !snap.isRunning()) && !exploring() &&
                (layout.x==travel.left || layout.x+layout.width==travel.right+fullWidth);
    }
    private final Runnable tuck=()->{
        if(idleEdge()) fold(true);
    };
    private void armEdge(){
        ui.removeCallbacks(tuck);
        // 从松手或取消计时，展开尾段与等待并行。长按时由 idleEdge 禁止计时。
        if((tucked==0 || openingRail && folding!=null && folding.isRunning()) && idleEdge())
            ui.postDelayed(tuck,3000);
    }
    private void stopFold(){
        ui.removeCallbacks(tuck);
        if(folding!=null){folding.cancel();folding=null;}
    }
    private void resizeRail(int width){
        if(layout.width==width) return;
        layout.width=width;
        layout.x=leftEdge?travel.left:travel.right+fullWidth-width;
        try{manager.updateViewLayout(bubble,layout);}
        catch(RuntimeException ex){shutdown("悬浮键位置不可用，已停止悬浮听写");}
    }
    private void fold(boolean close){
        stopFold();
        if(close) leftEdge=layout.x==travel.left;
        else resizeRail(fullWidth);
        float end=close?1:0;
        if(tucked==end || running!=this) return;
        if(!ValueAnimator.areAnimatorsEnabled() || !bubble.isShown() || appVisible || sleeping || exploring()){
            tucked=end;
            if(close) resizeRail(railWidth);
            if(bubble!=null) bubble.invalidate();
            return;
        }
        openingRail=!close;
        openingFrom=close?0:tucked;
        folding=ValueAnimator.ofFloat(tucked,end);
        // 由玻璃每段的贴附和回流曲线控制速度。点在收拢途中，从当前截面折返。
        folding.setInterpolator(null);
        folding.setDuration(close?352:Math.max(64,Math.round(208*tucked)));
        folding.addUpdateListener(a->{
            if(folding!=a || running!=this) return;
            tucked=(float)a.getAnimatedValue();
            if(close)resizeRail(fullWidth-Math.round((fullWidth-railWidth)*tucked));
            // 展开中松手、取消或触发多指时，最后一帧再续计时。按住与收音中仍不计时。
            else if(tucked==0 && !ui.hasCallbacks(tuck)) armEdge();
            if(bubble!=null)bubble.invalidate();
        });
        folding.start();
    }
    // 快点录音不必等玻璃就位；收到首帧或结果时，已经展开中的玻璃继续走完尾段。
    private void expandForUse(){
        ui.removeCallbacks(tuck);
        if(openingRail && folding!=null && folding.isRunning()) return;
        expandNow();
    }
    private void expandNow(){
        stopFold();tucked=0;
        if(running==this && layout!=null) resizeRail(fullWidth);
        if(bubble!=null)bubble.invalidate();
    }
    private final Runnable reflow=()->{
        if(running==this && !fitWindow(false) && tucked==0 && this.pointer==MotionEvent.INVALID_POINTER_ID &&
                !this.appVisible && (this.snap==null || !this.snap.isRunning())) {
            snapToSide();
            if(!ui.hasCallbacks(tuck)) armEdge();
        }
    };
    @Override public void onConfigurationChanged(android.content.res.Configuration config){
        super.onConfigurationChanged(config);
        if(bubble==null) return;
        cancelTouch(bubble);
        ui.removeCallbacks(reflow);
        ui.post(reflow);
    }
    private boolean fitWindow(boolean initial){
        WindowMetrics metrics=manager.getCurrentWindowMetrics();
        Rect bounds=metrics.getBounds();
        Insets safe=metrics.getWindowInsets().getInsetsIgnoringVisibility(
                WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout()|WindowInsets.Type.mandatorySystemGestures());
        int right=Math.max(safe.left,bounds.width()-safe.right-fullWidth);
        int bottom=Math.max(safe.top,bounds.height()-safe.bottom-layout.height);
        if(!initial && travel.left==safe.left && travel.top==safe.top && travel.right==right && travel.bottom==bottom) return false;
        boolean left=!initial && layout.x<travel.exactCenterX();
        float fraction=initial || travel.height()==0?.5f:(layout.y-travel.top)/(float)travel.height();
        stopFold();tucked=0;layout.width=fullWidth;
        travel.set(safe.left,safe.top,right,bottom);
        layout.x=left?travel.left:travel.right;
        layout.y=travel.top+Math.round(travel.height()*Math.max(0,Math.min(1,fraction)));
        if(!initial){
            cancelTouch(bubble);
            try { manager.updateViewLayout(bubble,layout); }
            catch(RuntimeException ex){ shutdown("悬浮键位置不可用，已停止悬浮听写"); }
        }
        return true;
    }
    private float startX,startY,pressX,pressY;
    private int initialX,initialY;
    private boolean moved,intercepted;
    private ValueAnimator snap;
    private void stopSnap(){
        if(snap!=null){ snap.cancel(); snap=null; }
    }
    private void snapToSide(){snapToSide(false);}
    private void snapToSide(boolean user){
        if(layout.width!=fullWidth) return;
        int end=layout.x<travel.exactCenterX()?travel.left:travel.right;
        int gap=layout.x-end;
        if(gap==0 || running!=this) return;
        stopSnap();
        if(appVisible || !bubble.isShown() || !ValueAnimator.areAnimatorsEnabled()){ place(end);armEdge();return; }
        // 以屏内的一次轻回弹收住，悬浮层不越过系统安全区，纵坐标保持释放位置。
        float rebound=Math.min(Math.abs(gap)*.08f,layout.width*.095f);
        snap=ValueAnimator.ofFloat(0,1);
        snap.setDuration(290);
        snap.setInterpolator(null);
        snap.addUpdateListener(frame->{
            if(running!=this || appVisible || frame!=snap) return;
            float t=(float)frame.getAnimatedValue();
            float offset=t<.68f?gap*(float)Math.pow(1-t/.68f,2):
                    Math.signum(gap)*rebound*(float)Math.pow(Math.sin((t-.68f)*Math.PI/.32),2);
            place(end+Math.round(offset));
            if(t>=1 && frame==snap){
                snap=null;
                if(user && !sleeping) haptics.touch(bubble,Haptics.Touch.DROP);
                armEdge();
            }
        });
        snap.start();
    }
    private void place(int value){
        int x=Math.max(travel.left,Math.min(travel.right,value));
        if(layout.x==x) return;
        layout.x=x;
        try{ manager.updateViewLayout(bubble,layout); }
        catch(RuntimeException ex){ shutdown("悬浮键位置不可用，已停止悬浮听写"); }
    }
    private int pointer=MotionEvent.INVALID_POINTER_ID;
    static void toggle(MainActivity app,boolean enabled){
        if(!enabled){ closeFor(app); return; }
        if(running!=null || !app.allowSide()){
            app.problem("请先连接 Mac 并结束当前操作");return;
        }
        if(!Settings.canDrawOverlays(app)){
            app.problem("请允许显示在其他应用上层，返回后再次开启");
            try {
                app.startActivity(new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,Uri.parse("package:"+app.getPackageName())));
            } catch(ActivityNotFoundException ex){ app.problem("此设备不支持悬浮权限入口"); }
            return;
        }
        if(!app.speechAllowed()){
            app.requestPermissions(new String[]{android.Manifest.permission.RECORD_AUDIO},15);return;
        }
        if(Build.VERSION.SDK_INT>=33 && app.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)!=
                android.content.pm.PackageManager.PERMISSION_GRANTED){
            app.requestPermissions(new String[]{android.Manifest.permission.POST_NOTIFICATIONS},15);return;
        }
        request=new java.lang.ref.WeakReference<>(app);
        try { app.startForegroundService(new Intent(app,Bubble.class).putExtra("request",++token)); }
        catch(RuntimeException ex){ request.clear(); app.problem("系统未允许悬浮听写"); }
    }
    private boolean permitted(){ return !screenOff && unlocked() && authorized(); }
    private boolean unlocked(){
        KeyguardManager lock=getSystemService(KeyguardManager.class);
        PowerManager power=getSystemService(PowerManager.class);
        return lock!=null && !lock.isKeyguardLocked() && power!=null && power.isInteractive();
    }
    private boolean authorized(){
        NotificationManager notices=getSystemService(NotificationManager.class);
        NotificationChannel channel=notices.getNotificationChannel(CHANNEL);
        return (Build.VERSION.SDK_INT<33 || checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)==
                android.content.pm.PackageManager.PERMISSION_GRANTED) &&
                checkSelfPermission(android.Manifest.permission.RECORD_AUDIO)==android.content.pm.PackageManager.PERMISSION_GRANTED &&
                Settings.canDrawOverlays(this) && notices.areNotificationsEnabled() &&
                channel!=null && channel.getImportance()!=NotificationManager.IMPORTANCE_NONE;
    }
    private Notification note(String state){
        PendingIntent stop=PendingIntent.getService(this,0,new Intent(this,Bubble.class).setAction("close"),
                PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
        return new Notification.Builder(this,CHANNEL).setSmallIcon(R.drawable.voicepen)
                .setContentTitle(MainActivity.APP_NAME+" · 悬浮听写").setContentText(state)
                .setVisibility(Notification.VISIBILITY_PRIVATE).setOngoing(true).setOnlyAlertOnce(true).setDeleteIntent(stop)
                .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
                .addAction(new Notification.Action.Builder(null,"停止悬浮听写",stop).build()).build();
    }
    @Override public IBinder onBind(Intent intent){ return null; }
    @Override public int onStartCommand(Intent intent,int flags,int id){
        if(intent==null || "close".equals(intent.getAction())){
            request.clear();shutdown(null);return START_NOT_STICKY;
        }
        if(running!=null) return START_NOT_STICKY;
        MainActivity app=request.get();
        if(app==null || token!=intent.getLongExtra("request",-1) || !app.allowSide()){
            stopSelf(id);return START_NOT_STICKY;
        }
        owner=request;
        request=new java.lang.ref.WeakReference<>(null);
        try {
            NotificationManager notices=getSystemService(NotificationManager.class);
            notices.createNotificationChannel(new NotificationChannel(CHANNEL,"悬浮听写",NotificationManager.IMPORTANCE_LOW));
            if(!permitted()){app.problem("请开启通知和麦克风权限后重试");stopSelf();return START_NOT_STICKY;}
            startForeground(NOTICE,note("已就绪 · 轻点竖键才会收音"),
                    android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE);
            phone=app.phone;
            cues=new Cues(this);
            IntentFilter lock=new IntentFilter(Intent.ACTION_SCREEN_OFF);
            lock.addAction(Intent.ACTION_USER_PRESENT);
            lock.addAction(Intent.ACTION_SCREEN_ON);
            if(Build.VERSION.SDK_INT>=33) registerReceiver(screen,lock,Context.RECEIVER_NOT_EXPORTED);
            else registerReceiver(screen,lock);
            watching=true;
            Display display=getSystemService(android.hardware.display.DisplayManager.class).getDisplay(Display.DEFAULT_DISPLAY);
            Context overlay=createDisplayContext(display).createWindowContext(WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,null);
            manager=overlay.getSystemService(WindowManager.class);
            Glass glass=new Glass(getResources().getDisplayMetrics().density);
            int size=fullWidth=Math.round(glass.d(48));
            railWidth=Math.round(glass.d(18));
            bubble=new View(overlay){
                private final Paint standby=new Paint(Paint.ANTI_ALIAS_FLAG);
                @Override public WindowInsets onApplyWindowInsets(WindowInsets insets){
                    // 窗口内的 insets 可能已被裁成零。等这一轮布局完成后读取整屏有效范围。
                    ui.removeCallbacks(reflow);
                    ui.post(reflow);
                    return super.onApplyWindowInsets(insets);
                }
                @Override public void onWindowFocusChanged(boolean focused){
                    super.onWindowFocusChanged(focused);
                    if(!focused) cancelTouch(this);
                }
                @Override protected void onFocusChanged(boolean focused,int direction,Rect prior){
                    super.onFocusChanged(focused,direction,prior);
                    if(!focused) cancelTouch(this);
                }
                @Override protected void onVisibilityChanged(View changed,int state){
                    super.onVisibilityChanged(changed,state);
                    if(state!=VISIBLE) cancelTouch(this);
                    else if(running==Bubble.this) ui.post(reflow);
                }
                @Override protected void onWindowVisibilityChanged(int state){
                    super.onWindowVisibilityChanged(state);
                    if(state!=VISIBLE) cancelTouch(this);
                    else if(running==Bubble.this) ui.post(reflow);
                }
                @Override protected void onDetachedFromWindow(){
                    cancelTouch(this);
                    super.onDetachedFromWindow();
                }
                @Override protected void onDraw(Canvas canvas){
                    glass.dark=tone==2 || (tone==0 && (getResources().getConfiguration().uiMode &
                            android.content.res.Configuration.UI_MODE_NIGHT_MASK)==android.content.res.Configuration.UI_MODE_NIGHT_YES);
                    boolean reduced=!android.animation.ValueAnimator.areAnimatorsEnabled();
                    long now=SystemClock.uptimeMillis(),elapsed=now-feedbackAt;
                    boolean live=phone.receiving();
                    boolean flash=cue!=null && elapsed<(cue==Phone.Cue.VERIFIED?940:1400);
                    if(live) motion.frame(now,reduced);
                    // 只在靠近安全边时偏移玻璃，拖到屏中仍跟手居中。触摸区不跟光学重心偏移。
                    int gap=Math.min(layout.x-travel.left,travel.right+fullWidth-layout.width-layout.x);
                    boolean left=layout.x<travel.exactCenterX();
                    float inset=glass.dock(tucked,openingFrom,left,Math.max(0,gap),getWidth(),travel.width());
                    float center=left?inset:getWidth()-inset;
                    if(isPressed()){
                        float relative=(pressX-layout.x-center)/glass.d(2*Glass.SIDE_RADIUS);
                        glass.sideLight(pressY/getHeight(),.5f-relative/(float)Math.sqrt(1+4*relative*relative));
                    }
                    canvas.save();
                    canvas.clipRect(0,0,getWidth(),getHeight());
                    glass.liquid(canvas,center,getHeight()/2f,glass.d(Glass.SIDE_RADIUS),true,isPressed(),
                            live?motion:null,phone.busy() || phone.mode==Phone.Mode.RECORDING&&!live,
                            flash?cue:null,elapsed,reduced);
                    if(!phone.ready() && !flash){
                        float x=left?Math.max(glass.d(3),center):Math.min(getWidth()-glass.d(3),center);
                        float y=getHeight()/2f;
                        canvas.scale(1-.58f*tucked,1-.58f*tucked,x,y);
                        standby.setColor(0xc0573812);
                        canvas.drawCircle(x,y,glass.d(5.5f),standby);
                        standby.setColor(0xffffdb85);
                        canvas.drawCircle(x,y,glass.d(4.1f),standby);
                    }
                    canvas.restore();
                    if(!reduced && (live || flash && cue==Phone.Cue.VERIFIED)) postInvalidateOnAnimation();
                }
            };
            bubble.setContentDescription(MainActivity.APP_NAME+" 悬浮听写");
            bubble.setSoundEffectsEnabled(false);
            bubble.setOnClickListener(v->{
                if(running!=this || v!=bubble || appVisible || !v.isShown()) return;
                checkSession();
                if(running!=this || sleeping) return;
                expandForUse();
                if(!phone.ready()){
                    feedback(Phone.Cue.NETWORK);
                    notice("正在等待连接，就绪后请再次点按");
                    connectIfNeeded();
                    return;
                }
                phone.sideTap();
            });
            bubble.setOnTouchListener(this::touch);
            layout=new WindowManager.LayoutParams(size,Math.round(glass.d(96)),WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE|WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
                    PixelFormat.TRANSLUCENT);
            layout.gravity=Gravity.TOP|Gravity.LEFT;
            layout.setFitInsetsTypes(0);
            layout.layoutInDisplayCutoutMode=WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS;
            fitWindow(true);
            bubble.setVisibility(View.GONE);
            manager.addView(bubble,layout);
            running=this;
            visible=true;
            networks=new MainActivity.NetworkWatch(this,ui,this::networkChanged);
            app.notice("悬浮听写已就绪，切到其他应用后轻点竖键开始");
            ui.post(watch);
        } catch(RuntimeException e){
            app.problem("悬浮听写未开启，请检查麦克风、通知和悬浮权限");
            shutdown(null);
        }
        return START_NOT_STICKY;
    }

    private final Runnable watch=new Runnable(){
        public void run(){
            if(running!=Bubble.this) return;
            checkSession();
            if(running!=Bubble.this) return;
            if(tucked>0 && exploring()) expandNow();
            if(tucked==0 && !ui.hasCallbacks(tuck) && idleEdge()) armEdge();
            if(!appVisible && phone.mode==Phone.Mode.RECORDING &&
                    SystemClock.uptimeMillis()-Math.max(started,lastAudio)>5000) phone.failed(phone.pending);
            ui.postDelayed(this,phone.mode==Phone.Mode.RECORDING?300:1000);
        }
    };
    @Override public boolean speechAllowed(){return running==this && !appVisible && !sleeping && phone.ready() && permitted();}
    private void notifyState(){
        if(running!=this) return;
        String state=sleeping?"锁屏暂停 · 解锁后需重新点按":
                appVisible?"竖键已隐藏 · 切到其他应用后可用":
                phone.link instanceof Direct && Direct.UNREGISTERED.equals(((Direct)phone.link).detail())?Direct.UNREGISTERED:
                phone.link instanceof Direct && Direct.WAITING.equals(((Direct)phone.link).detail())?Direct.WAITING:
                phone.link instanceof Direct && Direct.NEGOTIATING.equals(((Direct)phone.link).detail())?Direct.NEGOTIATING:
                phone.link instanceof Direct && Direct.ABSENT.equals(((Direct)phone.link).detail())?Direct.ABSENT:
                phone.link instanceof Direct && Direct.SITE_ERROR.equals(((Direct)phone.link).detail())?Direct.SITE_ERROR:
                !phone.ready()?"等待连接 · 就绪后请再次点按":
                phone.receiving()?"正在收音 · 再点竖键发送原文":
                phone.mode==Phone.Mode.RECORDING?"正在准备 · 点按取消":
                phone.mode==Phone.Mode.DRAINING?"收尾中 · 点按取消":
                phone.busy()?"等待 Mac 回执，请勿重发":phone.editing()?"有手机草稿，请回到言漾 VoxRipple 核对":
                "已就绪 · 轻点竖键开始，拖动可移位";
        if(state.equals(caption)) return;
        caption=state;
        bubble.setStateDescription(state);
        try {getSystemService(NotificationManager.class).notify(NOTICE,note(state));}
        catch(RuntimeException ex){ui.post(()->shutdown("通知不可用，已停止悬浮听写"));}
    }
    @Override public void update(){
        if(running!=this || appVisible) return;
        if(phone.status==Link.Status.UNPAIRED){ui.post(this::checkSession);return;}
        if(lastStatus!=phone.status){
            lastStatus=phone.status;
            cancelTouch(bubble);
            ui.removeCallbacks(reconnect);
            if(phone.ready()){retries=0;cue=null;}
        }
        if(!sleeping && phone.status==Link.Status.OFFLINE && !ui.hasCallbacks(reconnect) && phone.link instanceof Direct){
            ui.postDelayed(reconnect,1000L<<Math.min(5,retries));
            retries=Math.min(5,retries+1);
        }
        if(previous!=phone.mode){
            if(previous==Phone.Mode.RECORDING && phone.mode==Phone.Mode.DRAINING && !sleeping)
                haptics.touch(bubble,Haptics.Touch.STOP);
            if(phone.mode==Phone.Mode.RECORDING) haptics.reset();
            previous=phone.mode;
            if(previous==Phone.Mode.IDLE) armEdge();else expandForUse();
            cue=null;
            if(previous==Phone.Mode.RECORDING){
                cues.silence();
                motion=new Motion();
                started=SystemClock.uptimeMillis();
            }
        }
        if(phone.mode==Phone.Mode.RECORDING) motion.update(phone.text,SystemClock.uptimeMillis());
        String id=phone.busy()?phone.pending:null;
        if(!java.util.Objects.equals(id,waitingFor)){
            ui.removeCallbacks(timeout);
            waitingFor=id;
            if(id!=null) ui.postDelayed(timeout,30000);
        }
        notifyState();
        bubble.invalidate();
    }
    @Override public void level(float value){
        if(running!=this || appVisible) return;
        lastAudio=SystemClock.uptimeMillis();
        motion.audio(value,lastAudio);
        bubble.invalidate();
    }
    @Override public void feedback(Phone.Cue value){
        if(running!=this || appVisible || !permitted()) return;
        boolean opening=value==Phone.Cue.START || value==Phone.Cue.LOCAL;
        expandForUse();
        armEdge();
        if(opening) notifyState();
        cues.play(value);
        cue=opening?null:value;
        feedbackAt=SystemClock.uptimeMillis();
        haptics.cue(bubble,value);
        bubble.invalidate();
        if(cue!=null) bubble.postInvalidateDelayed(cue==Phone.Cue.VERIFIED?940:1400);
    }
    @Override public void notice(String message){
        if(running!=this || appVisible) return;
        bubble.announceForAccessibility(message);
        MainActivity app=owner.get();
        if(app!=null) app.notice(message);
    }
    @Override public void requirePairing(){notice("请回到言漾 VoxRipple 连接 Mac");}

    private void cancelTouch(View v){
        clearTouch(v);
        if(running==this && v==bubble && layout!=null){
            if(appVisible || sleeping || !v.isShown()) expandNow();
            snapToSide();
            armEdge();
        }
    }
    private void clearTouch(View v){
        stopSnap();
        pointer=MotionEvent.INVALID_POINTER_ID;
        moved=false;
        v.setPressed(false);
        v.invalidate();
    }
    private boolean touch(View v,MotionEvent event){
        int action=event.getActionMasked();
        if(!visible || v!=bubble || appVisible || v.getVisibility()!=View.VISIBLE ||
                event.getPointerCount()!=1 || (event.getFlags()&MotionEvent.FLAG_CANCELED)!=0 ||
                (action!=MotionEvent.ACTION_DOWN && action!=MotionEvent.ACTION_MOVE && action!=MotionEvent.ACTION_UP)){
            cancelTouch(v);
            return true;
        }
        // 系统配置和触摸可能交错到达。若坐标系刚变，旧抬手不能启动或结束录音。
        if(action!=MotionEvent.ACTION_MOVE && fitWindow(false)) return true;
        float x=event.getRawX(),y=event.getRawY();
        float px=event.getX(),py=event.getY();
        float screenX=layout.x+px;
        int width=v.getWidth()>0?v.getWidth():layout.width;
        int height=v.getHeight()>0?v.getHeight():layout.height;
        boolean inside=px>=0 && px<width && py>=0 && py<height;
        if(action==MotionEvent.ACTION_DOWN){
            intercepted=snap!=null && snap.isRunning();
            clearTouch(v);
            if(!inside){snapToSide();return true;}
            pointer=event.getPointerId(0);
            fold(false);
            if(running!=this) return true;
            startX=x;startY=y;
            initialX=layout.x;initialY=layout.y;
            v.setPressed(true);
            haptics.touch(v,Haptics.Touch.DOWN);
        } else if(pointer==MotionEvent.INVALID_POINTER_ID || event.getPointerId(0)!=pointer){
            cancelTouch(v);
            return true;
        }
        // 离开热区即永久放弃本次点击，仍允许后续越过拖动阈值继续移位。
        if(!moved && Math.hypot(x-startX,y-startY)>ViewConfiguration.get(this).getScaledTouchSlop()){
            moved=true;
            haptics.touch(v,Haptics.Touch.GRAB);
        }
        if(moved || !inside) v.setPressed(false);
        if(moved){
            layout.x=Math.max(travel.left,Math.min(travel.right,initialX+Math.round(x-startX)));
            layout.y=Math.max(travel.top,Math.min(travel.bottom,initialY+Math.round(y-startY)));
            try{ manager.updateViewLayout(bubble,layout); }
            catch(RuntimeException ex){ cancelTouch(v);stopSelf();return true; }
        }
        if(action==MotionEvent.ACTION_UP){
            boolean tap=v.isPressed() && inside && !moved && !intercepted;
            boolean dragged=moved;
            if(dragged) haptics.touch(v,Haptics.Touch.RELEASE);
            clearTouch(v);
            snapToSide(dragged);
            if(tap) v.performClick();
            armEdge();
        } else {
            if(v.isPressed()){pressX=screenX;pressY=py;}
            v.invalidate();
        }
        return true;
    }
    private void shutdown(String reason){
        if(reason!=null && running==this){
            bubble.announceForAccessibility(reason);
            MainActivity app=owner.get();
            if(app!=null) app.problem(reason);
        }
        release();
        stopSelf();
    }
    private void release(){
        stopFold();
        haptics.reset();
        if(networks!=null){networks.close();networks=null;}
        if(running==this){
            running=null;
            visible=false;
            MainActivity app=owner.get();
            phone.background();
            if(phone.pending!=null) phone.failed(phone.pending);
            if(app==null || app.isDestroyed()) phone.close();
            else {
                if(!appVisible && phone.link instanceof Direct) ((Direct)phone.link).disconnect();
                phone.present(app);
            }
        }
        if(bubble!=null){
            cancelTouch(bubble);
            if(bubble.isAttachedToWindow()) try {manager.removeView(bubble);}
            catch(IllegalArgumentException ignored){ /* 撤权时系统可能已先移除窗口。 */ }
            bubble=null;
        }
        if(watching){unregisterReceiver(screen);watching=false;}
        if(cues!=null) cues.close();
        ui.removeCallbacksAndMessages(null);
        stopForeground(STOP_FOREGROUND_REMOVE);
    }
    @Override public void onDestroy(){
        release();
        super.onDestroy();
    }
}
