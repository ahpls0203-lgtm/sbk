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
    private final TextView transcript,tail,discard,confirm,paste,copy,erase,editorTitle;
    private final EditText editor;
    private final ScrollView scroll;
    private final int slop;
    private final Rim rim=new Rim();
    private Motion motion=new Motion();
    private float x,y,r,voiceRadius,head,corner,dragX,dragY,startX,startY,waitX,waitY;
    private int top,bottom,left,right;
    private boolean moved,held,lookback,touching,erasing;
    private Phone.Mode previous;
    private Phone.End destination;
    private boolean waiting;
    private boolean micDown;
    private long feedbackAt=-1000;
    private Phone.Cue cue;
    private static final int EDIT=0x7f0a0001, REFINE=0x7f0a0002, SEND_CLIP=0x7f0a0003;
    private long lastMenu=-1000;
    private String rendered="";
    private final Runnable openMenu=()->{ lastMenu=-1000; appSettings(); };
    private final Runnable enterPad=()->{
        if(!moved && idle()) { held=true; haptic(); enterPadMode(); }
    };
    private final Runnable repeatErase=new Runnable(){
        @Override public void run(){
            if(erasing && phone.pointer(Link.Action.BACKSPACE,0,0)) postDelayed(this,78);
        }
    };
    private void lightMic(boolean down){
        if(micDown==down) return;
        micDown=down;
        invalidate();
    }
    private void enterPadMode(){ lightMic(false); phone.pad(); }
    private void appSettings(){ app.settings(); }
    private boolean idle(){ return phone.mode==Phone.Mode.IDLE; }
    private void haptic(){ performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK); }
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
        scroll=new ScrollView(activity);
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
            public void afterTextChanged(Editable s){ phone.edit(s.toString()); }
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
        voice.setOnLongClickListener(v->{if(!idle()) return false;enterPadMode();return true;});
        menu=button("设置，双击发送剪贴文字、链接或单张图片",v->menuTap());
        connection=new View(activity);
        connection.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
        connection.setAccessibilityLiveRegion(ACCESSIBILITY_LIVE_REGION_POLITE);
        addView(connection);
        // 读屏用户通过动作菜单进入拖动的两个分支；普通双击激活设置不会读取剪贴板。
        AccessibilityDelegate delegate=new AccessibilityDelegate(){
            @Override public void onInitializeAccessibilityNodeInfo(View host,AccessibilityNodeInfo info){
                super.onInitializeAccessibilityNodeInfo(host,info);
                info.setClassName(Button.class.getName());
                if(host==voice && phone.mode==Phone.Mode.RECORDING){
                    info.addAction(new AccessibilityNodeInfo.AccessibilityAction(EDIT,"停止并编辑原稿"));
                    info.addAction(new AccessibilityNodeInfo.AccessibilityAction(REFINE,"停止并预览润色"));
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
                if(host==menu){
                    if(action==AccessibilityNodeInfo.ACTION_CLICK){ resetTouch();app.settings();return true; }
                    if(action==SEND_CLIP && idle()){ resetTouch();app.sendClipboard();return true; }
                }
                return super.performAccessibilityAction(host,action,args);
            }
        };
        voice.setAccessibilityDelegate(delegate);
        menu.setAccessibilityDelegate(delegate);
        tail=chip("↓  回到最新",v->{lookback=false; toEnd();});
        tail.setContentDescription("回到最新");
        discard=chip("取消",v->{if(phone.mode==Phone.Mode.PREVIEW) phone.raw(); else phone.cancel();});
        confirm=chip("发送到 Mac",v->phone.confirm());
        erase=chip("退格",v->phone.pointer(Link.Action.BACKSPACE,0,0));
        erase.setOnTouchListener(this::eraseTouch);
        copy=chip("复制",v->phone.pointer(Link.Action.COPY,0,0));
        paste=chip("粘贴",v->phone.pointer(Link.Action.PASTE,0,0));
        scroll.setOnTouchListener((v,event)->{
            int a=event.getActionMasked();
            if(a==MotionEvent.ACTION_DOWN) touching=true;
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
        transcript.setTextColor(glass.ink());
        for(TextView v:new TextView[]{tail,discard,confirm,erase,copy,paste}){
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
    void update(){
        Phone.Mode mode=phone.mode;
        boolean changed=previous!=mode;
        boolean isPad=mode==Phone.Mode.PAD;
        boolean live=mode==Phone.Mode.RECORDING;
        boolean showText=live || mode==Phone.Mode.DRAINING || mode==Phone.Mode.POLISHING;
        String state=phone.status==Link.Status.READY?"已连接 Mac":phone.status==Link.Status.CONNECTING?"正在连接 Mac":
                phone.status==Link.Status.OFFLINE?"Mac 已断开":"未配对";
        if(!state.equals(connection.getContentDescription())) connection.setContentDescription(state);
        if(changed){
            resetTouch();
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
                discard.setText(mode==Phone.Mode.PREVIEW?"用原文":"取消");
                editorTitle.setText(phone.review!=Phone.Review.NONE?phone.review.title:
                        mode==Phone.Mode.PREVIEW?"润色预览":"编辑原稿");
                confirm.setText(phone.review.uncertain?"核对后重发":mode==Phone.Mode.PREVIEW?"确认发送":"发送到 Mac");
            }
            visible(editorTitle,phone.editing());
            visible(editor,phone.editing());
            visible(confirm,phone.editing()); visible(discard,phone.editing());
            visible(voice,live || isPad || idle());
            visible(pad,isPad); visible(erase,isPad); visible(copy,isPad); visible(paste,isPad);
            visible(scroll,showText); visible(tail,lookback && showText);
            voice.setContentDescription(live?"停止听写，拖动可编辑或润色":isPad?"返回语音":"语音输入，长按进入触控板");
            voice.setLongClickable(idle());
            voice.setStateDescription(live?"收音中":null);
            menu.setEnabled(!phone.busy() && !live);
            previous=mode;
            requestLayout();
        }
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
        boolean attention=attention();
        performHapticFeedback(attention || value==Phone.Cue.CANCEL ?
                HapticFeedbackConstants.CONTEXT_CLICK : HapticFeedbackConstants.CONFIRM);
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
        r=Math.min(Math.min(w*.173f,h*.19f),d(72));
        boolean compact=phone.mode==Phone.Mode.RECORDING || phone.mode==Phone.Mode.PAD || phone.busy();
        y=top+h*(compact?.86f:.8f);
        if(compact) r=Math.min(d(32),r);
        int side=Math.round(Math.max(d(16),Math.min(d(34),w*.082f)));
        float start=head+Math.max(d(26),Math.min(d(39),h*.13f));
        float edge=top+h;
        // 横屏键盘压缩可用高度时，仍保留完整点击区域及上下间距。
        float chipHeight=d(48);
        float footer=edge-Math.max(chipHeight/2+d(10),Math.min(d(48),h*.16f));
        float editorEnd=footer-Math.max(chipHeight/2+d(8),Math.min(d(43),h*.13f));
        // 短屏把回看和触板操作横排，控件优先保证 48dp 命中区。正文始终避开按钮。
        boolean shortScreen=h<d(370);
        if(shortScreen && compact) r=Math.min(r,d(26));
        float hit=Math.max(d(24),r);
        voiceRadius=phone.mode==Phone.Mode.RECORDING ? Math.max(hit,Math.min(d(64),w*.20f)) : hit;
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
        float width=shortScreen?Math.min(d(86),(w/2-hit-d(24))/2):Math.min(d(95),w*.26f);
        float bar=shortScreen?y:y-hit-d(43);
        float padEnd=bar-(shortScreen?hit+d(8):d(32));
        box(pad,x,(start+padEnd)/2,w-2*side,padEnd-start);
        float dx=hit+d(8)+width/2;
        box(erase,x-(shortScreen?dx:width*1.14f),bar,width,chipHeight);
        box(copy,shortScreen?x+dx:x,bar,width,chipHeight);
        box(paste,x+(shortScreen?dx+width+d(8):width*1.14f),bar,width,chipHeight);
    }
    private void menuTap(){
        long now=SystemClock.uptimeMillis();
        removeCallbacks(openMenu);
        if(now-lastMenu<=ViewConfiguration.getDoubleTapTimeout()){
            lastMenu=-1000;
            if(idle()) app.sendClipboard(); else app.settings();
        } else { lastMenu=now; postDelayed(openMenu,ViewConfiguration.getDoubleTapTimeout()); }
    }
    private boolean eraseTouch(View v,MotionEvent e){
        switch(e.getActionMasked()){
            case MotionEvent.ACTION_DOWN:
                erasing=true;
                v.performClick();
                if(erasing) postDelayed(repeatErase,420);
                break;
            case MotionEvent.ACTION_MOVE:
                if(e.getX()>=0 && e.getX()<=v.getWidth() && e.getY()>=0 && e.getY()<=v.getHeight()) break;
                erasing=false;removeCallbacks(repeatErase);break;
            default: erasing=false;removeCallbacks(repeatErase);break;
        }
        return true;
    }
    private boolean voiceTouch(View v,MotionEvent e){
        int a=e.getActionMasked();
        if(a==MotionEvent.ACTION_DOWN){
            removeCallbacks(openMenu); lastMenu=-1000;
            startX=e.getRawX(); startY=e.getRawY(); moved=held=false;
            lightMic(idle());
            if(idle()) postDelayed(enterPad,ViewConfiguration.getLongPressTimeout());
            return true;
        }
        if(a==MotionEvent.ACTION_CANCEL || e.getPointerCount()>1 || (e.getFlags()&MotionEvent.FLAG_CANCELED)!=0){
            resetTouch(); invalidate();return true;
        }
        if(held) return true;
        float dx=e.getRawX()-startX,dy=e.getRawY()-startY;
        if(Math.hypot(dx,dy)>slop){ moved=true; removeCallbacks(enterPad); }
        if(moved || a==MotionEvent.ACTION_UP) lightMic(false);
        if(phone.mode==Phone.Mode.RECORDING && moved && !held){
            dragX=Math.max(-d(106),Math.min(d(106),dx)); dragY=Math.max(-d(105),Math.min(d(18),dy));
            Phone.End next=dy<-d(47) && Math.abs(dx)>d(36)?(dx<0?Phone.End.EDIT:Phone.End.POLISH):null;
            if(next!=null && next!=destination) haptic();
            destination=next;
        }
        if(a==MotionEvent.ACTION_UP){
            removeCallbacks(enterPad);
            if(!held && !moved) v.performClick();
            else if(!held && destination!=null) phone.end(destination);
            dragX=dragY=0; destination=null;moved=false;held=true;
        }
        invalidate();
        return true;
    }
    void resetTouch(){
        lightMic(false);
        removeCallbacks(openMenu);removeCallbacks(repeatErase);removeCallbacks(enterPad);
        lastMenu=-1000;erasing=moved=false;held=true;
        dragX=dragY=0; destination=null;
        pad.cancelGesture();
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
        if(glass.dark){
            if(phone.editing()) glass.protectText(c,getWidth(),getHeight(),editor.getBottom());
            else if(scroll.getVisibility()==VISIBLE && !rendered.isEmpty())
                glass.protectText(c,getWidth(),getHeight(),scroll.getBottom());
        } else if(phone.editing()) c.drawColor(0x65f4f8ff);
        long now=SystemClock.uptimeMillis(),elapsed=now-feedbackAt;
        boolean reduced=!ValueAnimator.areAnimatorsEnabled();
        boolean alert=attention() && elapsed<1050;
        float shift=alert && !reduced?d(Motion.offset(elapsed)):0;
        if(alert) {
            if(!reduced && elapsed<350) postInvalidateOnAnimation();
            else postInvalidateDelayed(1050-elapsed);
        }
        glass.status(c,left+d(39)+shift,head,phone.status);
        glass.more(c,getWidth()-right-d(39),head);
        if(idle()) {
            if(alert){
                glass.lens(c,x+shift,y,r);
                glass.receipt(c,x+shift,y,r,cue);
            } else glass.microphone(c,x,y,r,micDown);
        } else if(phone.mode==Phone.Mode.RECORDING){
            float phase=motion.frame(now,reduced);
            if(waiting!=motion.waiting(now)){
                waiting=!waiting;
                voice.setStateDescription(waiting?"收音中，等待成稿":"收音中");
            }
            float strength=reduced?.36f:.17f*motion.breathe(now)+.38f*motion.wave[6]+.41f*motion.energy;
            rim.draw(c,glass,getWidth(),getHeight(),corner,phase,strength,motion.energy);
            if(moved){
                for(int sign:new int[]{-1,1}){
                    float cx=x+sign*Math.min(d(96),getWidth()*.25f),cy=y-d(88);
                    boolean over=destination==(sign<0?Phone.End.EDIT:Phone.End.POLISH);
                    glass.glass(c,cx,cy,d(over?35:28));
                    label(c,sign<0?"编辑":"润色",cx,cy,14,glass.ink());
                }
            } else if(waiting && !lookback){
                label(c,phone.text.isEmpty()?"正在收音":"等待转写",waitX,waitY,14,Glass.alpha(glass.ink(),180));
            }
            float cx=x+dragX*.46f,cy=y+dragY*.46f;
            glass.waveform(c,cx,cy,voiceRadius,r,motion.wave);
            if(!reduced) postInvalidateOnAnimation();
        } else if(phone.mode==Phone.Mode.PAD){
            float w=pad.getWidth(),h=pad.getHeight();
            RectF box=glass.rect;
            box.set(pad.getLeft(),pad.getTop(),pad.getRight(),pad.getBottom());
            glass.fill(glass.dark?0x14000000:0x3dffffff);
            c.drawRoundRect(box,d(28),d(28),glass.paint);
            glass.stroke(glass.dark?0x4affffff:0xd0ffffff,d(1));
            c.drawRoundRect(box,d(28),d(28),glass.paint);
            label(c,"触控板",pad.getLeft()+w/2,pad.getTop()+h/2,17,Glass.alpha(glass.ink(),100));
            glass.lens(c,x,y,r);glass.mic(c,x,y,r);
        } else if(phone.editing()){
            editorTitle.setTranslationX(shift);
        } else if(phone.busy()){
            String status=phone.mode==Phone.Mode.POLISHING?"正在润色":phone.preparingImage()?"正在传输图片":phone.mode==Phone.Mode.SENDING?"等待 Mac 回执":"收齐尾句";
            label(c,status,x,y,16,glass.ink());
        }
    }
}
