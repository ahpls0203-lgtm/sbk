package local.sbk.mobile;

import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.os.SystemClock;
import android.text.*;
import android.view.*;
import android.view.accessibility.AccessibilityNodeInfo;
import android.animation.ValueAnimator;
import android.os.Bundle;
import android.view.inputmethod.*;
import android.widget.*;

final class Home extends FrameLayout {
    final Glass glass;
    boolean blur;
    private final MainActivity app;
    private final Phone phone;
    private final View voice, menu, connection;
    private final Pad pad;
    private final TextView transcript,tail,discard,confirm,editorTitle;
    private final EditText editor;
    private final TextView issue;
    private final ScrollView scroll;
    private final int slop;
    private final Rim rim=new Rim();
    private Motion motion=new Motion();
    private float x,y,r,voiceRadius,head,corner,startX,startY,waitX,waitY;
    private int top,bottom,left,right;
    private boolean moved,held,lookback,touching;
    private Phone.Mode previous;
    private boolean waiting;
    private boolean micDown;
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
    private boolean signalError;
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
        slop=ViewConfiguration.get(activity).getScaledTouchSlop();
        setMotionEventSplittingEnabled(false);
        setWillNotDraw(false);
        pad=new Pad(activity);
        addView(pad);
        clearText.setShader(halo);
        clearText.setBlendMode(BlendMode.DST_OUT);
        scroll=new ScrollView(activity){
            // 仅在拖选时让字在两枚镜片附近渐隐，正文的滚动位置与换行不变。
            @Override protected void dispatchDraw(Canvas c){
                float y=dropY()-getTop(),r=d(54);
                if(!moved || phone.mode!=Phone.Mode.RECORDING || y-r>=getHeight()){
                    super.dispatchDraw(c);return;
                }
                // ScrollView 的子画布以整篇稿件为坐标系，裁层与光心要一起随滚动偏移。
                int offset=getScrollY();
                int layer=c.saveLayer(0,offset,getWidth(),offset+getHeight(),null);
                super.dispatchDraw(c);
                for(int i=0;i<2;i++){
                    c.save();
                    c.translate(dropX(i,false)-getLeft(),y+offset);
                    c.scale(r,r);
                    c.drawCircle(0,0,1,clearText);
                    c.restore();
                }
                c.restoreToCount(layer);
            }
            @Override public boolean onTouchEvent(MotionEvent event){
                if(event.getActionMasked()==MotionEvent.ACTION_DOWN &&
                   !canScrollVertically(-1) && !canScrollVertically(1)) return false;
                return super.onTouchEvent(event);
            }
        };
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
        connection=new View(activity);
        connection.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
        connection.setAccessibilityLiveRegion(ACCESSIBILITY_LIVE_REGION_POLITE);
        addView(connection);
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
                    info.addAction(new AccessibilityNodeInfo.AccessibilityAction(REFINE,"停止并预览润色"));
                } else if(host==voice && idle() && phone.canPoint()){
                    for(int i=0;i<KEYS.length;i++)
                        info.addAction(new AccessibilityNodeInfo.AccessibilityAction(ERASE+i,KEY_LABEL[i]));
                } else if(host==menu && idle()){
                    info.addAction(new AccessibilityNodeInfo.AccessibilityAction(SEND_CLIP,"发送剪贴内容到 Mac"));
                }
            }
            @Override public boolean performAccessibilityAction(View host,int action,Bundle args){
                if(!host.isEnabled() || !host.isShown() || !host.hasWindowFocus()) return false;
                if(host==voice && (action==EDIT || action==REFINE) && phone.mode==Phone.Mode.RECORDING){
                    resetTouch();
                    phone.end(action==EDIT?Phone.End.EDIT:Phone.End.POLISH);return true;
                }
                if(host==voice && idle() && action>=ERASE && action<ERASE+KEYS.length){
                    resetTouch();return shortcut(action-ERASE);
                }
                if(host==menu){
                    if(action==AccessibilityNodeInfo.ACTION_CLICK){ resetTouch();touch(Haptics.Touch.TAP);app.settings();return true; }
                    if(action==SEND_CLIP && idle()){ resetTouch();touch(Haptics.Touch.TWICE);app.sendClipboard();return true; }
                }
                return super.performAccessibilityAction(host,action,args);
            }
        };
        voice.setAccessibilityDelegate(delegate);
        menu.setAccessibilityDelegate(delegate);
        tail=chip("↓  回到最新",v->{touch(Haptics.Touch.TAP);lookback=false; toEnd();});
        tail.setContentDescription("回到最新");
        discard=chip("取消",v->{touch(Haptics.Touch.BACK);phone.dismissEditor();});
        confirm=chip("发送到 Mac",v->{touch(Haptics.Touch.ACCEPT);phone.confirm();});
        scroll.setOnTouchListener((v,event)->{
            int a=event.getActionMasked();
            if(a==MotionEvent.ACTION_DOWN){
                if(!v.canScrollVertically(-1) && !v.canScrollVertically(1)) return false;
                touching=true;
            }
            if(a==MotionEvent.ACTION_UP || a==MotionEvent.ACTION_CANCEL) {
                touching=false;
                if(!lookback) toEnd();
            }
            return false;
        });
        scroll.setOnScrollChangeListener((v,sx,sy,ox,oy)->{
            int gap=transcript.getHeight()-scroll.getHeight()-sy;
            if((touching || sy<oy) && gap>d(16)) lookback=true;
            if(gap<=d(8)) lookback=false;
            visible(tail,lookback && scroll.isShown());
        });
        setOnApplyWindowInsetsListener((view,insets)->{
            Insets safe=insets.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout()|WindowInsets.Type.ime());
            top=safe.top;bottom=safe.bottom;left=safe.left;right=safe.right;
            RoundedCorner rc=insets.getRoundedCorner(RoundedCorner.POSITION_TOP_LEFT);
            corner=rc==null?d(26):Math.max(0,rc.getRadius()-d(2));
            requestLayout();
            return insets;
        });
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
        for(TextView v:new TextView[]{tail,discard,confirm}){
            boolean primary=v==confirm || v==tail;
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
        String title=phone.keepDraft()?"暂存":phone.mode==Phone.Mode.PREVIEW?"用原文":"取消";
        if(!title.contentEquals(discard.getText())) discard.setText(title);
    }
    void update(){
        Phone.Mode mode=phone.mode;
        boolean changed=previous!=mode;
        boolean failed=phone.link.connectionError();
        if(signal!=phone.status || signalError!=failed){
            signal=phone.status;signalError=failed;signalSince=SystemClock.uptimeMillis();
            resetTouch();
        }
        boolean live=mode==Phone.Mode.RECORDING;
        boolean showText=live || mode==Phone.Mode.DRAINING || mode==Phone.Mode.POLISHING;
        String state=phone.status==Link.Status.READY?"已连接 Mac":phone.status==Link.Status.CONNECTING?"正在连接 Mac":
                failed?"Mac 连接异常":phone.status==Link.Status.OFFLINE?"Mac 已断开":"未配对";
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
            visible(scroll,showText); visible(tail,lookback && showText);
            voice.setContentDescription(live?"停止听写，拖动可编辑或润色":"语音输入，长按下半部可操作 Mac 退格、复制、粘贴");
            voice.setStateDescription(live?"收音中":null);
            menu.setEnabled(!phone.busy() && !live);
            previous=mode;
            requestLayout();
        }
        // 换线、断开或重连不切换编辑态，也必须同步按钮，不能重设正文和光标。
        if(phone.editing()){
            refreshDiscard();
            boolean local=phone.needsLocal();
            confirm.setEnabled(!local && phone.ready());
            confirm.setAlpha(confirm.isEnabled()?1f:.65f);
            confirm.setText(local?"回同网后发送":!phone.ready()?"连接后发送":
                    phone.review.uncertain?"核对后重发":mode==Phone.Mode.PREVIEW?"确认发送":"发送到 Mac");
        }
        visible(pad,phone.canPoint());
        if(showText && !rendered.equals(phone.text)){
            rendered=phone.text;
            motion.update(rendered,SystemClock.uptimeMillis());
            int old=scroll.getScrollY();
            transcript.setText(rendered);
            if(!lookback && !touching) toEnd();
            else post(()->{if(lookback && !touching) scroll.scrollTo(0,old);});
        }
        invalidate();
    }
    private void toEnd(){
        post(()->{
            if(lookback || touching) return;
            scroll.scrollTo(0,Math.max(0,transcript.getHeight()-scroll.getHeight()));
            visible(tail,false);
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
        head=top+Math.max(d(24),Math.min(d(30),h*.115f));
        // 主键和录音、等待、回执共用同一坐标系。短横屏给右侧回看留足热区。
        boolean shortScreen=h<d(370);
        r=Math.min(shortScreen?d(26):d(36),w*.122f);
        y=top+h*.80f;
        int side=Math.round(Math.max(d(16),Math.min(d(34),w*.082f)));
        float start=head+Math.max(d(26),Math.min(d(39),h*.13f));
        float edge=top+h;
        // 横屏键盘压缩可用高度时，仍保留完整点击区域及上下间距。
        float chipHeight=d(48);
        float footer=edge-Math.max(chipHeight/2+d(10),Math.min(d(48),h*.16f));
        float editorEnd=footer-Math.max(chipHeight/2+d(8),Math.min(d(43),h*.13f));
        // 短屏把回看和语音键横排，控件优先保证 48dp 命中区。正文始终避开按钮。
        float hit=Math.max(d(24),r);
        voiceRadius=2*r;
        y=Math.min(y,edge-hit-d(8));
        float end=y-hit-d(shortScreen?8:64);
        float tailWidth=shortScreen?Math.min(d(126),w/2-voiceRadius-d(18)):d(126);
        waitX=shortScreen?x+voiceRadius+d(9)+tailWidth/2:x;
        waitY=shortScreen?y:y-hit-d(32);
        String back=tailWidth<d(107)?"↓":"↓  回到最新";
        if(!back.contentEquals(tail.getText())) tail.setText(back);
        box(menu,getWidth()-right-d(39),head,d(56),d(48));
        box(connection,left+d(39),head,d(48),d(48));
        box(editorTitle,x,head,w-d(140),d(40));
        box(issue,x,head,w-d(132),d(56));
        box(voice,x,y,2*voiceRadius,2*hit);
        box(scroll,x,(start+end)/2,w-2*side,end-start);
        if(scroll.getVisibility()==VISIBLE && !touching && !lookback) {
            scroll.scrollTo(0,Math.max(0,transcript.getHeight()-scroll.getHeight()));
        }
        box(editor,x,(start+editorEnd)/2,w-2*side,editorEnd-start);
        box(tail,waitX,waitY,tailWidth,chipHeight);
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
            if(idle()) app.sendClipboard(); else app.settings();
        } else { lastMenu=now; postDelayed(openMenu,ViewConfiguration.getDoubleTapTimeout()); }
    }
    // 手指从主键起步，浮珠的位置与命中使用相同的屏幕坐标。回到键上或拖远即放弃。
    private float dropX(int i,boolean keys){
        float spacing=Math.min(d(keys?72:89),(getWidth()-left-right)*.27f);
        return x+(keys?i-1:2*i-1)*spacing;
    }
    private float dropY(){return Math.max(top+d(30),y-r-d(51));}
    private void choose(float px,float py,boolean keys){
        float distance=d(33);
        int next=-1;
        if(py<y-r-d(6)) for(int i=0;i<(keys?3:2);i++){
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
            announceForAccessibility(keys?KEY_LABEL[next]:next==0?"编辑原稿":"预览润色");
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
            if(idle()){
                glass.touchLight(e.getX()/v.getWidth(),e.getY()/v.getHeight());
                lightMic(true);
                if(e.getY()>=v.getHeight()/2f) postDelayed(showKeys,ViewConfiguration.getLongPressTimeout());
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
        lightMic(false);
        removeCallbacks(openMenu);removeCallbacks(showKeys);
        lastMenu=-1000;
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
        for(int i=0;i<(shortcuts?3:2);i++){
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
    @Override protected void onDraw(Canvas c){
        super.onDraw(c);
        glass.mist(c,getWidth(),getHeight(),blur);
        long now=SystemClock.uptimeMillis(),elapsed=now-feedbackAt;
        boolean reduced=!ValueAnimator.areAnimatorsEnabled();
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
        boolean pulse=!reduced && (phone.status==Link.Status.CONNECTING || signalError && age<940);
        if(pulse) postInvalidateOnAnimation();
        glass.status(c,left+d(39),head,phone.status,signalError,pulse?age:-1);
        glass.more(c,getWidth()-right-d(39),head);
        if(idle()) {
            c.save();
            c.translate(shift,0);
            glass.liquid(c,x,y,r,false,micDown,null,false,alert||pearl?cue:null,elapsed,reduced);
            c.restore();
        } else if(phone.mode==Phone.Mode.RECORDING){
            float phase=motion.frame(now,reduced);
            if(waiting!=motion.waiting(now)){
                waiting=!waiting;
                voice.setStateDescription(waiting?"收音中，等待成稿":"收音中");
            }
            float strength=reduced?.24f:.15f*motion.breathe(now)+.25f*motion.center+.29f*motion.energy;
            rim.draw(c,glass,getWidth(),getHeight(),corner,phase,strength,motion.energy);
            if(!moved && waiting && !lookback){
                label(c,phone.text.isEmpty()?"正在收音":"等待转写",waitX,waitY,14,Glass.alpha(glass.ink(),180));
            }
            glass.liquid(c,x,y,r,false,micDown,motion,false,null,0,reduced);
            if(!reduced) postInvalidateOnAnimation();
        } else if(phone.editing()){
            editorTitle.setTranslationX(shift);
        } else if(phone.busy()){
            String status=phone.mode==Phone.Mode.POLISHING?"正在润色":phone.preparingImage()?"正在传输图片":phone.mode==Phone.Mode.SENDING?"等待 Mac 回执":"收齐尾句";
            glass.liquid(c,x,y,r,false,false,null,true,null,0,reduced);
            if(tail.getVisibility()!=VISIBLE) label(c,status,waitX,waitY,14,glass.ink());
        }
    }
}
