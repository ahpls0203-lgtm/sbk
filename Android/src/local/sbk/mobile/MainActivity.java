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
    static final String APP_NAME="言漾 VoxRipple";
    Link link;
    Home home;
    Phone phone;
    private Cues cues;
    private boolean soundEnabled;
    private Phone.Mode lastMode;
    private final Consumer<Boolean> blurListener=this::updateGlass;
    private boolean blurred, foreground;
    private AlertDialog sheet;
    private LinearLayout pairing;
    private Scanner scanner;
    private boolean scanAfterGrant;
    private boolean sticky;
    private long tapUntil;
    private int retries;
    private ConnectivityManager.NetworkCallback networks;
    private void watchNetwork(){
        ConnectivityManager manager=getSystemService(ConnectivityManager.class);
        if(manager==null || networks!=null) return;
        networks=new ConnectivityManager.NetworkCallback(){
            private boolean validated;
            private void recovered(){
                if(networks!=this || !foreground || !sticky || !(link instanceof Direct) ||
                        link.status()!=Link.Status.OFFLINE || !unlocked()) return;
                retries=0;
                resumeConnection();
            }
            @Override public void onAvailable(Network network){ validated=false;recovered(); }
            @Override public void onCapabilitiesChanged(Network network,NetworkCapabilities capabilities){
                boolean next=capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED);
                if(next && !validated) recovered();
                validated=next;
            }
        };
        try {manager.registerDefaultNetworkCallback(networks,ui);}
        catch(RuntimeException ex){networks=null;}
    }
    private void unwatchNetwork(){
        if(networks==null) return;
        try { getSystemService(ConnectivityManager.class).unregisterNetworkCallback(networks); }
        catch(RuntimeException ignored){ }
        networks=null;
    }
    private final Runnable expireTap=()->{
        if(tapUntil!=0){ clearTap(); notice("连接较慢，未开始听写"); }
    };
    private final Runnable reconnect=this::resumeConnection;
    private TextView statusText;
    private final Handler ui=new Handler(Looper.getMainLooper());
    private Toast toast;
    private String waitingFor;
    private ClipImage image;
    private long imageUntil;
    private final Runnable expireImage=()->cancelImage("图片传输超时，未留板");
    private final BroadcastReceiver screenOff=new BroadcastReceiver(){
        @Override public void onReceive(Context context, Intent intent){
            if(Intent.ACTION_SCREEN_OFF.equals(intent.getAction())){
                cues.silence();
                clearTap();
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
        return new Direct(new PhoneKeys(this),action->ui.post(action),site);
    }
    protected Capture createCapture() { return new AudioInput(); }
    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().setDecorFitsSystemWindows(false);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        link=createLink();
        cues=new Cues(this);
        soundEnabled=getPreferences(MODE_PRIVATE).getBoolean("sounds",true);
        phone=new Phone(link,createCapture(),this);
        home=new Home(this);
        setContentView(home);
        refreshTheme();
        sticky=getPreferences(MODE_PRIVATE).getBoolean("resume",true);
        if(link instanceof Direct){
            Direct direct=(Direct)link;
            SharedPreferences prefs=getPreferences(MODE_PRIVATE);
            if(direct.paired() && direct.binding().equals(prefs.getString("routePeer",""))){
                if(prefs.getBoolean("useRelay",false)){
                    if(!direct.route(Direct.RELAY)) enableResume(false);
                } else if(prefs.getBoolean("useRemote",false) && !direct.route(prefs.getString("remote",""))) enableResume(false);
            }
        }
        phone.attach();
        if(Build.VERSION.SDK_INT>=33) {
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT,()->{
                    clearTap();
                    if(phone.mode==Phone.Mode.IDLE) finish(); else phone.cancel();
                });
        }
    }
    @Override protected void onStart() {
        super.onStart();
        Bubble.foreground(true);
        watchNetwork();
        getWindowManager().addCrossWindowBlurEnabledListener(blurListener);
        IntentFilter filter=new IntentFilter(Intent.ACTION_SCREEN_OFF);
        if(Build.VERSION.SDK_INT>=33) registerReceiver(screenOff,filter,Context.RECEIVER_NOT_EXPORTED);
        else registerReceiver(screenOff,filter);
    }
    @Override protected void onResume() {
        super.onResume();
        foreground=true;
        if(soundEnabled) cues.prepare();
        if(sheet!=null && sheet.isShowing()) sheet.dismiss();
        // 仅消费本进程悬浮键的一次性轻点，外部 Intent 参数不能触发收音。
        retries=0;
        resumeConnection();
        home.post(()->{ consumeTap(); pendingScan(); });
    }
    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        home.post(this::consumeTap);
    }
    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if(!focused){ clearTap(); cancelImage("已取消图片传输"); if(home!=null) home.resetTouch(); }
        else if(home!=null) home.post(this::consumeTap);
    }
    private boolean unlocked(){
        KeyguardManager lock=getSystemService(KeyguardManager.class);
        PowerManager power=getSystemService(PowerManager.class);
        return lock!=null && !lock.isKeyguardLocked() && power!=null && power.isInteractive();
    }
    private void resumeConnection(){
        ui.removeCallbacks(reconnect);
        if(foreground && !isFinishing() && sticky && link instanceof Direct &&
                link.status()==Link.Status.OFFLINE && unlocked()) ((Direct)link).connect(null);
    }
    private void clearTap(){
        Bubble.takeTap();
        tapUntil=0;
        ui.removeCallbacks(expireTap);
    }
    @Override public boolean dispatchTouchEvent(MotionEvent event){
        if(event.getActionMasked()==MotionEvent.ACTION_DOWN) clearTap();
        return super.dispatchTouchEvent(event);
    }
    private void consumeTap() {
        if(!foreground || !hasWindowFocus() || isFinishing()) return;
        long deadline=Bubble.takeDeadline();
        if(deadline==0) return;
        if(phone.mode!=Phone.Mode.IDLE || !unlocked()) return;
        if(!sticky || !(link instanceof Direct) || !((Direct)link).paired()){ settings(); return; }
        if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED){
            notice("请在"+APP_NAME+" 中点语音键，允许使用麦克风"); return;
        }
        tapUntil=deadline;
        ui.postAtTime(expireTap,tapUntil);
        finishTap();
    }
    private void finishTap(){
        if(tapUntil==0) return;
        if(!foreground || !sticky || !hasWindowFocus() || isFinishing() || !unlocked() ||
                !Bubble.visible || phone.mode!=Phone.Mode.IDLE || SystemClock.uptimeMillis()>=tapUntil ||
                checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED){
            clearTap();return;
        }
        if(phone.ready()){
            clearTap();
            phone.record();
        } else if(phone.status!=Link.Status.CONNECTING){
            clearTap();
            notice("连接未就绪，未开始听写");
        }
    }
    @Override protected void onPause() {
        foreground=false;
        cues.close();
        clearTap();
        ui.removeCallbacks(reconnect);
        closeScan();
        home.resetTouch();
        phone.background();
        super.onPause();
    }
    @Override protected void onStop() {
        Bubble.foreground(false);
        unwatchNetwork();
        if(link instanceof Direct) ((Direct)link).disconnect();
        unregisterReceiver(screenOff);
        getWindowManager().removeCrossWindowBlurEnabledListener(blurListener);
        super.onStop();
    }
    @Override protected void onDestroy() {
        cancelImage("已取消图片传输");
        ui.removeCallbacksAndMessages(null);
        if (sheet!=null) sheet.dismiss();
        if (toast!=null) toast.cancel();
        phone.close();
        super.onDestroy();
    }
    @Override public void onConfigurationChanged(Configuration next) {
        super.onConfigurationChanged(next);
        refreshTheme();
        home.requestLayout();
    }
    @Override @SuppressWarnings("deprecation") public void onBackPressed() {
        clearTap();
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
        getWindow().setBackgroundBlurRadius(enabled ? Math.round(home.glass.d(48)) : 0);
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
        if(phone.status==Link.Status.READY){
            retries=0;
            if(!sticky && link instanceof Direct) enableResume(true);
        } else if(foreground && sticky && link instanceof Direct && phone.status==Link.Status.OFFLINE){
            boolean relay=Direct.RELAY.equals(((Direct)link).route());
            if(retries<3 || relay){
                ui.postDelayed(reconnect,1200L<<retries);
                retries=Math.min(retries+1,5);
            }
        }
        if(tapUntil!=0) home.post(this::finishTap);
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
    @Override public void notice(String message) {
        if(!foreground) return;
        if(toast!=null) toast.cancel();
        toast=Toast.makeText(this,message,Toast.LENGTH_SHORT);
        toast.show();
    }
    @Override public void requirePairing() { settings(); }

    void voice() {
        switch(phone.mode) {
            case IDLE:
                if(!foreground || !phone.available()) return;
                KeyguardManager lock=getSystemService(KeyguardManager.class);
                if(lock!=null && lock.isKeyguardLocked()) { notice("请解锁后再开始"); return; }
                if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED) {
                    requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},11);
                    return;
                }
                phone.record();
                break;
            case RECORDING: phone.end(Phone.End.ORIGINAL); break;
            case PAD: phone.leavePad(); break;
            default: break;
        }
    }
    @Override public void onRequestPermissionsResult(int code,String[] names,int[] grants) {
        super.onRequestPermissionsResult(code,names,grants);
        if(code==12){
            scanAfterGrant=grants.length>0 && grants[0]==PackageManager.PERMISSION_GRANTED;
            home.post(()->{if(scanAfterGrant) pendingScan(); else notice("未允许相机，可手动输入配对码");});
        }
        if(code==11) home.post(()->notice(grants.length>0 && grants[0]==PackageManager.PERMISSION_GRANTED ?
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
            notice("仅支持剪贴板中的单张本地图片");return;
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
    void sendClipboard() {
        if(link.voiceOnly()){ notice("远程仅支持听写，不读取剪贴板"); return; }
        if(!foreground || phone.mode!=Phone.Mode.IDLE || !phone.available()) return;
        try {
            ClipData clip=getSystemService(ClipboardManager.class).getPrimaryClip();
            if(clip==null || clip.getItemCount()!=1) { notice("仅可发送一条文字、链接或一张图片"); return; }
            PersistableBundle extras=clip.getDescription().getExtras();
            if(extras!=null && extras.getBoolean("android.content.extra.IS_SENSITIVE",false)){
                notice("已保护敏感剪贴内容"); return;
            }
            ClipData.Item item=clip.getItemAt(0);
            if(clip.getDescription().hasMimeType("image/*")){
                if(item.getIntent()!=null){ notice("不支持此剪贴内容"); return; }
                sendImage(item.getUri());
                return;
            }
            CharSequence text=item.getText();
            if(text==null && item.getUri()!=null) {
                String scheme=item.getUri().getScheme();
                if("https".equalsIgnoreCase(scheme) || "http".equalsIgnoreCase(scheme)) text=item.getUri().toString();
            }
            if(text==null) { notice("仅可发送文字或链接"); return; }
            phone.clipboard(text.toString());
        } catch(SecurityException ex) { notice("系统未允许访问剪贴板"); }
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
            if(value==null) notice("无法打开相机，可手动输入配对码");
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
        control.setMinHeight(dp(48));
        control.setTextColor(home.glass.ink());
        control.setTextSize(16);
        // 原生轨道在部分主题中自带透明度。只换轨道材质，保留 Switch 的动作和按压反馈。
        GradientDrawable track=surface(neutral(),12);
        track.setSize(dp(46),dp(22));
        track.setColor(new ColorStateList(states,dark()?
                new int[]{0xff66d8ff,0xff6984a4}:new int[]{0xff1063ba,0xff647c9b}));
        control.setTrackTintList(null);
        control.setTrackDrawable(track);
        control.setSwitchMinWidth(dp(46));
        control.setThumbTintList(new ColorStateList(states,dark()?
                new int[]{0xff062947,0xfff7fbff}:new int[]{0xffffffff,0xfff7fbff}));
    }
    private TextView action(String label,boolean main,Runnable handler){
        TextView button=text(label,15,false);
        button.setGravity(Gravity.CENTER);
        button.setMinHeight(dp(48));
        button.setPadding(dp(6),dp(4),dp(6),dp(4));
        int base=main?home.glass.primary():neutral();
        button.setBackground(new RippleDrawable(ColorStateList.valueOf(0x357bbfff),surface(base,24),null));
        if(main) button.setTextColor(home.glass.onPrimary());
        button.setOnClickListener(v->handler.run());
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
        ScrollView scroll=new ScrollView(this);
        scroll.addView(column);
        int pad=dp(22);
        column.setPadding(pad,pad,pad,pad);
        TextView heading=text(title,21,false);
        heading.setTypeface(android.graphics.Typeface.create("sans-serif-medium",0));
        heading.setPadding(0,0,0,dp(10));
        column.addView(heading,0);
        sheet=new AlertDialog.Builder(this,dark()?android.R.style.Theme_Material_Dialog_Alert:
                android.R.style.Theme_Material_Light_Dialog_Alert).setView(scroll).create();
        Window window=sheet.getWindow();
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        window.setBackgroundDrawable(surface(dark()?0xff0c2038:0xfff4f8ff,26));
        window.setDimAmount(.24f);
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        sheet.show();
        window.setLayout(Math.min(dp(380),getResources().getDisplayMetrics().widthPixels-dp(36)),-2);
    }
    private void manual(){
        sheet.dismiss(); pairing=null;
        LinearLayout column=new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        column.addView(text("可粘贴 Mac 显示的配对码。",14,true));
        EditText input=new EditText(this);
        input.setHint("sbk1:…");
        input.setHintTextColor(home.glass.subtle());
        input.setBackgroundTintList(ColorStateList.valueOf(home.glass.primary()));
        input.setSingleLine(true);
        input.setTextColor(home.glass.ink());
        input.setSaveEnabled(false);
        input.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        input.setInputType(InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_PASSWORD|InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        input.setImeOptions(EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING|EditorInfo.IME_FLAG_NO_EXTRACT_UI);
        input.setFilters(new InputFilter[]{new InputFilter.LengthFilter(160)});
        column.addView(input);
        row(column,action("取消",false,()->sheet.dismiss()),action("连接",true,()->{
            String value=input.getText().toString().trim();input.setText("");
            sheet.dismiss();
            ((Direct)link).connect(value);
            settings();
        }));
        showSheet("输入配对码",column);
    }
    private void enableResume(boolean on){
        if(!on){ clearTap();ui.removeCallbacks(reconnect); }
        sticky=on;
        getPreferences(MODE_PRIVATE).edit().putBoolean("resume",on).apply();
    }
    private void saveRoute(Direct direct,String destination,boolean forget){
        boolean relay=Direct.RELAY.equals(destination);
        if(!direct.paired() || (relay ? !direct.canRelay() : !destination.isEmpty() && !Wire.validRoute(destination))){
            notice("请输入域名或 IPv4 地址，端口范围为 1 至 65535");return;
        }
        if(!foreground || phone.busy() || phone.mode==Phone.Mode.RECORDING || !unlocked()) return;
        boolean reconnectNow=!forget || sticky;
        clearTap();
        sheet.dismiss();pairing=null;
        direct.disconnect();
        if(!direct.route(destination)){ notice("线路未更改");return; }
        SharedPreferences.Editor prefs=getPreferences(MODE_PRIVATE).edit();
        if(forget) prefs.remove("remote").remove("routePeer");
        else if(!destination.isEmpty()){
            prefs.putString("routePeer",direct.binding());
            if(!relay) prefs.putString("remote",destination);
        }
        prefs.putBoolean("useRelay",relay).putBoolean("useRemote",!relay && !destination.isEmpty()).apply();
        enableResume(reconnectNow);
        retries=0;
        if(reconnectNow) direct.connect(null);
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
            hint="请在 Mac 同时切换到跨网。远程只提供听写和投递。";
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
            default: statusText.setText(detail.isEmpty()?"在 Mac 菜单栏打开"+APP_NAME+"，\n选择「连接手机」，再扫描配对码。":detail);
        }
        if(direct==null) return;
        if(direct.paired()){
            statusText.setText(direct.routeName()+(direct.voiceOnly()?" · 仅听写":"")+" · "+statusText.getText());
            statusText.setPadding(0,0,0,dp(6));
            row(pairing,action("连接线路",false,()->routes(direct,Wire.validRoute(direct.route()))));
        }
        switch(phone.status){
            case UNPAIRED:
                row(pairing,action("扫描配对码",true,()->{sheet.dismiss();scan();}),action("手动输入",false,this::manual));
                break;
            case CONNECTING:
                row(pairing,action("取消连接",false,()->{enableResume(false);direct.disconnect();}));
                break;
            default:
                boolean online=phone.status==Link.Status.READY;
                if(sticky){
                    TextView note=text("回到前台时自动重连，断开后暂停。",13,true);
                    note.setPadding(0,dp(12),0,0);
                    pairing.addView(note);
                }
                row(pairing,action(online?"断开连接":"重新连接",!online,()->{
                    enableResume(!online);
                    if(online) direct.disconnect(); else direct.connect(null);
                }),action("解除配对",false,()->{
                    pairing.removeAllViews();
                    row(pairing,action("保留",false,this::refreshPairing),action("确认解除",true,()->{
                        enableResume(false);
                        try { direct.forget(); getPreferences(MODE_PRIVATE).edit().remove("remote").remove("routePeer").remove("useRemote").remove("useRelay").apply(); }catch(RuntimeException error){notice("未能解除，请重试");}
                    }));
                }));
        }
    }
    void settings() {
        clearTap();
        if(!foreground || isFinishing() || (sheet!=null && sheet.isShowing())) return;
        if(phone.mode==Phone.Mode.RECORDING || phone.busy()) { notice("请先结束本次听写"); return; }
        if(phone.mode==Phone.Mode.PAD) phone.leavePad();
        LinearLayout column=new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        statusText=text("",15,true);
        column.addView(statusText);
        pairing=new LinearLayout(this);
        pairing.setOrientation(LinearLayout.VERTICAL);
        column.addView(pairing);
        refreshPairing();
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
        sound.setOnCheckedChangeListener((button,on)->{
            getPreferences(MODE_PRIVATE).edit().putBoolean("sounds",on).apply();
            soundEnabled=on;
            if(on) cues.prepare(); else cues.close();
        });
        column.addView(sound);
        Switch floating=new Switch(this);
        floating.setText("悬浮语音键");
        styleSwitch(floating);
        floating.setMinHeight(dp(62));
        floating.setChecked(Bubble.visible);
        floating.setOnCheckedChangeListener((button,enabled)->{sheet.dismiss();Bubble.toggle(this,enabled);});
        column.addView(floating);
        TextView detail=text(blurred?"壁纸模糊随系统调整":"已使用柔和底色，系统未开启窗口模糊",13,true);
        detail.setPadding(0,0,0,dp(6));
        column.addView(detail);
        if(!phone.recovery.isEmpty() && phone.mode==Phone.Mode.IDLE){
            row(column,action("恢复上次草稿",false,()->{sheet.dismiss();phone.recover();}));
        }
        row(column,action("完成",false,()->sheet.dismiss()));
        showSheet(APP_NAME+" 设置",column);
    }
}
