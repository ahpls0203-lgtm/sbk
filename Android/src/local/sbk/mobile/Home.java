package local.sbk.mobile;

import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.os.SystemClock;
import android.text.*;
import android.view.*;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityManager;
import android.animation.ValueAnimator;
import android.os.Bundle;
import android.view.inputmethod.*;
import android.widget.*;

final class Home extends FrameLayout {
    final Glass glass;
    boolean blur;
    private final MainActivity app;
    private final Phone phone;
    private final View voice, menu, connection, jump;
    private final Pad pad;
    private final TextView transcript,discard,confirm,editorTitle;
    private final EditText editor;
    private final TextView issue;
    private final ScrollView scroll;
    private final int slop;
    private Optics gpu;
    private final float[] corners=new float[4],reach=new float[4];
    private boolean opticsFailed;
    private Motion motion=new Motion();
    private float x,y,r,voiceRadius,head,startX,startY;
    private int top,bottom,left,right;
    private boolean moved,held,lookback,touching;
    private Phone.Mode previous;
    private boolean waiting;
    private boolean micDown;
    private float pressFrom;
    private long pressAt=-1000;
    // 触压起落只改变玻璃形态，手势判定与可点范围保持原样。
    private float pressure(long now){
        float goal=micDown?1:0;
        float t=Math.min(1,(now-pressAt)/(micDown?124f:295f));
        if(t>=1) return goal;
        float remaining=micDown?(1-t)*(1-t)*(1-t):
                (float)(Math.exp(-6*t)*(Math.cos(8*t)+.75*Math.sin(8*t)));
        return goal+(pressFrom-goal)*remaining;
    }
    private long feedbackAt=-1000;
    private Phone.Cue cue;
    private static final int EDIT=0x7f0a0001, REFINE=0x7f0a0002, SEND_CLIP=0x7f0a0003;
    private long lastMenu=-1000;
    private String rendered="";
    private final Runnable openMenu=()->{ lastMenu=-1000; appSettings(); };
    private boolean shortcuts,tracking;
    private int selected=-1;
    private float magnetX,magnetY;
    private final float[] focus={0,0,0};
    private long focusAt;
    private final Paint clearText=new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Shader halo=new RadialGradient(0,0,1,
            new int[]{Color.BLACK,Color.BLACK,Color.TRANSPARENT},new float[]{0,.72f,1},Shader.TileMode.CLAMP);
    final Tilt tilt;
    private final Refresh refresh;
    private boolean interactive;
    void lightChanged(){
        if(jump!=null && jump.getVisibility()==VISIBLE) jump.invalidate();
        postInvalidateOnAnimation();
    }
    void active(boolean on){
        interactive=on;
        tilt.watch(on);
        if(!on){
            refresh.request(false);
            touching=false;
            hideJump(false);
        }
        else invalidate();
    }
    private Glass.Signal lamp;
    private float pressX,pressY;
    private View pressing;
    private final Paint fade=new Paint();
    private boolean jumpUp,jumpShown;
    private float scrollStart;
    private long driftAt=-1000,driftStart=-1000;
    private static final int JUMP=0x7f0a0008;
    private final Runnable dismissJump=()->hideJump(true);
    private boolean highlight(View v,MotionEvent e){
        int a=e.getActionMasked();
        pressing=a==MotionEvent.ACTION_DOWN || a==MotionEvent.ACTION_MOVE?v:null;
        pressX=(e.getX()-v.getWidth()*.5f)/d(1);
        pressY=(e.getY()-v.getHeight()*.5f)/d(1);
        invalidate();
        return false;
    }
    private Link.Status signal;
    private long signalSince;
    private static final int ERASE=0x7f0a0005;
    private static final String[] KEY_LABEL={"Mac 退格","复制到 Mac 剪贴板","从 Mac 剪贴板粘贴"};
    private static final Link.Action[] KEYS={Link.Action.BACKSPACE,Link.Action.COPY,Link.Action.PASTE};
    private final Runnable showKeys=()->openKeys();
    private void openKeys(){
        if(!tracking || moved || !idle()) return;
        held=true;
        lightMic(false);
        if(!phone.canPoint()) return;
        shortcuts=true;
        touch(Haptics.Touch.HOLD);
        invalidate();
    }
    private void lightMic(boolean down){
        if(micDown==down) return;
        long now=SystemClock.uptimeMillis();
        pressFrom=pressure(now);pressAt=now;
        micDown=down;
        invalidate();
    }
    private void appSettings(){ app.settings(); }
    private boolean idle(){ return phone.mode==Phone.Mode.IDLE; }
    private void touch(Haptics.Touch what){app.haptics.touch(this,what);}
    private boolean shortcut(int index){
        if(!phone.pointer(KEYS[index],0,0)) return false;
        touch(index==0?Haptics.Touch.DELETE:index==1?Haptics.Touch.COPY:Haptics.Touch.PASTE);
        return true;
    }
    private float d(float n){ return glass.d(n); }
    private void visible(View v,boolean on){ v.setVisibility(on?VISIBLE:GONE); }

    Home(MainActivity activity){
        super(activity);
        app=activity;
        phone=app.phone;
        glass=new Glass(getResources().getDisplayMetrics().density);
        tilt=new Tilt(this);
        refresh=new Refresh(this,rate->{
            Window window=app.getWindow();
            WindowManager.LayoutParams attrs=window.getAttributes();
            if(attrs.preferredRefreshRate!=rate){
                attrs.preferredRefreshRate=rate;
                window.setAttributes(attrs);
            }
        });
        // 一条平滑的透明度曲线按正文行距伸缩，两端与中央均缓入。
        fade.setShader(new LinearGradient(0,0,0,1,new int[]{0xff000000,0xcd000000,0x95000000,
                0x74000000,0x36000000,0x08000000,0},new float[]{0,.17f,.39f,.59f,.77f,.93f,1},Shader.TileMode.CLAMP));
        fade.setBlendMode(BlendMode.DST_OUT);
        slop=ViewConfiguration.get(activity).getScaledTouchSlop();
        setMotionEventSplittingEnabled(false);
        setWillNotDraw(false);
        pad=new Pad(activity);
        addView(pad);
        clearText.setShader(halo);
        clearText.setBlendMode(BlendMode.DST_OUT);
        scroll=new ScrollView(activity){
            // 起点在正文外时让下一层触控板取得完整手势，滚动途中越界不转交。
            @Override public boolean dispatchTouchEvent(MotionEvent event){
                if(event.getActionMasked()==MotionEvent.ACTION_DOWN && phone.canPoint() &&
                   (event.getX()<getPaddingLeft() || event.getX()>=getWidth()-getPaddingRight() ||
                    event.getY()<getPaddingTop() || event.getY()>=getHeight()-getPaddingBottom())) return false;
                return super.dispatchTouchEvent(event);
            }
            // 只对还有上下文的一端羽化。首尾停靠时原稿第一行和最后一行保持清晰。
            private void feather(Canvas c,float y,int sign,int distance,float margin){
                if(distance<=0) return;
                Layout text=transcript.getLayout();
                float pitch=text!=null && text.getLineCount()>2?
                        text.getLineTop(2)-text.getLineTop(1):transcript.getLineHeight();
                float size=margin+Math.min(pitch*2.2f,readingHeight()*.27f);
                // 靠近端点时逐渐退开，余量不足一行也不会把首尾文字盖住。
                size=Math.min(size,margin+distance*2f);
                c.save();
                c.translate(0,y);
                c.scale(1,sign*size);
                c.drawRect(0,0,getWidth(),1,fade);
                c.restore();
            }
            @Override protected void dispatchDraw(Canvas c){
                float y=dropY()-getTop(),r=d(54);
                boolean holes=moved && phone.mode==Phone.Mode.RECORDING && y-r<getHeight();
                int gap=scrollRange()-getScrollY();
                if(!holes && getScrollY()<=0 && gap<=0){
                    super.dispatchDraw(c);return;
                }
                // ScrollView 的子画布以整篇稿件为坐标系，裁层与光心要一起随滚动偏移。
                int offset=getScrollY();
                // 滚动时延伸到按钮下，停稳后退回安全阅读区。系统栏与手势区始终不进字。
                long now=SystemClock.uptimeMillis();
                float extent=ValueAnimator.areAnimatorsEnabled()?
                        Math.min(1,Math.max(0,Math.min((now-driftStart)/110f,1-(now-driftAt-160)/280f))):
                        (now-driftAt<160?1:0);
                if(extent>0 || now-driftAt<160) postInvalidateOnAnimation();
                extent=extent*extent*(3-2*extent);
                float above=(getPaddingTop()-top)*extent,below=(getPaddingBottom()-bottom)*extent;
                float first=offset+getPaddingTop()-above,last=offset+getHeight()-getPaddingBottom()+below;
                int saved=c.save();
                c.clipRect(0,first,getWidth(),last);
                int layer=c.saveLayer(0,first,getWidth(),last,null);
                super.dispatchDraw(c);
                feather(c,first,1,offset,above);
                feather(c,last,-1,gap,below);
                if(holes) for(int i=0;i<dropCount(false);i++){
                    c.save();
                    c.translate(dropX(i,false)-getLeft(),y+offset);
                    c.scale(r,r);
                    c.drawCircle(0,0,1,clearText);
                    c.restore();
                }
                c.restoreToCount(layer);
                c.restoreToCount(saved);
            }
            // 系统滚动条按子视图 bottom 算长度，含上内边距。手势和无障碍按真实可读高度算。
            @Override public boolean canScrollVertically(int direction){
                return direction<0?getScrollY()>0:getScrollY()<scrollRange();
            }
            // 隐藏视觉控件时，读屏仍可从正文动作菜单直接跳转。
            @Override public void onInitializeAccessibilityNodeInfo(AccessibilityNodeInfo info){
                super.onInitializeAccessibilityNodeInfo(info);
                if(canScrollVertically(1) || canScrollVertically(-1))
                    info.addAction(new AccessibilityNodeInfo.AccessibilityAction(JUMP,
                            canScrollVertically(1)?"回到最新":"回到开头"));
            }
            @Override public boolean performAccessibilityAction(int action,Bundle args){
                if(action!=JUMP) return super.performAccessibilityAction(action,args);
                if(!isShown() || !hasWindowFocus() || !(canScrollVertically(1)||canScrollVertically(-1))) return false;
                jumpTo(!canScrollVertically(1));return true;
            }
            @Override public boolean onTouchEvent(MotionEvent event){
                if(event.getActionMasked()==MotionEvent.ACTION_DOWN &&
                   !canScrollVertically(-1) && !canScrollVertically(1)) return false;
                return super.onTouchEvent(event);
            }
        };
        scroll.setClipToPadding(false);
        scroll.setVerticalScrollBarEnabled(false);
        scroll.setOverScrollMode(OVER_SCROLL_NEVER);
        transcript=new TextView(activity);
        styleText(transcript);
        scroll.addView(transcript,new ScrollView.LayoutParams(LayoutParams.MATCH_PARENT,LayoutParams.WRAP_CONTENT));
        addView(scroll);
        editor=new EditText(activity);
        styleText(editor);
        editor.setInputType(InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_FLAG_MULTI_LINE|
                InputType.TYPE_TEXT_FLAG_CAP_SENTENCES|InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        editor.setImeOptions(EditorInfo.IME_FLAG_NO_EXTRACT_UI|EditorInfo.IME_FLAG_NO_ENTER_ACTION|
                EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
        editor.setSaveEnabled(false);
        editor.setImportantForAutofill(IMPORTANT_FOR_AUTOFILL_NO);
        editor.setContentDescription("编辑听写稿");
        editor.addTextChangedListener(new TextWatcher(){
            public void beforeTextChanged(CharSequence s,int start,int count,int after){}
            public void onTextChanged(CharSequence s,int start,int before,int count){}
            public void afterTextChanged(Editable s){ phone.edit(s.toString()); refreshDiscard(); }
        });
        addView(editor);
        editorTitle=new TextView(activity);
        editorTitle.setMaxLines(1);
        editorTitle.setGravity(Gravity.CENTER);
        editorTitle.setAccessibilityHeading(true);
        editorTitle.setAccessibilityLiveRegion(ACCESSIBILITY_LIVE_REGION_POLITE);
        editorTitle.setAutoSizeTextTypeUniformWithConfiguration(11,16,1,android.util.TypedValue.COMPLEX_UNIT_SP);
        addView(editorTitle);
        voice=button("语音输入",v->app.voice());
        voice.setSoundEffectsEnabled(false);
        voice.setOnTouchListener(this::voiceTouch);
        menu=button("设置，双击发送剪贴文字、链接或单张图片",v->menuTap());
        connection=button("未配对",v->{
            touch(Haptics.Touch.TAP);
            signalSince=SystemClock.uptimeMillis();
            invalidate();
        });
        connection.setOnTouchListener(this::highlight);
        menu.setOnTouchListener(this::highlight);
        connection.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
        connection.setAccessibilityLiveRegion(ACCESSIBILITY_LIVE_REGION_POLITE);

        issue=new TextView(activity);
        clearIssue=()->issue.setVisibility(GONE);
        issue.setGravity(Gravity.CENTER);
        issue.setTextSize(14);
        issue.setVisibility(GONE);
        issue.setAccessibilityLiveRegion(ACCESSIBILITY_LIVE_REGION_POLITE);
        addView(issue);
        // 读屏用户通过动作菜单进入拖动的两个分支；普通双击激活设置不会读取剪贴板。
        AccessibilityDelegate delegate=new AccessibilityDelegate(){
            @Override public void onInitializeAccessibilityNodeInfo(View host,AccessibilityNodeInfo info){
                super.onInitializeAccessibilityNodeInfo(host,info);
                info.setClassName(Button.class.getName());
                if(host==voice && phone.mode==Phone.Mode.RECORDING){
                    info.addAction(new AccessibilityNodeInfo.AccessibilityAction(EDIT,"停止并编辑原稿"));
                    if(!phone.link.onlyFinal()) info.addAction(new AccessibilityNodeInfo.AccessibilityAction(REFINE,"停止并预览润色"));
                } else if(host==voice && idle() && phone.canPoint()){
                    for(int i=0;i<KEYS.length;i++)
                        info.addAction(new AccessibilityNodeInfo.AccessibilityAction(ERASE+i,KEY_LABEL[i]));
                } else if(host==menu && idle() && !phone.link.voiceOnly()){
                    info.addAction(new AccessibilityNodeInfo.AccessibilityAction(SEND_CLIP,"发送剪贴内容到 Mac"));
                }
            }
            @Override public boolean performAccessibilityAction(View host,int action,Bundle args){
                if(!host.isEnabled() || !host.isShown() || !host.hasWindowFocus()) return false;
                if(host==voice && (action==EDIT || action==REFINE) && phone.mode==Phone.Mode.RECORDING){
                    if(action==REFINE && phone.link.onlyFinal()) return false;
                    resetTouch();
                    phone.end(action==EDIT?Phone.End.EDIT:Phone.End.POLISH);return true;
                }
                if(host==voice && idle() && action>=ERASE && action<ERASE+KEYS.length){
                    resetTouch();return shortcut(action-ERASE);
                }
                if(host==menu){
                    if(action==AccessibilityNodeInfo.ACTION_CLICK){ resetTouch();touch(Haptics.Touch.TAP);app.settings();return true; }
                    if(action==SEND_CLIP && idle() && !phone.link.voiceOnly()){ resetTouch();touch(Haptics.Touch.TWICE);app.sendClipboard();return true; }
                }
                return super.performAccessibilityAction(host,action,args);
            }
        };
        voice.setAccessibilityDelegate(delegate);
        menu.setAccessibilityDelegate(delegate);
        connection.setAccessibilityDelegate(delegate);
        jump=new View(app){
            @Override protected void onDraw(Canvas c){
                glass.arrow(c,getWidth()*.5f,getHeight()*.5f,(getLeft()+getRight())*.5f,(getTop()+getBottom())*.5f,jumpUp,isPressed());
            }
        };
        jump.setFocusable(true);
        jump.setVisibility(INVISIBLE);
        jump.setAccessibilityDelegate(delegate);
        jump.setOnClickListener(v->{if(jumpShown) jumpTo(jumpUp);});
        addView(jump);
        discard=chip("取消",v->{touch(Haptics.Touch.BACK);phone.dismissEditor();});
        confirm=chip("发送到 Mac",v->{touch(Haptics.Touch.ACCEPT);if(phone.needsLocal()) app.copyDraft(editor.getText().toString()); else phone.confirm();});
        scroll.setOnTouchListener((v,event)->{
            int a=event.getActionMasked();
            if(a==MotionEvent.ACTION_DOWN){
                if(!v.canScrollVertically(-1) && !v.canScrollVertically(1)) return false;
                scrollStart=event.getY();
                touching=true;
                removeCallbacks(dismissJump);
            }
            if(a==MotionEvent.ACTION_MOVE && touching && Math.abs(event.getY()-scrollStart)>slop) showJump();
            if(a==MotionEvent.ACTION_UP || a==MotionEvent.ACTION_CANCEL) {
                touching=false;
                if(a==MotionEvent.ACTION_CANCEL) hideJump(false);
                else if(jumpShown) delayJump();
                if(!lookback) toEnd();
            }
            return false;
        });
        scroll.setOnScrollChangeListener((v,sx,sy,ox,oy)->{
            if(touching || lookback || sy<oy){
                long now=SystemClock.uptimeMillis();
                if(now-driftAt>=440) driftStart=now;
                driftAt=now;
                scroll.postInvalidateOnAnimation();
            }
            invalidate();
            int gap=scrollRange()-sy;
            if(gap<=0) lookback=false;
            else if(touching || sy<oy) lookback=true;
            syncJump();
            if(jumpShown && !touching && (lookback || sy<oy)) delayJump();
        });
        setOnApplyWindowInsetsListener((view,insets)->{
            Insets safe=insets.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout()|WindowInsets.Type.ime());
            // WindowInsets 按左上、右上、右下、左下给出窗口中的圆角，旋转或分屏时重新读取。
            for(int i=0;i<corners.length;i++){
                RoundedCorner corner=insets.getRoundedCorner(i);
                corners[i]=corner==null?0:corner.getRadius();
            }
            invalidate();
            top=safe.top;bottom=safe.bottom;left=safe.left;right=safe.right;
            requestLayout();
            return insets;
        });
    }
    private int readingHeight(){
        return Math.max(1,scroll.getHeight()-scroll.getPaddingTop()-scroll.getPaddingBottom());
    }
    private int scrollRange(){return Math.max(0,transcript.getHeight()-readingHeight());}
    private void jumpTo(boolean up){
        touch(Haptics.Touch.TAP);
        hideJump(false);
        lookback=up;
        scroll.scrollTo(0,up?0:scrollRange());
        driftAt=driftStart=-1000;
        // 跳转的位置接管上一段惯性。
        scroll.fling(0);
    }
    private void delayJump(){
        removeCallbacks(dismissJump);
        AccessibilityManager a=app.getSystemService(AccessibilityManager.class);
        int timeout=a==null?2000:a.getRecommendedTimeoutMillis(2000,
                AccessibilityManager.FLAG_CONTENT_ICONS|AccessibilityManager.FLAG_CONTENT_CONTROLS);
        postDelayed(dismissJump,Math.max(2000,timeout));
    }
    private void showJump(){
        if(jumpShown || !interactive || scrollRange()==0) return;
        jumpShown=true;
        jump.animate().cancel();
        jump.setVisibility(VISIBLE);
        syncJump();
        if(ValueAnimator.areAnimatorsEnabled()){
            jump.setScaleX(.83f);jump.setScaleY(.83f);jump.setAlpha(0);
            jump.animate().alpha(1).scaleX(1).scaleY(1).setDuration(145).start();
        }else{jump.setScaleX(1);jump.setScaleY(1);jump.setAlpha(1);}
    }
    private void hideJump(boolean gradual){
        removeCallbacks(dismissJump);
        if(jump.getVisibility()!=VISIBLE) return;
        if(gradual && (jump.isPressed() || jump.isFocused() || jump.isAccessibilityFocused())){
            delayJump();return;
        }
        jumpShown=false;
        jump.animate().cancel();
        if(gradual && ValueAnimator.areAnimatorsEnabled()){
            jump.animate().alpha(0).scaleX(.86f).scaleY(.86f).setDuration(150)
                    .withEndAction(()->{if(!jumpShown) jump.setVisibility(INVISIBLE);}).start();
        }else jump.setVisibility(INVISIBLE);
    }
    // 布局、自动跟随和新转写只能更新方向，绝不能唤出跳转键。
    private void syncJump(){
        int range=scrollRange();
        if(scroll.getVisibility()!=VISIBLE || range<=0 || scroll.getHeight()<=0){
            hideJump(false);lookback=false;return;
        }
        boolean up=scroll.getScrollY()>=range;
        if(up!=jumpUp || jump.getContentDescription()==null){
            jumpUp=up;
            jump.setContentDescription(up?"回到开头":"回到最新");
            jump.invalidate();
        }
    }
    private final Runnable clearIssue;
    void problem(String message){
        removeCallbacks(clearIssue);
        issue.setText(message);
        issue.setVisibility(VISIBLE);
        postDelayed(clearIssue,4200);
    }
    private void styleText(TextView label){
        label.setTextSize(22);
        label.setLineSpacing(d(6),1.1f);
        label.setGravity(Gravity.TOP|Gravity.START);
        label.setPadding(0,0,0,0);
        label.setBackground(null);
        label.setBreakStrategy(Layout.BREAK_STRATEGY_SIMPLE);
        label.setHyphenationFrequency(Layout.HYPHENATION_FREQUENCY_NONE);
    }
    private View button(String label,OnClickListener listener){
        View v=new View(app);
        v.setContentDescription(label);
        v.setOnClickListener(listener);
        v.setFocusable(true);
        addView(v);
        return v;
    }
    private TextView chip(String label,OnClickListener listener){
        TextView v=new TextView(app);
        v.setText(label);
        v.setTextSize(15);
        v.setGravity(Gravity.CENTER);
        v.setOnClickListener(listener);
        v.setFocusable(true);
        addView(v);
        return v;
    }
    void theme(boolean dark){
        glass.dark=dark;
        editor.setTextColor(glass.ink());
        editor.setHighlightColor(dark?0x704fa9ff:0x56569eff);
        if(editor.getTextCursorDrawable()!=null) editor.getTextCursorDrawable().setTint(glass.primary());
        editorTitle.setTextColor(glass.ink());
        issue.setTextColor(glass.ink());
        transcript.setTextColor(glass.ink());
        jump.invalidate();
        for(TextView v:new TextView[]{discard,confirm}){
            boolean primary=v==confirm;
            GradientDrawable bg=new GradientDrawable();
            bg.setCornerRadius(d(28));
            bg.setColor(primary ? glass.primary():(dark?0xe3214066:0xe1f6fbff));
            bg.setStroke(Math.max(1,(int)d(1)),dark?0x35ffffff:0xbcffffff);
            v.setBackground(bg);
            v.setTextColor(primary?glass.onPrimary():glass.ink());
        }
        invalidate();
    }
    private void refreshDiscard(){
        if(!phone.editing()) return;
        String title=phone.keepDraft()?"暂存":phone.canRestoreRaw()?"用原文":"取消";
        if(!title.contentEquals(discard.getText())) discard.setText(title);
    }
    void update(){
        Phone.Mode mode=phone.mode;
        boolean changed=previous!=mode;
        boolean failed=phone.link.connectionError();
        Glass.Signal next=failed?Glass.Signal.ERROR:phone.status==Link.Status.CONNECTING?Glass.Signal.LINKING:
                phone.status!=Link.Status.READY?Glass.Signal.OFF:phone.link.voiceOnly()?Glass.Signal.REMOTE:Glass.Signal.LOCAL;
        if(signal!=phone.status || lamp!=next){
            boolean initial=lamp==null;
            signal=phone.status;lamp=next;
            signalSince=SystemClock.uptimeMillis()-(initial && next!=Glass.Signal.LINKING?1000:0);
            connection.setStateDescription(next.label);
            resetTouch();
        }
        boolean live=mode==Phone.Mode.RECORDING;
        boolean showText=live || mode==Phone.Mode.DRAINING || mode==Phone.Mode.POLISHING;
        String state=phone.status==Link.Status.READY?"已连接 Mac":phone.status==Link.Status.CONNECTING?"正在连接 Mac":
                failed?"Mac 连接异常":phone.status==Link.Status.OFFLINE?"Mac 已断开":"未配对";
        boolean remote=phone.link.voiceOnly();
        String menuLabel=remote?(phone.link.padAllowed()?"设置，跨网触控已授权":"设置，跨网仅听写"):"设置，双击发送剪贴文字、链接或单张图片";
        if(!menuLabel.contentEquals(menu.getContentDescription())) menu.setContentDescription(menuLabel);
        String voiceLabel=live?(phone.link.onlyFinal()?"停止听写，拖动可编辑":"停止听写，拖动可编辑或润色"):
                !phone.link.padAllowed()?"语音输入":"语音输入，长按下半部可操作 Mac 退格、复制、粘贴";
        if(!voiceLabel.contentEquals(voice.getContentDescription())) voice.setContentDescription(voiceLabel);
        if(!state.equals(connection.getContentDescription())) connection.setContentDescription(state);
        if(changed){
            if(previous==Phone.Mode.RECORDING && mode==Phone.Mode.DRAINING) touch(Haptics.Touch.STOP);
            if(live) app.haptics.reset();
            resetTouch();
            clearIssue.run();
            cue=null;waiting=false;
            if(live) {
                motion=new Motion();
                touching=lookback=false;
                driftAt=driftStart=-1000;
                rendered="";
                transcript.setText("");
            }
            if(!phone.editing() && editor.hasFocus()){
                editor.clearFocus();
                app.getSystemService(InputMethodManager.class).hideSoftInputFromWindow(editor.getWindowToken(),0);
            }
            if(phone.editing()){
                editor.setText(phone.text);
                editor.setSelection(editor.length());
                editorTitle.setText(phone.review!=Phone.Review.NONE?phone.review.title:
                        mode==Phone.Mode.PREVIEW?"润色预览":"编辑原稿");
            }
            visible(editorTitle,phone.editing());
            visible(editor,phone.editing());
            visible(confirm,phone.editing()); visible(discard,phone.editing());
            visible(voice,live || idle());
            visible(scroll,showText); syncJump();
            voice.setStateDescription(live?"收音中":null);
            menu.setEnabled(!phone.busy() && !live);
            previous=mode;
            requestLayout();
        }
        // 换线、断开或重连不切换编辑态，也必须同步按钮，不能重设正文和光标。
        if(phone.editing()){
            refreshDiscard();
            boolean local=phone.needsLocal();
            confirm.setEnabled(local || phone.ready());
            confirm.setAlpha(confirm.isEnabled()?1f:.65f);
            confirm.setText(local?"复制到手机":!phone.ready()?"连接后发送":
                    phone.review.uncertain?"核对后重发":mode==Phone.Mode.PREVIEW?"确认发送":"发送到 Mac");
        }
        visible(pad,phone.canPoint());
        if(showText && !rendered.equals(phone.text)){
            rendered=phone.text;
            motion.update(rendered,SystemClock.uptimeMillis());
            transcript.setText(rendered);
            if(!lookback && !touching) toEnd();
        }
        invalidate();
    }
    private void toEnd(){
        post(()->{
            if(lookback || touching) return;
            scroll.scrollTo(0,scrollRange());
            syncJump();
        });
    }
    void volume(float value){ motion.audio(value,SystemClock.uptimeMillis()); invalidate(); }
    void feedback(Phone.Cue value){
        cue=value;
        feedbackAt=SystemClock.uptimeMillis();
        app.haptics.cue(this,value);
        invalidate();
    }
    private boolean attention(){
        return cue==Phone.Cue.COPIED || cue==Phone.Cue.CHECK || cue==Phone.Cue.FAILED || cue==Phone.Cue.NETWORK;
    }
    private void box(View v,float cx,float cy,float w,float h){
        if(v.getVisibility()==GONE) return;
        int width=Math.max(1,Math.round(w)),height=Math.max(1,Math.round(h));
        int l=Math.round(cx-w/2),t=Math.round(cy-h/2);
        v.measure(MeasureSpec.makeMeasureSpec(width,MeasureSpec.EXACTLY),MeasureSpec.makeMeasureSpec(height,MeasureSpec.EXACTLY));
        v.layout(l,t,l+width,t+height);
    }
    @Override protected void onLayout(boolean changed,int l,int t,int rr,int b){
        float w=getWidth()-left-right,h=Math.max(d(110),getHeight()-top-bottom);
        x=left+w/2;
        // 顶部两钮沿用留白版热区。键盘或横屏挤压高度时，优先保住正文和点击区域。
        head=top+Math.max(d(24),Math.min(d(42),h*.115f));
        // 主键和录音、等待、回执共用同一坐标系。短横屏给右侧回看留足热区。
        boolean shortScreen=h<d(370);
        r=Math.min(shortScreen?d(26):d(36),w*.122f);
        y=top+h*.80f;
        int side=Math.round(Math.max(d(16),Math.min(d(34),w*.082f)));
        float start=Math.min(head,top+d(30))+Math.max(d(26),Math.min(d(39),h*.13f));
        float edge=top+h;
        // 横屏键盘压缩可用高度时，仍保留完整点击区域及上下间距。
        float chipHeight=d(48);
        float footer=edge-Math.max(chipHeight/2+d(10),Math.min(d(48),h*.16f));
        float editorEnd=footer-Math.max(chipHeight/2+d(8),Math.min(d(43),h*.13f));
        // 按主胶囊下沿和屏幕下沿的中点摆放，系统导航区只约束热区下界。
        float hit=Math.max(d(24),r);
        voiceRadius=2*r;
        y=Math.min(y,edge-hit-d(8));
        boolean beside=edge-y-hit<d(64) && w/2>=voiceRadius+d(62);
        if(!beside && h>=d(240)) y=Math.min(y,edge-hit-d(64));
        float arrowY=beside?y:Math.min(edge-chipHeight/2,(getHeight()+y+r)*.5f);
        float arrowX=beside?left+w-d(39):x;
        float end=y-hit-d(shortScreen?8:18);
        float inset=d(45),titleWidth=w-2*(inset+d(31));
        box(menu,getWidth()-right-inset,head,d(56),d(48));
        box(connection,left+inset,head,d(48),d(48));
        box(editorTitle,x,head,titleWidth,d(40));
        box(issue,x,head,titleWidth,d(56));
        box(voice,x,y,2*voiceRadius,2*hit);
        // 保留原先正文的首末行位置与行宽，只有滚动中的上下文越过阅读区。
        int first=Math.min(getHeight()-1,Math.round(start));
        int last=Math.max(first+1,Math.round(end));
        scroll.setPadding(left+side,first,right+side,Math.max(0,getHeight()-last));
        reach[0]=left+side;reach[1]=top;reach[2]=right+side;reach[3]=bottom;
        box(scroll,getWidth()/2f,getHeight()/2f,getWidth(),getHeight());
        if(scroll.getVisibility()==VISIBLE && !touching && !lookback) {
            scroll.scrollTo(0,scrollRange());
        }
        box(editor,x,(start+editorEnd)/2,w-2*side,editorEnd-start);
        box(jump,arrowX,arrowY,chipHeight,chipHeight);
        syncJump();
        float chip=Math.min(w*.35f,d(162));
        box(discard,x-chip*.56f,footer,chip,chipHeight);
        box(confirm,x+chip*.56f,footer,chip,chipHeight);
        box(pad,getWidth()/2f,getHeight()/2f,getWidth(),getHeight());
    }
    int settingsHeight(){return Math.max(1,(int)(y-Math.max(d(24),r)-d(24))-top);}
    private void menuTap(){
        long now=SystemClock.uptimeMillis();
        removeCallbacks(openMenu);
        touch(now-lastMenu<=ViewConfiguration.getDoubleTapTimeout()?Haptics.Touch.TWICE:Haptics.Touch.TAP);
        if(now-lastMenu<=ViewConfiguration.getDoubleTapTimeout()){
            lastMenu=-1000;
            if(idle() && !phone.link.voiceOnly()) app.sendClipboard(); else app.settings();
        } else { lastMenu=now; postDelayed(openMenu,ViewConfiguration.getDoubleTapTimeout()); }
    }
    // 手指从主键起步，浮珠的位置与命中使用相同的屏幕坐标。回到键上或拖远即放弃。
    private int dropCount(boolean keys){return keys?3:phone.link.onlyFinal()?1:2;}
    private float dropX(int i,boolean keys){
        if(dropCount(keys)==1) return x;
        float spacing=Math.min(d(keys?72:89),(getWidth()-left-right)*.27f);
        return x+(keys?i-1:2*i-1)*spacing;
    }
    private float dropY(){return Math.max(top+d(30),y-r-d(51));}
    private void choose(float px,float py,boolean keys){
        float distance=d(33);
        int next=-1;
        if(py<y-r-d(6)) for(int i=0;i<dropCount(keys);i++){
            float dx=px-dropX(i,keys),dy=py-dropY();
            float delta=(float)Math.hypot(dx,dy);
            if(delta<distance){
                distance=delta; next=i;
                float pull=ValueAnimator.areAnimatorsEnabled()?.15f:0;
                magnetX=pull*dx;magnetY=pull*dy;
            }
        }
        if(selected!=next) touch(next<0?Haptics.Touch.LEAVE:selected<0?Haptics.Touch.PICK:Haptics.Touch.SWITCH);
        if(selected!=next && next>=0){
            voice.setStateDescription(keys?KEY_LABEL[next]:next==0?"编辑原稿":"预览润色");
        }
        selected=next;
    }
    private boolean voiceTouch(View v,MotionEvent e){
        int action=e.getActionMasked();
        if(action==MotionEvent.ACTION_CANCEL || e.getPointerCount()!=1 || (e.getFlags()&MotionEvent.FLAG_CANCELED)!=0){
            resetTouch();return true;
        }
        if(action==MotionEvent.ACTION_DOWN){
            resetTouch();
            tracking=true; held=false;
            touch(Haptics.Touch.DOWN);
            startX=e.getRawX();startY=e.getRawY();
            if(idle() || phone.mode==Phone.Mode.RECORDING){
                glass.touchLight(e.getX()/v.getWidth(),e.getY()/v.getHeight());
                lightMic(true);
                if(idle() && e.getY()>=v.getHeight()/2f) postDelayed(showKeys,ViewConfiguration.getLongPressTimeout());
            }
            return true;
        }
        if(!tracking) return true;
        if(Math.hypot(e.getRawX()-startX,e.getRawY()-startY)>slop){
            if(!moved) scroll.invalidate();
            moved=true;removeCallbacks(showKeys);lightMic(false);
        } else if(micDown && action==MotionEvent.ACTION_MOVE)
            glass.touchLight(e.getX()/v.getWidth(),e.getY()/v.getHeight());
        if(shortcuts || (phone.mode==Phone.Mode.RECORDING && moved))
            choose(v.getLeft()+e.getX(),v.getTop()+e.getY(),shortcuts);
        if(action==MotionEvent.ACTION_UP){
            boolean click=!held && !moved, keys=shortcuts;
            int chosen=selected;
            resetTouch();
            if(click) v.performClick();
            else if(chosen<0) touch(Haptics.Touch.BACK);
            else if(chosen>=0){
                if(keys && idle()) shortcut(chosen);
                else if(!keys && phone.mode==Phone.Mode.RECORDING)
                    phone.end(chosen==0?Phone.End.EDIT:Phone.End.POLISH);
            }
        }
        invalidate();
        return true;
    }
    void stopPad(){pad.cancelGesture();}
    void resetTouch(){
        pressing=null;
        lightMic(false);
        removeCallbacks(openMenu);removeCallbacks(showKeys);
        lastMenu=-1000;
        if(selected>=0) voice.setStateDescription(phone.mode==Phone.Mode.RECORDING?"收音中":null);
        selected=-1;
        java.util.Arrays.fill(focus,0);
        focusAt=0;
        if(moved) scroll.invalidate();
        held=true; tracking=moved=shortcuts=false;
        pad.cancelGesture();
        invalidate();
    }
    @Override protected void dispatchDraw(Canvas c){
        super.dispatchDraw(c);
        if(!shortcuts && !(moved && phone.mode==Phone.Mode.RECORDING)) return;
        boolean animate=ValueAnimator.areAnimatorsEnabled();
        long now=SystemClock.uptimeMillis();
        float t=animate?Math.min(1,(focusAt==0?16:now-focusAt)/90f):1;
        focusAt=now;
        for(int i=0;i<dropCount(shortcuts);i++){
            boolean over=i==selected;
            float goal=over?1:0;
            focus[i]+=Math.signum(goal-focus[i])*Math.min(Math.abs(goal-focus[i]),t);
            if(focus[i]!=goal) postInvalidateOnAnimation();
            float strength=focus[i]*focus[i]*(3-2*focus[i]);
            glass.drop(c,dropX(i,shortcuts)+(over?magnetX:0),
                    dropY()+(over?magnetY:0)-(animate?d(3)*strength:0),shortcuts?i:i+3,strength);
        }
    }
    private void label(Canvas c,String value,float cx,float cy,float size,int color){
        glass.fill(color);
        Paint p=glass.paint;
        p.setTextAlign(Paint.Align.CENTER);
        p.setTextSize(d(size));
        c.drawText(value,cx,cy-(p.ascent()+p.descent())/2,p);
    }
    // 只让正文进入采样层。其余控件照常参与系统的布局、事件、无障碍和前景绘制。
    @Override protected boolean drawChild(Canvas c,View child,long time){
        return child!=scroll && super.drawChild(c,child,time);
    }
    private void backdrop(Canvas c){
        glass.mist(c,getWidth(),getHeight(),blur);
        if(scroll.getVisibility()==VISIBLE) super.drawChild(c,scroll,getDrawingTime());
    }
    private void drawScene(Canvas c){
        glass.optics=null;
        if(!opticsFailed && Optics.supported(android.os.Build.VERSION.SDK_INT,c.isHardwareAccelerated())){
            if(gpu==null){
                try{gpu=new Optics();}
                catch(IllegalArgumentException | UnsupportedOperationException error){
                    opticsFailed=true;
                    android.util.Log.w("言漾","玻璃着色器不可用，已切换清透模式");
                }
            }
            if(gpu!=null){
                Canvas layer=gpu.begin(getWidth(),getHeight());
                try{backdrop(layer);}
                finally{gpu.finish(c,glass,corners,reach);}
                glass.optics=gpu;
                return;
            }
        }
        backdrop(c);
    }
    @Override protected void onDraw(Canvas c){
        super.onDraw(c);
        long now=SystemClock.uptimeMillis(),elapsed=now-feedbackAt;
        boolean reduced=!ValueAnimator.areAnimatorsEnabled();
        boolean tilting=tilt.frame(now,reduced);
        boolean live=phone.mode==Phone.Mode.RECORDING;
        if(live) motion.frame(now,reduced);
        glass.speaking=live && motion.fade>0?motion:null;
        drawScene(c);
        if(glass.optics==null && glass.speaking!=null) glass.edgeFallback(c,corners,getWidth(),getHeight());
        boolean alert=attention() && elapsed<1050;
        float shift=alert && !reduced?d(Motion.offset(elapsed)):0;
        boolean pearl=cue==Phone.Cue.VERIFIED && elapsed<940;
        if(cue==Phone.Cue.HELD && elapsed<1400){
            alert=true;
            postInvalidateDelayed(1400-elapsed);
        }else if(alert || pearl){
            if(!reduced && (pearl || elapsed<350)) postInvalidateOnAnimation();
            else postInvalidateDelayed((pearl?940:1050)-elapsed);
        }
        long age=now-signalSince;
        boolean linked=lamp==Glass.Signal.LOCAL || lamp==Glass.Signal.REMOTE;
        boolean flexing=now-pressAt<(micDown?124:295);
        glass.flex(reduced?0:pressure(now));
        boolean moving=flexing || lamp==Glass.Signal.ERROR && age<840 || linked && age<600;
        if(interactive && !reduced && (lamp==Glass.Signal.LINKING || moving)) postInvalidateOnAnimation();
        refresh.request(interactive && !reduced &&
                (moving || tilting || pearl || alert && elapsed<350 || live));
        // 以实际点击区域的中心绘制，让折射、按压光心与读屏焦点同步。
        float cy=(connection.getTop()+connection.getBottom())*.5f;
        float lampX=(connection.getLeft()+connection.getRight())*.5f;
        float menuX=(menu.getLeft()+menu.getRight())*.5f;
        if(lamp!=null) glass.status(c,lampX,cy,lamp,reduced?-1:age,
                !reduced && phone.mode==Phone.Mode.RECORDING?motion.center:0,pressing==connection,pressX,pressY);
        glass.more(c,menuX,cy,pressing==menu,pressX,pressY);
        if(idle()) {
            glass.liquid(c,x+shift,y,r,false,micDown,null,false,alert||pearl?cue:null,elapsed,reduced);
        } else if(phone.mode==Phone.Mode.RECORDING){
            if(waiting!=(!phone.link.deferredText() && motion.waiting(now))){
                waiting=!waiting;
                voice.setStateDescription(waiting?"收音中，等待成稿":"收音中");
            }
            if(!moved && waiting && !lookback && issue.getVisibility()!=VISIBLE){
                label(c,phone.text.isEmpty()?"正在收音":"等待转写",x,head,14,Glass.alpha(glass.ink(),180));
            }
            glass.liquid(c,x,y,r,false,micDown,motion,false,null,0,reduced);
            if(!reduced) postInvalidateOnAnimation();
        } else if(phone.editing()){
            editorTitle.setTranslationX(shift);
        } else if(phone.busy()){
            String status=phone.mode==Phone.Mode.POLISHING?"正在润色":phone.preparingImage()?"正在传输图片":phone.mode==Phone.Mode.SENDING?"等待 Mac 回执":"收齐尾句";
            glass.liquid(c,x,y,r,false,false,null,true,null,0,reduced);
            if(issue.getVisibility()!=VISIBLE) label(c,status,x,head,14,glass.ink());
        }
    }
}
