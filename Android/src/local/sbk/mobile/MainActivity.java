package local.sbk.mobile;

import android.Manifest;
import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.content.res.ColorStateList;
import android.graphics.drawable.RippleDrawable;
import android.os.*;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.text.InputFilter;
import android.text.InputType;
import android.graphics.drawable.GradientDrawable;
import android.view.inputmethod.EditorInfo;
import android.view.*;
import android.widget.*;
import java.util.function.Consumer;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;

public class MainActivity extends Activity implements Phone.UI {
    static final String APP_NAME="言漾";
    Link link;
    Home home;
    Phone phone;
    private Cues cues;
    final Haptics haptics=new Haptics();
    private boolean soundEnabled;
    private Phone.Mode lastMode;
    private final Consumer<Boolean> blurListener=this::updateGlass;
    private boolean blurred, foreground;
    boolean started;
    private AlertDialog sheet;
    private LinearLayout pairing;
    private Scanner scanner;
    private boolean scanAfterGrant;
    private boolean sticky;
    private int retries;
    private static final int PICK_KEY=71, PICK_LIST=72;
    private Stations stations;
    private byte[] pendingKey;
    private boolean damagedSites, readingSite;
    private File stationFile(){return new File(getNoBackupFilesDir(),"stations");}
    // 只跟随当前默认网络。新网络可先于旧网络的 onLost 到达，旧回调不能断掉新会话。
    static final class NetworkWatch extends ConnectivityManager.NetworkCallback {
        private final ConnectivityManager manager;
        private final Consumer<Boolean> listener;
        private Network current;
        private boolean validated,registered,lost;
        boolean active(){ return registered; }
        boolean unavailable(){ return registered && lost; }
        NetworkWatch(Context context,Handler handler,Consumer<Boolean> listener){
            this.listener=listener;
            manager=context.getSystemService(ConnectivityManager.class);
            if(manager==null) return;
            try {
                current=manager.getActiveNetwork();
                manager.registerDefaultNetworkCallback(this,handler);
                registered=true;
            } catch(RuntimeException ignored){ }
        }
        @Override public void onAvailable(Network network){
            if(!registered) return;
            boolean changed=current!=null && !network.equals(current);
            current=network;
            lost=false;
            validated=false;
            listener.accept(changed);
        }
        @Override public void onLost(Network network){
            if(!registered || !network.equals(current)) return;
            current=null;
            lost=true;
            validated=false;
            listener.accept(true);
        }
        @Override public void onCapabilitiesChanged(Network network,NetworkCapabilities capabilities){
            if(!registered || !network.equals(current)) return;
            boolean next=capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED);
            if(next && !validated) listener.accept(false);
            validated=next;
        }
        void close(){
            if(!registered) return;
            registered=false;
            try {manager.unregisterNetworkCallback(this);} catch(RuntimeException ignored){}
        }
    }
    private NetworkWatch networks;
    private void watchNetwork(){
        if(networks!=null) return;
        networks=new NetworkWatch(this,ui,changed->{
            if(!Bubble.watches(phone)) networkChanged(changed);
        });
    }
    void networkChanged(boolean changed){
        if(!sticky || !(link instanceof Direct) || !unlocked()) return;
        Direct direct=(Direct)link;
        if(changed) direct.networkChanged();
        if(direct.status()==Link.Status.OFFLINE){ retries=0;resumeConnection(); }
    }
    private void unwatchNetwork(){
        if(networks!=null) networks.close();
        networks=null;
    }
    private final Runnable reconnect=this::resumeConnection;
    private TextView statusText;
    private final Handler ui=new Handler(Looper.getMainLooper());
    private TextView sheetHint;
    private String lastNotice="";
    private boolean deniedShown;
    private String deferredIssue;
    private String waitingFor;
    private ClipImage image;
    private long imageUntil;
    private final Runnable expireImage=()->cancelImage("图片传输超时，未留板");
    private final BroadcastReceiver screenOff=new BroadcastReceiver(){
        @Override public void onReceive(Context context, Intent intent){
            if(Intent.ACTION_SCREEN_OFF.equals(intent.getAction())){
                home.active(false);
                haptics.reset();
                cues.silence();
                ui.removeCallbacks(reconnect);
                home.resetTouch();
                phone.background();
                closeScan();
                if(link instanceof Direct) ((Direct)link).disconnect();
            }
        }
    };
    private final Runnable deadline=()->{ if(waitingFor!=null) phone.failed(waitingFor); };

    private byte[] asset(String name,int limit) throws IOException {
        try(InputStream in=getAssets().open("Relay/"+name)){
            ByteArrayOutputStream data=new ByteArrayOutputStream();
            byte[] buffer=new byte[2048];
            int count;
            while((count=in.read(buffer))!=-1){
                if(data.size()+count>limit) throw new IOException();
                data.write(buffer,0,count);
            }
            return data.toByteArray();
        }
    }
    protected Link createLink() {
        Wire.RelaySite site=null;
        try {
            site=new Wire.RelaySite(new String(asset("endpoint.txt",262),StandardCharsets.US_ASCII),asset("server.der",65536));
        } catch(IOException|GeneralSecurityException ignored){ /* 未预置有效站点时保留直连。 */ }
        if(damagedSites || stations!=null) site=damagedSites?null:stations.current();
        Handler events=new Handler(Looper.getMainLooper());
        return new Direct(new PhoneKeys(getApplicationContext()),events::post,site);
    }
    protected Capture createCapture() { return new AudioInput(this); }
    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().setDecorFitsSystemWindows(false);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        // 前台与悬浮共用同一会话，避免重连、第二条麦路或重建后重发。
        phone=Bubble.shared();
        try { stations=Stations.load(stationFile()); }
        catch(IOException|GeneralSecurityException|RuntimeException invalid){damagedSites=true;}
        boolean reuse=phone!=null;
        link=reuse?phone.link:createLink();
        cues=new Cues(this);
        cues.volume(getPreferences(MODE_PRIVATE).getInt("cueVolume",80));
        soundEnabled=getPreferences(MODE_PRIVATE).getBoolean("sounds",true);
        if(!reuse) phone=new Phone(link,createCapture(),this,Phone.DraftStore.process);
        haptics.enable(getPreferences(MODE_PRIVATE).getBoolean("haptics",true));
        home=new Home(this);
        setContentView(home);
        refreshTheme();
        sticky=getPreferences(MODE_PRIVATE).getBoolean("resume",true);
        if(!reuse && link instanceof Direct){
            Direct direct=(Direct)link;
            SharedPreferences prefs=getPreferences(MODE_PRIVATE);
            if(direct.paired() && !direct.relayOnly() && direct.binding().equals(prefs.getString("routePeer",""))){
                if(prefs.getBoolean("useBackup",false)){
                    if(!direct.route(Direct.AUTO)) enableResume(false);
                } else if(prefs.getBoolean("useRelay",false)){
                    if(!direct.route(Direct.RELAY)) enableResume(false);
                } else if(prefs.getBoolean("useRemote",false) && !direct.route(prefs.getString("remote",""))) enableResume(false);
            }
        }
        if(!reuse) phone.attach();
        if(Build.VERSION.SDK_INT>=33) {
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT,()->{
                    if(phone.mode==Phone.Mode.IDLE) finish(); else phone.cancel();
                });
        }
    }
    @Override protected void onStart() {
        super.onStart();
        started=true;
        Bubble.enter(this);
        watchNetwork();
        getWindowManager().addCrossWindowBlurEnabledListener(blurListener);
        IntentFilter filter=new IntentFilter(Intent.ACTION_SCREEN_OFF);
        if(Build.VERSION.SDK_INT>=33) registerReceiver(screenOff,filter,Context.RECEIVER_NOT_EXPORTED);
        else registerReceiver(screenOff,filter);
    }
    @Override protected void onResume() {
        super.onResume();
        foreground=true;
        Bubble.warm(this);
        home.active(unlocked());
        if(soundEnabled) cues.prepare();
        if(sheet!=null && sheet.isShowing()) sheet.dismiss();
        retries=0;
        resumeConnection();
        home.post(this::pendingScan);
        if(deferredIssue!=null){String issue=deferredIssue;deferredIssue=null;problem(issue);}
    }
    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if(focused && foreground && Bubble.enabled(this)) Bubble.warm(this);
        if(home!=null) home.active(focused && foreground && unlocked());
        if(!focused){ haptics.reset(); cancelImage("已取消图片传输"); if(home!=null) home.resetTouch(); }
    }
    boolean paired(){
        return link instanceof Direct ? ((Direct)link).paired() : phone.status!=Link.Status.UNPAIRED;
    }
    boolean autoConnect(){return sticky;}
    boolean allowSide(){
        return foreground && !isFinishing() && !isDestroyed() && unlocked() && paired();
    }
    @Override public boolean speechAllowed(){
        return foreground && unlocked() &&
                checkSelfPermission(Manifest.permission.RECORD_AUDIO)==PackageManager.PERMISSION_GRANTED;
    }
    private boolean unlocked(){
        KeyguardManager lock=getSystemService(KeyguardManager.class);
        PowerManager power=getSystemService(PowerManager.class);
        return lock!=null && !lock.isKeyguardLocked() && power!=null && power.isInteractive();
    }
    private void resumeConnection(){
        ui.removeCallbacks(reconnect);
        if(foreground && !isFinishing() && sticky && link instanceof Direct && !readingSite && ((Direct)link).canRetry() &&
                !Bubble.waitingNetwork(phone,networks) &&
                link.status()==Link.Status.OFFLINE && unlocked()) ((Direct)link).connect(null);
    }
    @Override protected void onPause() {
        foreground=false;
        home.active(false);
        haptics.reset();
        cues.close();
        ui.removeCallbacks(reconnect);
        closeScan();
        home.resetTouch();
        phone.background();
        super.onPause();
    }
    @Override protected void onStop() {
        started=false;
        unwatchNetwork();
        if(Bubble.leave(this)){
            ui.removeCallbacks(deadline);
            waitingFor=null;
        } else if(link instanceof Direct) ((Direct)link).disconnect();
        unregisterReceiver(screenOff);
        getWindowManager().removeCrossWindowBlurEnabledListener(blurListener);
        super.onStop();
    }
    @Override protected void onDestroy() {
        cancelImage("已取消图片传输");
        ui.removeCallbacksAndMessages(null);
        if (sheet!=null) sheet.dismiss();
        if(!Bubble.detach(this)) phone.close();
        super.onDestroy();
    }
    @Override public void onConfigurationChanged(Configuration next) {
        super.onConfigurationChanged(next);
        home.resetTouch();
        refreshTheme();
        home.requestLayout();
    }
    @Override @SuppressWarnings("deprecation") public void onBackPressed() {
        if(phone.mode!=Phone.Mode.IDLE) phone.cancel(); else super.onBackPressed();
    }
    boolean dark() {
        int mode=getPreferences(MODE_PRIVATE).getInt("tone",0);
        return mode==2 || (mode==0 && (getResources().getConfiguration().uiMode &
                Configuration.UI_MODE_NIGHT_MASK)==Configuration.UI_MODE_NIGHT_YES);
    }
    private void refreshTheme() {
        int bars=WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS|WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
        WindowInsetsController controller=getWindow().getInsetsController();
        if(controller!=null) controller.setSystemBarsAppearance(dark()?0:bars,bars);
        Bubble.tone=getPreferences(MODE_PRIVATE).getInt("tone",0);
        home.theme(dark());
        updateGlass(getWindowManager().isCrossWindowBlurEnabled());
    }
    private void updateGlass(boolean enabled) {
        blurred=enabled;
        getWindow().setBackgroundBlurRadius(enabled ? Math.round(home.glass.d(26)) : 0);
        home.blur=enabled;
        home.invalidate();
    }
    @Override public void update() {
        if(phone.mode!=lastMode && phone.mode==Phone.Mode.RECORDING) cues.silence();
        lastMode=phone.mode;
        home.update();
        if(!phone.preparingImage()){
            if(image!=null) image.cancel();
            image=null;
            imageUntil=0;
            ui.removeCallbacks(expireImage);
        }
        ui.removeCallbacks(reconnect);
        if(phone.status!=Link.Status.READY) deniedShown=false;
        if(phone.status==Link.Status.READY){
            retries=0;
            if(!sticky && link instanceof Direct) enableResume(true);
        } else if(foreground && sticky && link instanceof Direct && ((Direct)link).canRetry() && phone.status==Link.Status.OFFLINE){
            String route=((Direct)link).route();
            boolean relay=Direct.RELAY.equals(route) || Direct.AUTO.equals(route);
            if(retries<3 || relay){
                long delay=1200L<<retries;
                ui.postDelayed(reconnect,relay?Math.max(6000L,delay):delay);
                retries=Math.min(retries+1,5);
            }
        }
        if(phone.status==Link.Status.UNPAIRED && !paired()) Bubble.closeFor(this);
        if(sheet!=null && sheet.isShowing() && pairing!=null) refreshPairing();
        String id=phone.busy()?phone.pending:null;
        if(!java.util.Objects.equals(waitingFor,id)) {
            ui.removeCallbacks(deadline);
            waitingFor=id;
            if(id!=null) ui.postDelayed(deadline,30000);
        }
    }
    @Override public void level(float value) { home.volume(value); }
    @Override public void feedback(Phone.Cue cue) {
        if(!foreground || !unlocked() || !hasWindowFocus()) return;
        if(soundEnabled) cues.play(cue);
        home.feedback(cue);
    }
    @Override public void stopGesture(){
        home.stopPad();
        if(deniedShown) return;
        deniedShown=true;
        problem("请在 Mac 的「连接手机」允许本次触控并检查输入位置");
    }
    void problem(String message){
        if(!foreground){deferredIssue=message;return;}
        if(sheet!=null && sheet.isShowing()) notice(message);
        else {lastNotice=message;home.problem(message);}
    }
    @Override public void notice(String message) {
        lastNotice=message;
        if(!foreground) return;
        if(sheet!=null && sheet.isShowing() && sheetHint!=null){
            sheetHint.setText(message);sheetHint.setVisibility(View.VISIBLE);
        } else home.setStateDescription(message);
    }
    @Override public void requirePairing() { settings(); }

    void voice() {
        switch(phone.mode) {
            case IDLE:
                if(!foreground || !phone.available()) return;
                KeyguardManager lock=getSystemService(KeyguardManager.class);
                if(lock!=null && lock.isKeyguardLocked()) { problem("请解锁后再开始"); return; }
                if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED) {
                    requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},11);
                    return;
                }
                phone.record();
                break;
            case RECORDING: if(!phone.earlyTap()) phone.end(Phone.End.ORIGINAL); break;
            default: break;
        }
    }
    @Override public void onRequestPermissionsResult(int code,String[] names,int[] grants) {
        super.onRequestPermissionsResult(code,names,grants);
        if(code==12){
            scanAfterGrant=grants.length>0 && grants[0]==PackageManager.PERMISSION_GRANTED;
            home.post(()->{if(scanAfterGrant) pendingScan(); else problem("未允许相机，可手动输入配对码");});
        }
        if(code==16) home.post(()->notice(grants.length>0 && grants[0]==PackageManager.PERMISSION_GRANTED ?
                "已开启来电停录":"仅按系统通话模式和音频焦点停录"));
        if(code==15) home.post(()->Bubble.warm(this));
        if(code==11) home.post(()->problem(grants.length>0 && grants[0]==PackageManager.PERMISSION_GRANTED ?
                "麦克风已允许，请轻点开始":"未允许麦克风，未录音"));
    }
    @Override public boolean imageAllowed(){
        return foreground && !isFinishing() && hasWindowFocus() && unlocked() &&
                SystemClock.elapsedRealtime()<imageUntil;
    }
    private void cancelImage(String reason){
        if(phone!=null) phone.cancelImage(reason);
    }
    private void sendImage(android.net.Uri uri){
        if(uri==null || !"content".equals(uri.getScheme()) || uri.getAuthority()==null){
            problem("仅支持剪贴板中的单张本地图片");return;
        }
        imageUntil=SystemClock.elapsedRealtime()+12000;
        String id=phone.beginImage();
        if(id==null) return;
        ui.postDelayed(expireImage,12000);
        ClipImage job=new ClipImage();
        image=job;
        if(!job.read(getContentResolver(),uri,bytes->ui.post(()->{
            if(image!=job || !id.equals(phone.pending)) return;
            image=null;
            if(bytes==null) cancelImage("请使用可读取的单张 PNG 或 JPEG，最多 4 MiB 和 419 万像素");
            else phone.image(id,bytes);
        }))) cancelImage("无法读取图片，请稍后再试");
    }
    void copyDraft(String value) {
        if(!foreground || !unlocked() || !phone.needsLocal() || value.trim().isEmpty()) return;
        ClipData clip=ClipData.newPlainText("言漾草稿",value);
        android.os.PersistableBundle extras=new android.os.PersistableBundle();
        extras.putBoolean("android.content.extra.IS_SENSITIVE",true);
        clip.getDescription().setExtras(extras);
        try {
            getSystemService(ClipboardManager.class).setPrimaryClip(clip);
            notice("已复制到手机，未发送");
        } catch(RuntimeException denied) { problem("无法复制，草稿已保留"); }
    }
    void sendClipboard() {
        if(link.voiceOnly()){ problem("跨网不传剪贴板，不读取剪贴板"); return; }
        if(!foreground || phone.mode!=Phone.Mode.IDLE || !phone.available()) return;
        try {
            ClipData clip=getSystemService(ClipboardManager.class).getPrimaryClip();
            if(clip==null || clip.getItemCount()!=1) { problem("仅可发送一条文字、链接或一张图片"); return; }
            PersistableBundle extras=clip.getDescription().getExtras();
            if(extras!=null && extras.getBoolean("android.content.extra.IS_SENSITIVE",false)){
                problem("已保护敏感剪贴内容"); return;
            }
            ClipData.Item item=clip.getItemAt(0);
            if(clip.getDescription().hasMimeType("image/*")){
                if(item.getIntent()!=null){ problem("不支持此剪贴内容"); return; }
                sendImage(item.getUri());
                return;
            }
            CharSequence text=item.getText();
            if(text==null && item.getUri()!=null) {
                String scheme=item.getUri().getScheme();
                if("https".equalsIgnoreCase(scheme) || "http".equalsIgnoreCase(scheme)) text=item.getUri().toString();
            }
            if(text==null) { problem("仅可发送文字或链接"); return; }
            phone.clipboard(text.toString());
        } catch(SecurityException ex) { problem("系统未允许访问剪贴板"); }
    }
    private void closeScan(){
        if(scanner!=null) scanner.close();
        scanner=null;
    }
    private void pendingScan(){
        if(scanAfterGrant && foreground){ scanAfterGrant=false; scan(); }
    }
    private void scan(){
        if(!foreground || phone.busy() || phone.mode==Phone.Mode.RECORDING) return;
        if(checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED){
            requestPermissions(new String[]{Manifest.permission.CAMERA},12);
            return;
        }
        closeScan();
        scanner=new Scanner(this,dark(),value->{
            scanner=null;
            if(!foreground) return;
            if(value==null) problem("无法打开相机，可手动输入配对码");
            else ((Direct)link).connect(value);
            settings();
        });
        scanner.show();
    }
    private int dp(float value){ return Math.round(home.glass.d(value)); }
    private GradientDrawable surface(int color,int radius){
        GradientDrawable drawable=new GradientDrawable();
        drawable.setColor(color); drawable.setCornerRadius(dp(radius));
        return drawable;
    }
    private TextView text(String title,int size,boolean subtle){
        TextView label=new TextView(this);
        label.setText(title);
        label.setTextSize(size);
        label.setTextColor(subtle?home.glass.subtle():home.glass.ink());
        label.setLineSpacing(dp(2),1);
        return label;
    }
    private int neutral(){return dark()?0xff1c3859:0xffe1edff;}
    private void styleSwitch(Switch control){
        int[][] states={{android.R.attr.state_checked},{}};
        control.setHapticFeedbackEnabled(false);
        control.setMinHeight(dp(48));
        control.setTextColor(home.glass.ink());
        control.setTextSize(16);
        // 原生轨道在部分主题中自带透明度。只换轨道材质，保留 Switch 的动作和按压反馈。
        GradientDrawable track=surface(neutral(),12);
        track.setSize(dp(46),dp(22));
        track.setColor(new ColorStateList(states,dark()?
                new int[]{0xff167aba,0xff53687e}:new int[]{0xff1063ba,0xff647c9b}));
        control.setTrackTintList(null);
        control.setTrackDrawable(track);
        control.setSwitchMinWidth(dp(46));
        control.setThumbTintList(new ColorStateList(states,dark()?
                new int[]{0xffffffff,0xffdce7f3}:new int[]{0xffffffff,0xfff7fbff}));
    }
    private TextView action(String label,boolean main,Runnable handler){
        TextView button=text(label,15,false);
        button.setGravity(Gravity.CENTER);
        button.setMinHeight(dp(48));
        button.setPadding(dp(6),dp(4),dp(6),dp(4));
        int base=main?home.glass.primary():neutral();
        button.setBackground(new RippleDrawable(ColorStateList.valueOf(0x357bbfff),surface(base,24),null));
        if(main) button.setTextColor(home.glass.onPrimary());
        button.setOnClickListener(v->{
            haptics.touch(v,main?Haptics.Touch.ACCEPT:Haptics.Touch.TAP);
            handler.run();
        });
        button.setFocusable(true);
        return button;
    }
    private void row(LinearLayout parent,TextView... choices){
        LinearLayout line=new LinearLayout(this);
        for(int i=0;i<choices.length;i++){
            LinearLayout.LayoutParams params=new LinearLayout.LayoutParams(0,-2,1);
            if(i>0) params.leftMargin=dp(8);
            line.addView(choices[i],params);
        }
        line.setPadding(0,dp(10),0,0);
        parent.addView(line);
    }
    private void showSheet(String title,LinearLayout column){
        showSheet(title,column,pairing!=null);
    }
    private void showSheet(String title,LinearLayout column,boolean main){
        ScrollView scroll=new ScrollView(this){
            private boolean edge;
            @Override public boolean onTouchEvent(MotionEvent e){
                if(e.getActionMasked()==MotionEvent.ACTION_DOWN) edge=false;
                return super.onTouchEvent(e);
            }
            @Override protected boolean overScrollBy(int dx,int dy,int x,int y,int rx,int ry,int mx,int my,boolean touch){
                boolean hit=touch && ry>0 && (y+dy<0 || y+dy>ry);
                if(hit && !edge) haptics.touch(this,Haptics.Touch.EDGE);
                edge=hit;
                return super.overScrollBy(dx,dy,x,y,rx,ry,mx,my,touch);
            }
            @Override protected void onMeasure(int w,int h){
                int available=home.settingsHeight()-dp(8);
                if(main && available>0) h=MeasureSpec.makeMeasureSpec(Math.min(available,
                    MeasureSpec.getMode(h)==MeasureSpec.UNSPECIFIED?available:MeasureSpec.getSize(h)),MeasureSpec.AT_MOST);
                super.onMeasure(w,h);
            }
        };
        scroll.addView(column);
        int pad=dp(18);
        // 把圆角留白留在视口内，上滑时尾行和滚动条均避开窗口圆角。
        scroll.setPadding(0,dp(9),0,dp(13));
        scroll.setClipToPadding(true);
        column.setPadding(pad,dp(9),pad,dp(15));
        TextView heading=text(title,21,false);
        heading.setTypeface(android.graphics.Typeface.create("sans-serif-medium",0));
        heading.setPadding(0,0,0,dp(10));
        column.addView(heading,0);
        sheetHint=text("",13,true);
        sheetHint.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        sheetHint.setVisibility(View.GONE);
        sheetHint.setPadding(0,0,0,dp(8));
        column.addView(sheetHint,1);
        sheet=new AlertDialog.Builder(this,dark()?android.R.style.Theme_Material_Dialog_Alert:
                android.R.style.Theme_Material_Light_Dialog_Alert).setView(scroll).create();
        Window window=sheet.getWindow();
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        window.setBackgroundDrawable(surface(dark()?0xff0c2038:0xfff4f8ff,26));
        window.setDimAmount(.16f);
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        window.setGravity(Gravity.TOP|Gravity.RIGHT);
        window.setWindowAnimations(0);
        // 保留模态窗口拦截面板外的触摸，滑动关闭或点背景均不会传给首页。
        window.clearFlags(WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL);
        sheet.show();
        int margin=dp(14);
        WindowManager.LayoutParams params=window.getAttributes();
        params.x=margin;
        params.y=dp(8);
        params.width=Math.min(dp(380),getResources().getDisplayMetrics().widthPixels-margin*2);
        window.setAttributes(params);
        View surface=window.getDecorView();
        View.OnLayoutChangeListener reposition=(v,l,t,r,b,ol,ot,or,ob)->{
            if(window!=null && surface.isAttachedToWindow()){
                window.setLayout(Math.min(dp(380),home.getWidth()-margin*2),-2);
                scroll.requestLayout();
            }
        };
        home.addOnLayoutChangeListener(reposition);
        sheet.setOnDismissListener(d->home.removeOnLayoutChangeListener(reposition));
        if(android.animation.ValueAnimator.areAnimatorsEnabled()){
            surface.setPivotY(0);surface.setPivotX(params.width-dp(25));
            surface.setScaleX(.94f);surface.setScaleY(.9f);surface.setAlpha(.16f);
            surface.animate().scaleX(1).scaleY(1).alpha(1).setDuration(165).start();
        }
    }
    private void manual(){
        sheet.dismiss(); pairing=null;
        LinearLayout column=new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        column.addView(text("可粘贴 Mac 显示的配对码。",14,true));
        EditText input=new EditText(this);
        input.setHint("sbk1:…  /  sbkr1:…");
        input.setHintTextColor(home.glass.subtle());
        input.setBackgroundTintList(ColorStateList.valueOf(home.glass.primary()));
        input.setSingleLine(true);
        input.setTextColor(home.glass.ink());
        input.setSaveEnabled(false);
        input.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        input.setInputType(InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_PASSWORD|InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        input.setImeOptions(EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING|EditorInfo.IME_FLAG_NO_EXTRACT_UI);
        input.setFilters(new InputFilter[]{new InputFilter.LengthFilter(256)});
        column.addView(input);
        row(column,action("取消",false,()->sheet.dismiss()),action("连接",true,()->{
            String value=input.getText().toString().trim();
            if(!Wire.validInvitation(value)){input.setError("请检查完整配对码");return;}
            input.setText("");
            sheet.dismiss();
            ((Direct)link).connect(value);
            settings();
        }));
        showSheet("输入配对码",column);
    }
    private void enableResume(boolean on){
        if(!on) ui.removeCallbacks(reconnect);
        sticky=on;
        getPreferences(MODE_PRIVATE).edit().putBoolean("resume",on).apply();
    }
    private boolean stationIdle(){
        return foreground && !isFinishing() && !isDestroyed() && unlocked() && link instanceof Direct &&
                phone.mode==Phone.Mode.IDLE && phone.pending==null && !damagedSites && !readingSite;
    }
    // 只按已加载且有效的站点显示。已导入的清单即使过期或损坏也不回退。
    private boolean usingBundledSite(){
        return stations==null && !damagedSites && link instanceof Direct && ((Direct)link).hasSite();
    }
    private void stationMenu(){
        if(!stationIdle()){notice("请先结束听写、配对或草稿操作");return;}
        sheet.dismiss();pairing=null;
        LinearLayout column=new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        if(stations!=null){
            final Stations current=stations;
            column.addView(text("清单版本 "+current.serial+(current.current().valid()?" · 两端请选择同一站点":" · 已过期，跨网已停止"),15,true));
            for(int i=0;i<current.sites.length;i++){
                final int index=i;
                String name=(i==0?"主站":"备用站")+(i==current.index?" · 当前":"");
                TextView item=action(name,i==current.index,()->{
                    try { applyStation(current.select(index),current); }
                    catch(IOException|GeneralSecurityException invalid){notice("站点已失效，请导入新清单");}
                });
                item.setEnabled(current.current().valid() && i!=current.index);
                row(column,item);
            }
        } else if(usingBundledSite()){
            String status=((Direct)link).paired()?"原配对继续使用。":"返回后即可扫描 Mac 的跨网配对码。";
            column.addView(text("已内置主站。"+status+"仅换站时需要导入新清单。",15,true));
        } else column.addView(text("首次导入请先选择独立保管的 station.pub，按可信渠道核对公钥指纹。",15,true));
        column.addView(text("换站会断开旧跨网通道。原配对保留，跨网触控须重新授权，不会补发。",14,true));
        String importTitle=stations!=null?"导入 .vrsites":usingBundledSite()?"换站时选择公钥":"选择独立公钥";
        row(column,action(importTitle,!usingBundledSite(),()->pickStation(stations==null?PICK_KEY:PICK_LIST)));
        row(column,action("返回",false,()->{sheet.dismiss();settings();}));
        showSheet("跨网站点",column,false);
    }
    private void pickStation(int code){
        if(!stationIdle()) return;
        sheet.dismiss();
        Intent pick=new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*");
        pick.putExtra(Intent.EXTRA_LOCAL_ONLY,true);
        try { startActivityForResult(pick,code); }
        catch(ActivityNotFoundException missing){pendingKey=null;notice("系统文件选择器不可用");}
    }
    @Override protected void onActivityResult(int code,int result,Intent data){
        super.onActivityResult(code,result,data);
        if(code!=PICK_KEY && code!=PICK_LIST) return;
        byte[] approved=pendingKey;
        pendingKey=null;
        android.net.Uri uri=data==null?null:data.getData();
        if(result!=RESULT_OK || uri==null || !"content".equals(uri.getScheme()) || damagedSites || readingSite) return;
        Stations previous=stations;
        readingSite=true;
        new Thread(()->{
            try(android.content.res.AssetFileDescriptor file=getContentResolver().openAssetFileDescriptor(uri,"r");
                    InputStream in=file.createInputStream()){
                int limit=code==PICK_KEY?51:Stations.MAX, n, total=0;
                byte[] buf=new byte[limit+1];
                while(total<=limit && (n=in.read(buf,total,buf.length-total))>0) total+=n;
                if(total>limit) throw new IOException();
                byte[] bytes=java.util.Arrays.copyOf(buf,total);
                if(code==PICK_KEY){
                    byte[] key=Stations.publicKey(bytes);
                    String fingerprint=Stations.fingerprint(key);
                    ui.post(()->{
                        readingSite=false;
                        resumeConnection();
                        if(!stationIdle() || stations!=null) return;
                        LinearLayout column=new LinearLayout(this);
                        column.setOrientation(LinearLayout.VERTICAL);
                        column.addView(text("请逐位核对签发方提供的 SHA-256 指纹。",15,true));
                        TextView value=text(fingerprint.substring(0,32)+"\n"+fingerprint.substring(32),14,false);
                        value.setTypeface(android.graphics.Typeface.MONOSPACE);
                        column.addView(value);
                        row(column,action("取消",false,()->sheet.dismiss()),action("一致，选清单",true,()->{
                            pendingKey=key;pickStation(PICK_LIST);
                        }));
                        showSheet("核对公钥",column,false);
                    });
                } else {
                    Stations next=Stations.install(previous,approved,bytes);
                    ui.post(()->{readingSite=false;applyStation(next,previous);});
                }
            } catch(IOException|GeneralSecurityException|RuntimeException invalid){
                ui.post(()->{readingSite=false;if(!isDestroyed()){
                    notice("未导入，请核对签名、证书、有效期和递增版本");resumeConnection();
                }});
            }
        },"voicepen-sites").start();
    }
    private void applyStation(Stations next,Stations previous){
        if(stations!=previous || !stationIdle()){notice("当前非空闲，未换站");return;}
        Direct direct=(Direct)link;
        try {
            if(!direct.switchSite(next.current(),stationIdle(),()->next.save(stationFile()))){
                notice("正在配对或清单未授权原站，未换站");resumeConnection();return;
            }
        } catch(IOException|RuntimeException failed){ notice("未能保存清单，未换站");resumeConnection();return; }
        stations=next;
        if(sheet!=null) sheet.dismiss();
        ui.removeCallbacks(reconnect);
        Bubble.cancelRetry(phone);
        retries=0;
        resumeConnection();
        notice(next.index==0?"已选择主站":"已选择备用站");
        settings();
    }
    private void saveRoute(Direct direct,String destination,boolean forget){
        boolean relay=Direct.RELAY.equals(destination),backup=Direct.AUTO.equals(destination);
        if(!direct.paired() || (relay || backup ? !direct.canRelay() : !destination.isEmpty() && !Wire.validRoute(destination))){
            notice("请输入域名或 IPv4 地址，端口范围为 1 至 65535");return;
        }
        if(!foreground || phone.busy() || phone.mode==Phone.Mode.RECORDING || !unlocked()) return;
        boolean reconnectNow=!forget || sticky;
        boolean keep=direct.preferLocal(destination);
        sheet.dismiss();pairing=null;
        if(!keep){
            direct.disconnect();
            if(!direct.route(destination)){ notice("线路未更改");return; }
        }
        SharedPreferences.Editor prefs=getPreferences(MODE_PRIVATE).edit();
        if(forget) prefs.remove("remote").remove("routePeer");
        else if(!destination.isEmpty()){
            prefs.putString("routePeer",direct.binding());
            if(!relay && !backup) prefs.putString("remote",destination);
        }
        prefs.putBoolean("useBackup",backup).putBoolean("useRelay",relay)
                .putBoolean("useRemote",!backup && !relay && !destination.isEmpty()).apply();
        enableResume(reconnectNow);
        retries=0;
        if(reconnectNow && !keep) direct.connect(null);
        settings();
    }
    private EditText routeField(String name,String value,boolean number){
        EditText input=new EditText(this);
        input.setText(value);
        input.setContentDescription(name);
        input.setHint(number?name:"域名或 IPv4");
        input.setTextSize(16);
        input.setTextColor(home.glass.ink());
        input.setHintTextColor(home.glass.subtle());
        input.setBackgroundTintList(ColorStateList.valueOf(home.glass.primary()));
        input.setSingleLine(true);
        input.setSaveEnabled(false);
        input.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        input.setInputType(number?InputType.TYPE_CLASS_NUMBER:
                InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_URI|InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        input.setImeOptions(EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING|EditorInfo.IME_FLAG_NO_EXTRACT_UI);
        return input;
    }
    private void addressRow(LinearLayout column,String name,EditText input){
        LinearLayout line=new LinearLayout(this);
        line.setGravity(Gravity.CENTER_VERTICAL);
        TextView title=text(name,14,true);
        input.setId(View.generateViewId());
        title.setLabelFor(input.getId());
        line.addView(title,new LinearLayout.LayoutParams(dp(54),-2));
        line.addView(input,new LinearLayout.LayoutParams(0,-2,1));
        column.addView(line);
    }
    private void routes(Direct direct,boolean editing){
        if(!direct.paired()) return;
        sheet.dismiss();pairing=null;
        SharedPreferences prefs=getPreferences(MODE_PRIVATE);
        String saved=direct.binding().equals(prefs.getString("routePeer",""))?prefs.getString("remote",""):"";
        String[] pair=Wire.validRoute(saved)?saved.split(":"):new String[]{"","38919"};
        LinearLayout column=new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        boolean relay=Direct.RELAY.equals(direct.route());
        column.addView(text("当前使用"+direct.routeName()+"，始终核验已配对 Mac。",14,true));
        TextView local=action("同网直连",direct.route().isEmpty() && !editing,()->saveRoute(direct,"",false));
        String hint;
        if(direct.canRelay()){
            row(column,local,action("切换到跨网",relay && !editing,()->saveRoute(direct,Direct.RELAY,false)));
            row(column,action("同网优先，跨网备用",Direct.AUTO.equals(direct.route()) && !editing,
                    ()->saveRoute(direct,Direct.AUTO,false)));
            hint="请先在 Mac 开启跨网备用。同网不可用时会尝试跨网，触控需单独授权。";
        } else {
            row(column,local);
            hint=direct.hasSite()?"先同网连接一次预置相同站点的 Mac，再切换跨网。":"本版未配置跨网服务";
        }
        TextView siteNote=text(hint,13,true);
        siteNote.setPadding(0,dp(7),0,dp(8));
        column.addView(siteNote);
        row(column,action("自管远程",editing,()->routes(direct,true)));
        TextView forwarding=text("已有转发地址才用",13,true);
        forwarding.setPadding(0,dp(7),0,0);
        column.addView(forwarding);
        if(editing){
            TextView note=text("填写自管主机的域名或 IPv4 地址及数据端口。",13,true);
            note.setPadding(0,dp(18),0,dp(6));
            column.addView(note);
            EditText host=routeField("地址",pair[0],false),port=routeField("端口",pair[1],true);
            addressRow(column,"地址",host);
            addressRow(column,"端口",port);
            row(column,action("保存并连接",true,()->saveRoute(direct,host.getText().toString().trim()+":"+
                    port.getText().toString().trim(),false)));
            if(!saved.isEmpty()) row(column,action("移除远程地址",false,()->saveRoute(direct,"",true)));
        }
        row(column,action("返回",false,()->{ sheet.dismiss(); settings(); }));
        showSheet("连接线路",column);
    }
    private void refreshPairing(){
        pairing.removeAllViews();
        Direct direct=link instanceof Direct?(Direct)link:null;
        String detail=direct==null?"":direct.detail();

        switch(phone.status){
            case READY: statusText.setText(detail.isEmpty()?"已连接 Mac":detail);break;
            case CONNECTING: statusText.setText(detail.isEmpty()?"正在连接 Mac":detail); break;
            case OFFLINE: statusText.setText(detail.isEmpty()?"Mac 已断开":detail);break;
            default:
                String guide=usingBundledSite()?"已内置主站。请在 Mac 选择「跨网配对…」，扫码后核对两端数字。":
                        "在 Mac 菜单栏打开"+APP_NAME+"，\n选择「连接手机」，再扫描配对码。";
                statusText.setText(detail.isEmpty()?guide:detail);
        }
        if(direct==null) return;
        if(direct.paired()){
            statusText.setText(direct.routeName()+(direct.voiceOnly()?(direct.padAllowed()?" · 触控已授权":" · 仅听写"):"")+" · "+statusText.getText());
            statusText.setPadding(0,0,0,dp(6));
            if(!direct.relayOnly()) row(pairing,action("连接线路",false,()->routes(direct,Wire.validRoute(direct.route()))));
            else pairing.addView(text("跨网支持听写。经 Mac 本次授权后，还可使用跨网触控板。同网直连和传图需同网配对。",13,true));
        }
        switch(phone.status){
            case UNPAIRED:
                if(direct.hasSite() && !usingBundledSite()) pairing.addView(text("异地首次连接请在 Mac 菜单选「跨网配对…」，双方核对数字后允许。",13,true));
                row(pairing,action("扫描配对码",true,()->{sheet.dismiss();scan();}),action("手动输入",false,this::manual));
                break;
            case CONNECTING:
                TextView cancel=action("取消连接",false,()->{enableResume(false);direct.disconnect();});
                if(direct.paired()) row(pairing,action("立即重试",true,()->{
                    if(!foreground || !unlocked() || direct.status()!=Link.Status.CONNECTING) return;
                    direct.disconnect();retries=0;enableResume(true);direct.connect(null);
                }),cancel);
                else row(pairing,cancel);
                break;
            default:
                boolean online=phone.status==Link.Status.READY;
                if(sticky){
                    TextView note=text("前台与悬浮待机会自动重连，手动断开后暂停。",13,true);
                    note.setPadding(0,dp(12),0,0);
                    pairing.addView(note);
                }
                if(sticky && !online && (Direct.RELAY.equals(direct.route()) || Direct.AUTO.equals(direct.route())))
                    row(pairing,action("暂停自动重连",false,()->{enableResume(false);direct.disconnect();}));
                row(pairing,action(online?"断开连接":Direct.ABSENT.equals(detail)?"立即重试":"重新连接",!online,()->{
                    enableResume(!online);
                    if(online) direct.disconnect(); else direct.connect(null);
                }),action("解除配对",false,()->{
                    pairing.removeAllViews();
                    row(pairing,action("保留",false,this::refreshPairing),action("确认解除",true,()->{
                        enableResume(false);
                        try { direct.forget(); getPreferences(MODE_PRIVATE).edit().remove("remote").remove("routePeer").remove("useRemote").remove("useRelay").remove("useBackup").apply(); }catch(RuntimeException error){notice(direct.paired()?"未能解除，请重试":"配对已解除，系统密钥删除未确认");}
                    }));
                }));
        }
    }
    private void draftRow(LinearLayout column,int index){
        Phone.Draft draft=phone.draftAt(index);
        String time=android.text.format.DateFormat.format("HH:mm:ss",draft.savedAt).toString();
        String label=time+"   ·   "+draft.label();
        TextView item=action(label,false,()->{
            if(!foreground || !unlocked()) return;
            sheet.dismiss();
            if(!phone.recover(draft)) notice("草稿已变化，请重新查看");
        });
        item.setContentDescription(index==0?"恢复上次草稿":"恢复较早草稿 "+(index+1));
        item.setStateDescription(label);
        item.setGravity(Gravity.START|Gravity.CENTER_VERTICAL);
        item.setPadding(dp(16),dp(5),dp(10),dp(5));
        row(column,item);
    }
    private void moreDrafts(){
        if(phone.mode!=Phone.Mode.IDLE || !foreground) return;
        sheet.dismiss();
        pairing=null;
        LinearLayout list=new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        row(list,action("返回设置",false,()->{sheet.dismiss();settings();}));
        list.addView(text("仅在手机内存中保留，点开后核对，不会自动发送。",13,true));
        for(int i=0;i<phone.draftCount();i++) draftRow(list,i);
        showSheet("手机草稿（"+phone.draftCount()+"/"+Phone.DRAFT_LIMIT+"）",list,true);
        sheet.setOnCancelListener(d->home.post(this::settings));
    }
    private void recentDrafts(LinearLayout column){
        if(phone.mode!=Phone.Mode.IDLE || phone.draftCount()==0) return;
        int count=Math.min(phone.draftCount(),home.settingsHeight()>=dp(500)?2:1);
        LinearLayout head=new LinearLayout(this);
        head.setGravity(Gravity.CENTER_VERTICAL);
        head.setPadding(0,dp(12),0,0);
        head.addView(text("手机草稿",16,false),new LinearLayout.LayoutParams(0,dp(48),1));
        if(phone.draftCount()>count)
            head.addView(action("更多",false,this::moreDrafts),new LinearLayout.LayoutParams(dp(82),dp(48)));
        column.addView(head);
        for(int i=0;i<count;i++) draftRow(column,i);
    }
    void settings() {
        if(!foreground || isFinishing() || (sheet!=null && sheet.isShowing())) return;
        if(phone.mode==Phone.Mode.RECORDING || phone.busy()) { notice("请先结束本次听写"); return; }
        home.resetTouch();
        LinearLayout column=new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        statusText=text("",15,true);
        column.addView(statusText);
        pairing=new LinearLayout(this);
        pairing.setOrientation(LinearLayout.VERTICAL);
        column.addView(pairing);
        refreshPairing();
        if(link instanceof Direct){
            if(damagedSites) column.addView(text("本机清单损坏，已暂停跨网。请通过受信安装流程恢复。",14,true));
            else {
                String siteName=stations==null?(usingBundledSite()?" · 已内置主站":""):
                        !stations.current().valid()?" · 已过期":stations.index==0?" · 主站":" · 备用站";
                row(column,action("跨网站点"+siteName,false,this::stationMenu));
            }
        }
        recentDrafts(column);
        if(!lastNotice.isEmpty()) column.addView(text(lastNotice,13,true));
        if(phone.ready() && link.voiceOnly() && !link.padAllowed())
            column.addView(text("在 Mac 的「连接手机」勾选本次允许跨网触控板。断线后需重新授权。",13,true));
        if(phone.ready() && link.padAllowed())
            column.addView(text("Mac 允许本次触控后，滑动首页移动指针，长按语音键下半部可滑选退格、复制或粘贴。",13,true));
        String[] labels={"跟随系统","浅色","深色"};
        TextView[] options=new TextView[labels.length];
        for(int i=0;i<labels.length;i++){
            int index=i;
            options[i]=action(labels[i],i==getPreferences(MODE_PRIVATE).getInt("tone",0),()->{
                getPreferences(MODE_PRIVATE).edit().putInt("tone",index).apply();
                sheet.dismiss();refreshTheme();settings();
            });
        }
        TextView appearance=text("外观",13,true);
        appearance.setPadding(0,dp(22),0,0);
        column.addView(appearance);
        row(column,options);
        Switch sound=new Switch(this);
        sound.setText("提示音");
        styleSwitch(sound);
        sound.setChecked(soundEnabled);
        TextView volumeTitle=text("提示音音量",13,true);
        SeekBar volume=new SeekBar(this);
        volume.setContentDescription("提示音音量");
        volume.setMax(100);
        ColorStateList accent=ColorStateList.valueOf(home.glass.primary());
        volume.setProgressTintList(accent);
        volume.setThumbTintList(accent);
        volume.setEnabled(soundEnabled);
        volume.setProgress(getPreferences(MODE_PRIVATE).getInt("cueVolume",80));
        volumeTitle.setText("提示音音量  "+volume.getProgress()+"%");
        volume.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener(){
            private boolean tracking;
            public void onStartTrackingTouch(SeekBar bar){tracking=true;}
            public void onProgressChanged(SeekBar bar,int value,boolean user){
                volumeTitle.setText("提示音音量  "+value+"%");
                if(user && !tracking) onStopTrackingTouch(bar);
            }
            public void onStopTrackingTouch(SeekBar bar){
                tracking=false;
                getPreferences(MODE_PRIVATE).edit().putInt("cueVolume",bar.getProgress()).apply();
                cues.volume(bar.getProgress());
                if(soundEnabled && foreground && phone.mode==Phone.Mode.IDLE) cues.preview();
            }
        });
        sound.setOnCheckedChangeListener((button,on)->{
            haptics.touch(column,on?Haptics.Touch.TOGGLE_ON:Haptics.Touch.TOGGLE_OFF);
            getPreferences(MODE_PRIVATE).edit().putBoolean("sounds",on).apply();
            soundEnabled=on;
            volume.setEnabled(on);
            if(on) cues.prepare(); else cues.close();
        });
        column.addView(sound);
        column.addView(volumeTitle);
        column.addView(volume,LinearLayout.LayoutParams.MATCH_PARENT,dp(48));
        Switch feedback=new Switch(this);
        feedback.setText("触感反馈");
        styleSwitch(feedback);
        feedback.setChecked(haptics.enabled());
        feedback.setOnCheckedChangeListener((button,on)->{
            getPreferences(MODE_PRIVATE).edit().putBoolean("haptics",on).apply();
            haptics.enable(on);
            if(on) haptics.touch(column,Haptics.Touch.TOGGLE_ON);
        });
        column.addView(feedback);
        if(getPackageManager().hasSystemFeature(PackageManager.FEATURE_TELEPHONY) &&
                checkSelfPermission(Manifest.permission.READ_PHONE_STATE)!=PackageManager.PERMISSION_GRANTED){
            row(column,action("开启来电停录（仅通话状态）",false,()->{
                sheet.dismiss();
                requestPermissions(new String[]{Manifest.permission.READ_PHONE_STATE},16);
            }));
        }
        Switch floating=new Switch(this);
        floating.setText("悬浮听写");
        styleSwitch(floating);
        floating.setMinHeight(dp(62));
        floating.setChecked(Bubble.enabled(this));
        floating.setOnCheckedChangeListener((button,enabled)->{
            haptics.touch(column,enabled?Haptics.Touch.TOGGLE_ON:Haptics.Touch.TOGGLE_OFF);
            sheet.dismiss();Bubble.toggle(this,enabled);
        });
        column.addView(floating);
        column.addView(text("配对后即可开启，授权一次。离开言漾显示竖键，回来时隐藏。琥珀点表示未就绪。临时断线自动重连，手动断开暂停重连。解锁后只待机，轻点才收音。可在通知中停止。",13,true));
        TextView detail=text(blurred?"壁纸模糊随系统调整":"已使用柔和底色，系统未开启窗口模糊",13,true);
        detail.setPadding(0,0,0,dp(6));
        column.addView(detail);
        row(column,action("完成",false,()->sheet.dismiss()));
        showSheet(APP_NAME,column);
    }
}
