package local.sbk.mobile;

import android.graphics.*;

final class Glass {
    // 悬浮玻璃用独立长短轴，绘制和离屏读回取同一套尺寸（dp）。
    // 竖键只沿长轴舒展，窗口、收起后的手势排除区和 10.5dp 圆肩均不变。
    static final float SIDE_RADIUS=10.5f, SIDE_HALF_HEIGHT=89f*.5f;
    static final float SIDE_EXTENT=27f*SIDE_HALF_HEIGHT/SIDE_RADIUS;
    private static final float SIDE_ASPECT=SIDE_HALF_HEIGHT/SIDE_RADIUS;
    private static float cap(float v,boolean vertical){
        return Math.max(0,vertical?1-(1-Math.abs(v))*SIDE_ASPECT:2*Math.abs(v)-1);
    }
    final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
    final RectF rect = new RectF();
    private static final Shader.TileMode CLAMP=Shader.TileMode.CLAMP;
    private final float density;
    private Bitmap backing;
    private RenderNode mistLayer;
    private int width,height;
    Optics optics;
    Motion speaking;
    private final Path outerEdge=new Path();
    private final float[] radii=new float[8];
    // 旧系统只画两道柔边，不分配全屏位图。竖键沿实际弯曲路径裁切。
    void edgeFallback(Canvas c,float[] corners,int w,int h) {
        outerEdge.rewind();
        for(int i=0;i<8;i++) radii[i]=corners[i/2];
        outerEdge.addRoundRect(0,0,w,h,radii,Path.Direction.CW);
        softMetal(c,outerEdge,w*.5f,h*.5f,d(1),0);
    }
    private SweepGradient alloy;
    private boolean darkAlloy;
    private void softMetal(Canvas c,Path edge,float x,float y,float scale,float rotation){
        if(alloy==null || darkAlloy!=dark){
            int[] s=dark?new int[]{0xff1f0d4d,0xff4d21a3,0xffb57af2,0xffb58ffa,0xfff2e8ff}
                        :new int[]{0xff2b1261,0xff5424a8,0xffa86ee8,0xffab85f0,0xfff5ebff};
            alloy=new SweepGradient(0,0,new int[]{s[4],s[3],s[2],s[1],s[0],s[1],s[2],s[3],s[2],s[1],s[0],s[1],s[2],s[3],s[4]},null);
            darkAlloy=dark;
        }
        transform.setRotate(360*speaking.phase()+rotation);
        transform.postTranslate(x,y);
        alloy.setLocalMatrix(transform);
        c.save();c.clipPath(edge);
        line(alloy,8*scale);paint.setAlpha(byteValue(72*speaking.fade));c.drawPath(edge,paint);
        line(alloy,3*scale);paint.setAlpha(byteValue((155+18*speaking.center)*speaking.fade));c.drawPath(edge,paint);
        c.restore();
    }
    private boolean night,blurred;
    boolean dark;
    Glass(float density) { this.density = density; }
    float d(float units) { return units * density; }
    int ink() { return dark ? 0xfff2f3f5 : 0xff24282e; }
    int subtle() { return dark ? 0xffacc5e3 : 0xff466283; }
    int primary() { return dark ? 0xff87d8ff : 0xff1063ba; }
    int onPrimary() { return dark ? 0xff05213d : Color.WHITE; }
    static int alpha(int color,int a) { return (a << 24) | (color & 0xffffff); }
    void fill(int color) {
        paint.setShader(null);
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(color);
    }
    private void shade(Shader gradient) {
        fill(Color.WHITE);
        paint.setShader(gradient);
    }
    void stroke(int color,float width) {
        fill(color);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(width);
        paint.setStrokeCap(Paint.Cap.ROUND);
        paint.setStrokeJoin(Paint.Join.ROUND);
    }
    private void line(Shader gradient,float width){
        stroke(Color.WHITE,width);
        paint.setShader(gradient);
    }
    // 底色只在尺寸或主题变化时重绘。系统壁纸由窗口管理器在其后合成。
    void mist(Canvas c,float w,float h,boolean blur) {
        if(w<1 || h<1) return;
        boolean changed=width!=w || height!=h || night!=dark || blurred!=blur;
        if(changed){
            backing=null;
            mistLayer=null;
            width=(int)w;
            height=(int)h;
            night=dark;
            blurred=blur;
        }
        if(c.isHardwareAccelerated()){
            if(mistLayer==null){
                mistLayer=new RenderNode("雾霜底色");
                mistLayer.setPosition(0,0,width,height);
            }
            if(!mistLayer.hasDisplayList()){
                RecordingCanvas layer=mistLayer.beginRecording();
                try{scene(layer,w,h,blur);}
                finally{mistLayer.endRecording();}
            }
            c.drawRenderNode(mistLayer);
            return;
        }
        if(backing==null){
            float scale=Math.min(1,(float)Math.sqrt(2800000f/(w*h)));
            int cols=Math.max(1,Math.round(w*scale)),rows=Math.max(1,Math.round(h*scale));
            backing=Bitmap.createBitmap(cols,rows,Bitmap.Config.ARGB_8888);
            Canvas layer=new Canvas(backing);
            layer.scale(cols/w,rows/h);
            scene(layer,w,h,blur);
        }
        fill(Color.WHITE);
        rect.set(0,0,w,h);
        c.drawBitmap(backing,null,rect,paint);
    }
    private void scene(Canvas c,float w,float h,boolean blur) {
        // 单一低对比冷灰明度渐变，透光时由系统在后方合成窗口模糊。
        int opacity=blur?174:255;
        int[] bed=dark?new int[]{0xff23262a,0xff121417,0xff050608}:
                new int[]{0xfffafbfc,0xffeff1f4,0xffe0e4e9};
        for(int i=0;i<bed.length;i++) bed[i]=alpha(bed[i],opacity);
        shade(new LinearGradient(0,0,w*.48f,h,bed,new float[]{0,.49f,1},CLAMP));
        c.drawRect(0,0,w,h,paint);
        // 一块固定的 1.8% 灰阶噪声随底图缓存，避免闪烁和整屏逐像素循环。
        int[] grain=new int[128*128];
        java.util.Random random=new java.util.Random(117);
        for(int i=0;i<grain.length;i++) grain[i]=alpha(random.nextBoolean()?Color.WHITE:Color.BLACK,random.nextInt(6));
        Bitmap tile=Bitmap.createBitmap(grain,128,128,Bitmap.Config.ARGB_8888);
        shade(new BitmapShader(tile,Shader.TileMode.REPEAT,Shader.TileMode.REPEAT));
        c.drawRect(0,0,w,h,paint);
    }

    static int mix(int a,int b,int weight){
        int rb=0x00ff00ff,other=256-weight;
        return ((((a&rb)*other+(b&rb)*weight)>>>8)&rb) |
                (((((a>>>8)&rb)*other+((b>>>8)&rb)*weight))&0xff00ff00);
    }
    private final Path shape=new Path();
    private static final int SEGMENTS=72;
    private final float[] mesh=new float[(SEGMENTS+1)*4];
    private final Matrix transform=new Matrix();
    Optics.Rail rail;
    private boolean railFailed;
    private final Shader pearl=new LinearGradient(-20,0,20,0,
            new int[]{0x00fffbeb,0x43ffefdd,0xdcfffffc,0x4dfff9ee,0x00fffdf3},
            new float[]{0,.3f,.5f,.7f,1},CLAMP);
    private final Shader silk=new LinearGradient(-96,-26,96,26,
            new int[]{0xffffffff,0x76ffffff,0x13464b52,0x65ffffff,0xf7ffffff},null,CLAMP);
    private final Shader spot=new RadialGradient(0,0,1,0xeaffffff,0x00ffffff,CLAMP);
    private final Shader contact=new RadialGradient(0,0,39,
            new int[]{0xf5ffffff,0x6af6f8fa,0x00f6f8fa},null,CLAMP);
    private static float soft(float x){ return (float)Math.exp(-x*x); }
    private static float ease(float x){ x=Math.max(0,Math.min(1,x));return x*x*(3-2*x); }
    private static int byteValue(float x){ return Math.max(0,Math.min(255,Math.round(x))); }
    private static final float REST=SIDE_RADIUS+2.85f;
    private float tuck,spread,wall,anchor;
    private boolean returning;
    float dock(float amount,float openingFrom,boolean left,int gap,int width,int travel){
        // 近边拖出半个热区前保持抓取点不滑动；快速换侧时在半程前完全回中。
        float start=Math.min(d(24),travel*.2f);
        float free=ease((gap-start)/Math.max(1,Math.min(d(52),travel*.5f-start)));
        tuck=amount*(1-free);
        returning=openingFrom==1;
        spread=ease((openingFrom-tuck)/.24f);
        wall=left?1:-1;
        anchor=REST+(3-REST)*ease(tuck);
        return d(anchor)+(width*.5f-d(anchor))*free;
    }
    // 两条接触线从腹部向圆肩传播。近壁先润湿，内侧随后收颈，在末端只回弹一次。
    private static float pulse(float u){
        float t=ease(u);
        return 4*t*(1-t);
    }
    // 中间、肩部、端部只取真实先后包络，网格和轮廓共用一条截面。
    private void contour(float power,float echo,float tip,boolean vertical){
        shape.rewind();
        // 竖向声峰沿用固定的局部振幅，给 96dp 窗口两端的柔边留出空间。
        float end=(vertical?SIDE_EXTENT:54)+2.55f*tip+1.08f*power, base=27+1.75f*power;
        // 截面沿长轴均分，轮廓另按弧角取样，圆头处加密，避免等距截面切出平角。
        for(int i=0;i<=SEGMENTS;i++){
            float v=2f*i/SEGMENTS-1;
            float radius=base+3.8f*power*soft(1.95f*v)+2.48f*echo*soft((Math.abs(v)-.56f)*3.8f);
            float bend=.72f*(echo-power)*(float)Math.sin(3*v);
            float along=end*v;
            if(vertical && tuck>0){
                float a=Math.abs(v),lag=ease(a/.86f);
                float close=tuck-.32f*lag,open=1-tuck-.28f*lag;
                float near=ease(close/.22f),far=ease((close-.08f)/.465f);
                float dip=pulse((close-.43f)/.25f);
                float lip=2.85f*(1-near)-1.35f*pulse(close/.49f);
                float reach=REST+SIDE_RADIUS-(REST+SIDE_RADIUS-6)*far-1.45f*dip;
                if(spread>0){
                    float push=ease(open/.53f),release=ease((open-.35f)/.37f);
                    lip+=spread*(2.85f*release-.78f*pulse(open/.56f)-lip);
                    reach+=spread*(6+(REST+SIDE_RADIUS-6)*push+1.27f*pulse((open-.37f)/.35f)-reach);
                }
                float scale=27/SIDE_RADIUS;
                bend=bend*(1-tuck)+wall*scale*(anchor-(lip+reach)*.5f);
                radius=(radius-27)*(1-tuck)+scale*(reach-lip)*.5f;
                // 细条的圆头半径随末端厚度一起变，避免把 10.5dp 圆肩横压成尖角。
                float tail=ease((tuck-.4f)/.47f);
                tail+=spread*(1-ease((1-tuck-.28f)/.53f)-tail);
                float stem=Math.min(1,a/(1-1/SIDE_ASPECT));
                along+=Math.copySign(1,v)*scale*tail*(4.5f*stem-7.5f*cap(v,true));
            }
            int top=2*i,bottom=top+2*(SEGMENTS+1);
            mesh[top]=mesh[bottom]=along;
            mesh[top+1]=bend-radius;
            mesh[bottom+1]=bend+radius;
        }
        for(int i=0;i<2*SEGMENTS;i++){
            float v=-(float)Math.cos(i*Math.PI/SEGMENTS);
            float cap=cap(v,vertical);
            float index=(v+1)*SEGMENTS/2;
            int k=Math.min(SEGMENTS-1,(int)index);
            int j=k*2,h=j+2*(SEGMENTS+1);
            float top=mesh[j]+(mesh[j+2]-mesh[j])*(index-k);
            float low=mesh[j+1]+(mesh[j+3]-mesh[j+1])*(index-k);
            float high=mesh[h+1]+(mesh[h+3]-mesh[h+1])*(index-k);
            float side=(i<SEGMENTS?-1:1)*(float)Math.sqrt(1-cap*cap);
            float y=(low+high+(high-low)*side)*.5f;
            if(i==0) shape.moveTo(top,y); else shape.lineTo(top,y);
        }
        shape.close();
    }
    private void glint(Canvas c,float x,float y,float radius,float opacity){
        if(opacity<=0) return;
        transform.setScale(radius,6);
        transform.postTranslate(x,y);
        spot.setLocalMatrix(transform);
        shade(spot);
        paint.setAlpha(byteValue(255*opacity));
        c.drawPath(shape,paint);
    }
    private final Matrix lightPosition=new Matrix();
    private float press,pullX,pullY;
    void flex(float amount){press=amount;}
    void touchLight(float x,float y) {
        pullX=x-.5f;pullY=y-.5f;
        lightPosition.setTranslate(94*(x-.5f),46*(y-.5f));
        contact.setLocalMatrix(lightPosition);
    }
    void sideLight(float x,float y){
        // 整个透明热区连续映到玻璃内，避免手指在边缘微移时光心被夹死。
        lightPosition.setTranslate(54*(SIDE_ASPECT-.16f)*(x-.5f),50*(y-.5f));
        contact.setLocalMatrix(lightPosition);
    }
    private final Shader edge=new LinearGradient(-25,-55,28,55,
            new int[]{0xffffffff,0x80dafbff,0x4e6fc8ff,0xf0e5ffff},null,CLAMP);
    float tiltX,tiltY;
    void tilt(float x,float y){ tiltX=x;tiltY=y; }
    private final Shader dome=new LinearGradient(0,-19,0,19,
            new int[]{0x91ffffff,0x27ffffff,0x07f4f6f8,0x12808a97,0x69f8fbff},
            new float[]{0,.19f,.54f,.84f,1},CLAMP);
    // API 31–32 与软件画布仅叠加透光面和两段弧光，保留下层正文的原始清晰度。
    private void dome(Canvas c,int slot,float x,float y,float cx,float cy,boolean pressed,float px,float py){
        if(optics!=null && c.isHardwareAccelerated()){
            optics.draw(c,slot,x,y,cx,cy,d(19),this,pressed?1:0,px/38,py/38,0,0,0);
            return;
        }
        c.save();c.translate(x,y);c.scale(density,density);
        fill(dark?0x33515760:0x48ffffff);c.drawCircle(0,0,19,paint);
        shade(dome);paint.setAlpha(pressed?230:158);
        c.drawCircle(0,0,19,paint);
        float drift=tiltX*48-tiltY*32;
        stroke(0xeaffffff,.82f);
        c.drawArc(-18.5f,-18.5f,18.5f,18.5f,193+drift,84,false,paint);
        stroke(dark?0xbce5ebf0:0xebffffff,.98f);
        c.drawArc(-18,-18,18,18,22+drift,66,false,paint);
        c.restore();
    }
    private static final float[] axis=new float[73];
    static {
        for(int i=0;i<axis.length;i++) axis[i]=-(float)Math.cos(i*Math.PI/72);
    }
    private final Path sea=new Path();
    private final Shader silver=new LinearGradient(-54,0,54,0,
            new int[]{0x00ffffff,0xbff8faff,0xffffffff,0xd6fcfdff,0x00ffffff},null,CLAMP);
    private void strand(Canvas c,Path path,Shader color,float width,float alpha){
        line(color,width);
        paint.setAlpha(byteValue(255*alpha));
        c.drawPath(path,paint);
    }
    // 屏幕重力向下。先把裁切固定在玻璃内壁，再还原竖键的旋转，液面始终横向。
    private void tide(Canvas c,Motion motion,boolean vertical,boolean reduced){
        c.save();
        c.scale(.967f,.924f);
        c.clipPath(shape);
        if(vertical) c.rotate(-90);
        c.scale(vertical?.5f:1,vertical?SIDE_ASPECT:1);
        float p=reduced?.37f:motion.center, aft=reduced?.37f:motion.echo,tip=reduced?.37f:motion.tip;
        float thin=vertical?.50f:1;
        float end=vertical?54+11*p:54+2.55f*tip+1.08f*p;
        sea.rewind();
        for(int i=0;i<=72;i++){
            float u=axis[i],x=end*u;
            float front=Motion.surface(u,p,aft,tip,vertical);
            float cap=Math.max(0,2*Math.abs(u)-1);
            float radius=vertical?27:27+1.75f*p+3.8f*p*soft(1.95f*u)+
                    2.48f*aft*soft((Math.abs(u)-.56f)*3.8f);
            float half=radius*(float)Math.sqrt(1-cap*cap);
            float y=front*half;
            if(i==0) sea.moveTo(x,y); else sea.lineTo(x,y);
        }
        // 只保留一条近乎无色的水线和紧贴的浅暗面。竖键纵向比例较大，按屏幕厚度补偿。
        float alpha=dark?.65f:.98f;
        c.translate(0,.96f*thin);
        stroke(dark?0x21050609:0x31343a40,1.34f*thin);
        c.drawPath(sea,paint);
        c.translate(0,-.96f*thin);
        strand(c,sea,silver,4*thin,.15f*alpha);
        strand(c,sea,silver,1.08f*thin,alpha);
        c.restore();
    }
    private void sideBody(Canvas c){
        if(!railFailed && Optics.supported(android.os.Build.VERSION.SDK_INT,c.isHardwareAccelerated())){
            try{
                if(rail==null) rail=new Optics.Rail();
                rail.draw(c,this,shape);
                return;
            }catch(IllegalArgumentException | UnsupportedOperationException error){
                railFailed=true;
                rail=null;
                android.util.Log.w("言漾","竖键着色器不可用，已切换清透模式");
            }
        }
        // 旧系统沿真实收展轮廓画局部弧光，热区其余位置透明。
        c.save();c.translate(2.4f,0);
        stroke(dark?0x17000000:0x14313b46,4.2f);
        c.drawPath(shape,paint);c.restore();
        fill(dark?0x65353a40:0x60ffffff);
        c.drawPath(shape,paint);
        shade(dome);paint.setAlpha(dark?82:119);
        c.drawPath(shape,paint);
        transform.setTranslate(tiltY*36,tiltX*22);
        silk.setLocalMatrix(transform);
        line(silk,3.6f);paint.setAlpha(82);c.drawPath(shape,paint);
        stroke(dark?0x9ddee3e9:0x89777e86,27/d(SIDE_RADIUS));
        c.drawPath(shape,paint);
        glint(c,-58+tiltX*48,24-tiltY*3,38,.93f);
        glint(c,58-tiltX*48,-24+tiltY*3,38,.84f);
    }
    void liquid(Canvas c,float x,float y,float r,boolean vertical,boolean pressed,
                Motion motion,boolean draining,Phone.Cue cue,long elapsedMs,boolean reduced){
        boolean active=motion!=null;
        speaking=active && !draining && cue==null && !reduced && motion.fade>0?motion:null;
        boolean good=cue==Phone.Cue.VERIFIED && elapsedMs>=0 && elapsedMs<940;
        boolean warning=cue==Phone.Cue.COPIED || cue==Phone.Cue.CHECK ||
                cue==Phone.Cue.FAILED || cue==Phone.Cue.NETWORK || cue==Phone.Cue.HELD;
        float p=active&&!reduced?motion.center:0, aft=active&&!reduced?motion.echo:0;
        float tip=active&&!reduced?motion.tip:0;
        boolean gpu=!vertical && optics!=null && c.isHardwareAccelerated();
        if(gpu) optics.draw(c,3,x,y,x,y,r,this,press,pullX,pullY,p,aft,tip);
        contour(p,aft,tip,vertical);
        c.save();
        c.translate(x,y);
        if(vertical) c.rotate(90);
        c.scale(r/27,r/27);
        if(!vertical && press!=0){
            c.translate(press*pullX*4,press*pullY*3);
            c.scale(1+.048f*press,1-.103f*press);
        }
        if(vertical){
            sideBody(c);
        }else if(!gpu){
            fill(dark?0x3155585f:0x49ffffff);
            c.drawPath(shape,paint);
            shade(dome);paint.setAlpha(dark?87:123);
            c.drawPath(shape,paint);
            glint(c,-28+tiltX*28,-26+tiltY*2,23,.94f);
            glint(c,25-tiltX*25,26-tiltY*1.6f,23,.83f);
        }
        if(vertical && tuck>0 && tuck<1){
            // 折光落在真实弯曲的内沿上，随接触线分开、消退，不另画波纹。
            float phase=returning?1-tuck:tuck+spread*(1-2*tuck);
            int step=Math.round(SEGMENTS*.43f*ease((phase-.14f)/.58f));
            float light=returning?pulse(phase)*spread:pulse(tuck);
            for(int side=-1;side<=1;side+=2){
                int i=SEGMENTS+side*step*2+(wall<0?2*(SEGMENTS+1):0);
                glint(c,mesh[i],mesh[i+1]+wall*3,27,.77f*light);
            }
        }
        if(active && !draining && cue==null) tide(c,motion,vertical,reduced);
        if(speaking!=null && (vertical?rail==null:!gpu))
            softMetal(c,shape,0,0,vertical?2.4f:1,vertical?-90:0);
        if(vertical && draining) glint(c,12,-21,53,.57f);
        if(pressed && !gpu){
            shade(contact);
            c.drawPath(shape,paint);
        }
        if(good){
            float amount=reduced?.69f:ease(elapsedMs/80f)*(1-ease((elapsedMs-320)/620f));
            float position=reduced?.62f:ease(elapsedMs/720f);
            transform.setRotate(24);
            transform.postTranslate((-56+117*position)*(vertical?SIDE_ASPECT*.5f:1),0);
            pearl.setLocalMatrix(transform);
            shade(pearl);
            paint.setAlpha(byteValue(amount*255));
            c.drawPath(shape,paint);
        } else if(warning){
            int tint=cue==Phone.Cue.COPIED?0xfffaad43:cue==Phone.Cue.CHECK||cue==Phone.Cue.HELD?0xff8ab5cf:dark?0xffea635a:0xffdc4522;
            stroke(alpha(tint,218),1.6f);
            c.drawPath(shape,paint);
            fill(alpha(tint,72));
            c.drawPath(shape,paint);
        }
        c.restore();
    }
    private final Path symbol=new Path();
    private final Shader bead=new RadialGradient(-8,-11,40,
            new int[]{0x87ffffff,0x189edefd,0x00bbe8ff,0x65c3edff},null,CLAMP);
    private final Shader beadShadow=new RadialGradient(0,3,34,
            new int[]{0,0,0x46405d85,0x00405d85},new float[]{0,.62f,.76f,1},CLAMP);
    private final Shader arc=new LinearGradient(-22,-10,22,7,
            new int[]{0x05ffffff,0xffffffff,0x18ffffff,0x04ffffff,0xa4ffffff,0x00ffffff},null,CLAMP);
    private final Shader selectedEdge=new SweepGradient(0,0,
            new int[]{0xff4290ff,0x927d6dff,0x205dbdff,0xff1bcdaa,0xff40ddfc,0x4485aeff,0xff4290ff},null);
    // 五枚功能图只在手指滑选时出现，统一的水珠透光面下留清晰的线形。
    void drop(Canvas c,float x,float y,int icon,float focus){
        float size=d(26+3*focus);
        c.save();
        c.translate(x,y);
        c.scale(size/26,size/26);
        shade(beadShadow);c.drawCircle(0,3,34,paint);
        fill(dark?0x7b0e2744:0x83eff8ff);
        c.drawCircle(0,0,25,paint);
        shade(bead);paint.setAlpha(dark?86:142);
        c.drawCircle(0,0,25,paint);
        line(edge,1.35f);c.drawCircle(0,0,24.7f,paint);
        line(arc,2.15f);c.drawArc(-23,-23,23,23,187,153,false,paint);
        line(arc,1.55f);c.drawArc(-22,-22,22,21,32,119,false,paint);
        if(focus>0){
            line(selectedEdge,3.6f);paint.setAlpha((int)(67*focus));c.drawCircle(0,0,23.6f,paint);
            line(selectedEdge,1.8f);paint.setAlpha((int)(255*focus));c.drawCircle(0,0,24.2f,paint);
        }
        int color=focus>.5f?(dark?0xffffffff:0xff003e87):ink();
        stroke(color,1.95f+.31f*focus);
        symbol.rewind();
        switch(icon){
            case 0:
                symbol.moveTo(-12,0);symbol.lineTo(-5,-8);symbol.lineTo(11,-8);
                symbol.lineTo(11,8);symbol.lineTo(-5,8);symbol.close();
                c.drawLine(0,-3,6,3,paint);c.drawLine(6,-3,0,3,paint);
                break;
            case 1:
                c.drawRoundRect(-4,-10,10,5,3,3,paint);
                symbol.moveTo(-8,-5);symbol.quadTo(-10,-5,-10,-2);
                symbol.lineTo(-10,7);symbol.quadTo(-10,10,-7,10);symbol.lineTo(2,10);symbol.quadTo(4,10,4,8);
                break;
            case 2:
                c.drawRoundRect(-4,-11,4,-6,2,2,paint);
                symbol.moveTo(-4,-9);symbol.lineTo(-9,-9);symbol.lineTo(-9,10);symbol.lineTo(9,10);
                symbol.lineTo(9,-9);symbol.lineTo(4,-9);
                c.drawLine(-4,-1,4,-1,paint);c.drawLine(-4,4,2,4,paint);
                break;
            case 3:
                symbol.moveTo(-10,10);symbol.lineTo(-8,3);symbol.lineTo(5,-10);
                symbol.quadTo(7,-12,10,-8);symbol.lineTo(11,-6);symbol.lineTo(-3,8);symbol.close();
                c.drawLine(2,-7,8,-2,paint);
                break;
            default:
                fill(color);
                for(int i=0;i<2;i++){
                    float u=i==0?-2:8,v=i==0?2:-8,r=i==0?11:4;
                    symbol.moveTo(u-r,v);symbol.quadTo(u,v-1,u,v-r);
                    symbol.quadTo(u,v-1,u+r,v);symbol.quadTo(u,v+1,u,v+r);
                    symbol.quadTo(u,v+1,u-r,v);
                }
        }
        c.drawPath(symbol,paint);
        c.restore();
    }
    enum Signal {
        OFF("未连接",0xff537db2), LINKING("正在连接",0xffffac26),
        LOCAL("同网已连",0xff00d598), REMOTE("跨网已连",0xff00beff), ERROR("连接异常",0xffff492d);
        final String label;
        final int color;
        final Shader core,scatter,ring;
        Signal(String label,int tint){
            this.label=label;color=tint;
            core=new RadialGradient(-.8f,-1.15f,4.9f,
                    new int[]{0xffffffff,mix(tint,Color.WHITE,68),tint,mix(tint,0xff143269,52)},
                    new float[]{0,.24f,.61f,1},CLAMP);
            scatter=new RadialGradient(0,0,14,new int[]{alpha(tint,164),alpha(tint,71),alpha(tint,0)},
                    new float[]{0,.38f,1},CLAMP);
            ring=new SweepGradient(0,0,new int[]{alpha(tint,124),alpha(tint,36),alpha(tint,194),
                    alpha(tint,74),alpha(tint,27),alpha(tint,160),alpha(tint,124)},null);
        }
    }
    private void comet(Canvas c,long age){
        float head=360*(age%1100)/1100f;
        for(int i=8;i>=1;i--){
            stroke(i==1?0xfffff7c9:alpha(0xffffa015,126-10*i),i==1?1.85f:1.45f);
            c.drawArc(-16,-16,16,16,head-13.5f*i,13.5f*i,false,paint);
        }
    }
    private final Shader sapphire=new LinearGradient(0,-3.7f,0,3.7f,
            new int[]{0xff203b65,0xff476f9d,0xffb5dffa},null,CLAMP);
    void status(Canvas c,float x,float y,Signal signal,long age,float energy,
                boolean pressed,float px,float py){
        dome(c,0,x,y,x,y,pressed,px,py);
        c.save();c.translate(x,y);c.scale(density,density);
        boolean error=signal==Signal.ERROR,linking=signal==Signal.LINKING;
        float ripple=age>=0 && age<600 && !linking && !error?age/600f:1;
        float beat=error && age>=0 && age<840?pulse((age%420)/385f):0;
        if(signal==Signal.OFF){
            fill(0xafffffff);c.drawCircle(0,.6f,4,paint);
            shade(sapphire);c.drawCircle(0,0,3.65f,paint);
            stroke(0x6a142f56,.65f);c.drawArc(-3.5f,-3.5f,3.5f,3.5f,190,158,false,paint);
        }else{
            line(signal.ring,1.42f);
            paint.setAlpha(byteValue(191+60*beat+30*energy));
            c.drawCircle(0,0,16,paint);
            if(linking && age>=0) comet(c,age);
            if(ripple<1){
                stroke(alpha(signal.color,byteValue(188*(1-ripple))),1.15f);
                c.drawCircle(0,0,4+12*ease(ripple),paint);
            }
            c.save();
            float scale=1+.29f*beat+.13f*energy+.16f*pulse(ripple);
            c.scale(scale,scale);
            shade(signal.scatter);paint.setAlpha(byteValue(185+70*beat+42*energy));
            c.drawCircle(0,0,14,paint);
            c.restore();
            gem(c,signal,3.55f+.18f*energy+.18f*beat);
        }
        c.restore();
    }
    private void gem(Canvas c,Signal signal,float radius){
        shade(signal.core);
        c.drawCircle(0,0,radius,paint);
    }
    void standby(Canvas c,float x,float y,float amount){
        c.save();c.translate(x,y);
        float scale=d(1-.58f*amount);
        c.scale(scale,scale);
        Signal amber=Signal.LINKING;
        c.save();c.scale(.61f,.61f);
        shade(amber.scatter);paint.setAlpha(122);c.drawCircle(0,0,14,paint);
        c.restore();
        fill(0x7d593a17);c.drawCircle(0,.22f,4.15f,paint);
        gem(c,amber,3.72f);
        stroke(0xdffffbf1,.53f);
        c.drawArc(-3.96f,-3.96f,3.96f,3.96f,191+38*tiltX-24*tiltY,89,false,paint);
        c.restore();
    }
    void arrow(Canvas c,float x,float y,float cx,float cy,boolean up,boolean pressed){
        dome(c,2,x,y,cx,cy,pressed,0,0);
        c.save();c.translate(x,y);c.scale(density,density);
        // 直接画对称的圆头线段，不随系统字体或字形基线偏移。
        if(up) c.scale(1,-1);
        stroke(ink(),2.05f);
        c.drawLine(0,-8,0,7.5f,paint);
        c.drawLine(-6.8f,1.2f,0,8,paint);
        c.drawLine(6.8f,1.2f,0,8,paint);
        c.restore();
    }
    void more(Canvas c,float x,float y,boolean pressed,float px,float py){
        dome(c,1,x,y,x,y,pressed,px,py);
        c.save();c.translate(x,y);c.scale(density,density);
        fill(ink());
        for(int i=-1;i<=1;i++) c.drawCircle(i*6.55f,0,1.85f,paint);
        c.restore();
    }
}
