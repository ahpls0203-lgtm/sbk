package local.sbk.mobile;

import android.graphics.*;

final class Glass {
    final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
    final RectF rect = new RectF();
    private static final Shader.TileMode CLAMP=Shader.TileMode.CLAMP;
    private final float density;
    private Bitmap water;
    private int width,height;
    private boolean night,blurred;
    private final Path shape=new Path();
    boolean dark;
    Glass(float density) { this.density = density; }
    float d(float units) { return units * density; }
    int ink() { return dark ? 0xffeaf4ff : 0xff102e53; }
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
    // 水面取自飞汐图标的上扬弧。按实际宽高只栅格化一次，大屏限制纹理开销。
    void mist(Canvas c,float w,float h,boolean blur) {
        if(w<1 || h<1) return;
        if(water==null || width!=w || height!=h || night!=dark || blurred!=blur){
            width=(int)w;
            height=(int)h;
            night=dark;
            blurred=blur;
            float scale=Math.min(1,(float)Math.sqrt(2800000f/(w*h)));
            int cols=Math.max(1,Math.round(w*scale)),rows=Math.max(1,Math.round(h*scale));
            if(water==null || water.getWidth()!=cols || water.getHeight()!=rows)
                water=Bitmap.createBitmap(cols,rows,Bitmap.Config.ARGB_8888);
            else water.eraseColor(Color.TRANSPARENT);
            Canvas layer=new Canvas(water);
            layer.scale(cols/w,rows/h);
            scene(layer,w,h,blur);
        }
        fill(Color.WHITE);
        rect.set(0,0,w,h);
        c.drawBitmap(water,null,rect,paint);
    }
    private Shader shield;
    private int shieldHeight,shieldEnd;
    // 正文只在深色水面上加护底。最亮白底经护底叠合后仍和正文保持足够反差。
    void protectText(Canvas c,int w,int h,int bottom){
        if(h<=0) return;
        int end=Math.max(Math.round(h*.72f),bottom+Math.round(d(6)));
        if(shield==null || h!=shieldHeight || end!=shieldEnd){
            shieldHeight=h;
            shieldEnd=end;
            float fade=end+h*.16f;
            shield=new LinearGradient(0,0,0,fade,
                    new int[]{0x00021933,0x00021933,0xaa021933,0xaa021933,0x00021933},
                    new float[]{0,h*.24f/fade,h*.42f/fade,end/fade,1},CLAMP);
        }
        shade(shield);
        c.drawRect(0,0,w,h,paint);
    }
    private void scene(Canvas c,float w,float h,boolean blur) {
        int opacity=blur?(dark?219:204):255;
        int[] bed=dark?new int[]{0xff0e223d,0xff071324,0xff040b17}:
                new int[]{0xfff4f8ff,0xffeaf1fc,0xffd7e3f9};
        for(int i=0;i<bed.length;i++) bed[i]=alpha(bed[i],opacity);
        shade(new LinearGradient(0,0,w,h,bed,new float[]{0,.48f,1},CLAMP));
        c.drawRect(0,0,w,h,paint);
        glow(c,.22f*w,.29f*h,Math.max(w*.74f,h*.42f),dark?0x5214375b:0x89ffffff);
        float span=Math.min(w,h*.72f),sea=h*.61f;
        glow(c,.86f*w,sea-.14f*span,.67f*span,dark?0x39377de4:0x7344cdff);
        glow(c,.08f*w,sea+.16f*span,.82f*span,dark?0x412468ce:0x706697ed);
        c.save();
        c.translate(0,sea);
        // 横向流线允许侧边伸出。高度始终相对短边，横屏和键盘态仍保持柔和。
        c.scale(w,span);
        Path curve=new Path(),sheet=new Path();
        Shader glints=new LinearGradient(0,0,1,0,
                new int[]{0x98b5eeff,0x29f3feff,0xfffaffff,0x6f7addff,0xe8f4ffff,0x3858ceff},
                new float[]{0,.18f,.38f,.55f,.79f,1},CLAMP);
        for(int i=0;i<3;i++){
            curve.rewind();
            if(i==0){
                curve.moveTo(-.1f,-.11f);
                curve.cubicTo(.25f,-.22f,.55f,.26f,1.1f,-.11f);
            } else if(i==1){
                curve.moveTo(-.1f,.045f);
                curve.cubicTo(.47f,.30f,.55f,-.24f,1.10f,-.12f);
            } else {
                curve.moveTo(-.1f,.17f);
                curve.cubicTo(.42f,-.16f,.56f,.29f,1.1f,.05f);
            }
            boolean crest=i==1;
            sheet.set(curve);
            sheet.lineTo(1.1f,1.5f);sheet.lineTo(-.1f,1.5f);sheet.close();
            int color=dark?(crest?0x8c278bdf:0x512667b3):(crest?0x996fc5ff:0x585798f5);
            shade(new LinearGradient(0,-.10f,0,.49f,new int[]{color,alpha(color,crest?59:22),alpha(color,0)},
                    new float[]{0,.39f,1},CLAMP));
            c.drawPath(sheet,paint);
            c.save();
            c.clipPath(sheet);
            glow(c,crest?.82f:.17f,-.05f,.33f,dark?(crest?0x8528dbff:0x3426bfe2):(crest?0xb3ffffff:0x89eaffff));
            c.restore();
            // 浅水折射的暗部与高光共用一条曲线，细线在两侧分别汇拢。
            int steps=crest?11:5;
            for(int k=steps;k>=0;k--){
                c.save();
                float t=k/(float)steps;
                c.translate(0,.10f*t*t);
                c.scale(1,1-(crest?.80f:.42f)*t);
                line(glints,k==0?(crest?.0034f:.0016f):.0014f);
                paint.setAlpha(k==0?(crest?239:139):Math.round((1-.83f*t)*(crest?139:80)));
                c.drawPath(curve,paint);
                c.restore();
            }
        }
        c.restore();
        glow(c,.50f*w,.82f*h,.53f*span,dark?0x432655b4:0x94f4fdff);
    }
    private void glow(Canvas c,float x,float y,float r,int color) {
        shade(new RadialGradient(x,y,r,color,alpha(color,0),CLAMP));
        c.drawCircle(x,y,r,paint);
    }

    // 镜片所有渐变均用局部坐标；按压位移、悬浮和横竖屏只变换画布。
    private final Shader shadeUnder=new RadialGradient(0,14,83,new int[]{0x882659ca,0x66235fc9,0x002659ca},
            new float[]{0,.47f,1},CLAMP);
    private final Shader blue=new LinearGradient(-21,-59,24,63,
            new int[]{0xff9aebff,0xff2bafff,0xff1174e7,0xff0953ce,0xff30bcfc},
            new float[]{0,.22f,.52f,.78f,1},CLAMP);
    private final Shader seaGlass=new LinearGradient(-37,-53,30,60,
            new int[]{0xea9ebfe1,0xf05389bc,0xf02d5b94,0xf51c437b,0xe64a9dce},
            new float[]{0,.28f,.55f,.79f,1},CLAMP);
    private final Shader moon=new RadialGradient(43,-32,61,0xb575f8fa,0x004999d9,CLAMP);
    private final Shader tide=new LinearGradient(0,18,9,57,
            new int[]{0x7238689b,0xbf2b78bc,0xbe7eeafa},null,CLAMP);
    private final Shader edge=new LinearGradient(-25,-55,28,55,
            new int[]{0xffffffff,0x80dafbff,0x4e6fc8ff,0xf0e5ffff},null,CLAMP);
    private final Shader sheen=new LinearGradient(0,-55,6,-9,0xaaeeffff,0x00ecffff,CLAMP);
    private final Shader caustic=new RadialGradient(13,60,53,0xca68ffff,0x0034e0ff,CLAMP);
    private final Shader bevel=new RadialGradient(0,0,60,
            new int[]{0x00275fd0,0x18115ab3,0x65edffff,0x240c73cc},new float[]{.74f,.91f,.98f,1},CLAMP);
    private final Shader frost=new LinearGradient(-28,-56,33,58,0xafffffff,0x294b99f7,CLAMP);
    void glass(Canvas c,float x,float y,float r) {
        c.save();
        c.translate(x,y);
        c.scale(r/60,r/60);
        fill(dark?0xc017395d:0xcdf6faff);
        c.drawCircle(0,0,59,paint);
        shade(frost);
        paint.setAlpha(dark?56:101);
        c.drawCircle(0,0,59,paint);
        line(edge,2.2f);
        paint.setAlpha(dark?95:236);
        c.drawCircle(0,0,58,paint);
        c.restore();
    }
    void lens(Canvas c,float x,float y,float r) {
        c.save();
        c.translate(x,y);
        c.scale(r/60,r/60);
        shade(shadeUnder);
        c.drawCircle(0,14,83,paint);
        fill(dark?0x7a59bcff:0xd9f6ffff);
        c.drawCircle(0,0,60,paint);
        shade(seaGlass);
        c.drawCircle(0,0,57.8f,paint);
        c.save();
        shape.rewind();
        shape.addCircle(0,0,57.8f,Path.Direction.CW);
        c.clipPath(shape);
        shade(moon);
        c.drawCircle(35,5,51,paint);
        shape.rewind();
        shape.moveTo(-60,26);
        shape.cubicTo(-11,56,23,12,60,16);
        shape.lineTo(60,60);shape.lineTo(-60,60);shape.close();
        shade(tide);
        c.drawPath(shape,paint);
        shade(caustic);
        paint.setAlpha(152);
        c.drawPath(shape,paint);
        stroke(0x80b2faff,1.15f);
        c.drawPath(shape,paint);
        shade(sheen);
        rect.set(-53,-55,48,0);
        c.drawOval(rect,paint);
        c.restore();
        shade(bevel); c.drawCircle(0,0,59,paint);
        line(edge,1.65f);
        c.drawCircle(0,0,59.1f,paint);
        stroke(0xbeffffff,1.65f);
        c.drawArc(-54,-54,54,54,209,74,false,paint);
        stroke(0x8accffff,1.25f);
        c.drawArc(-54,-54,54,54,39,56,false,paint);
        c.restore();
    }
    // 飞汐左侧玻璃的偏心光面和下部上扬水线，按小尺寸话筒的对比重新分配亮度。
    private final Shader capsule=new LinearGradient(-10,-26,9,11,
            new int[]{0xfff4ffff,0xff89c8fc,0xff3664ae,0xff114283},null,CLAMP);
    private final Shader inset=new LinearGradient(8,-24,4,5,
            new int[]{0xffbbfff8,0xff63d5fb,0xff4984d4,0xff3570c3},null,CLAMP);
    private final Shader surface=new LinearGradient(0,-2,1,11,
            new int[]{0xff174eaa,0xff1088e6,0xff6fedff,0xffd9ffff},null,CLAMP);
    private final Shader glint=new LinearGradient(-9,2,10,-1,0xa8eaffff,Color.WHITE,CLAMP);
    private final Shader body=new LinearGradient(-22,-57,21,24,
            new int[]{0xe7859ec0,0xf0456795,0xf421406d,0xff122a50},new float[]{0,.30f,.68f,1},CLAMP);
    private final Shader innerLight=new LinearGradient(20,-54,12,16,
            new int[]{0xf987f6ef,0xdf51bcd8,0xe24f7fbd,0xdd6889b7},new float[]{0,.28f,.63f,1},CLAMP);
    private final Shader waterline=new LinearGradient(3,0,-1,29,
            new int[]{0xff183c74,0xff285da5,0xff41bff5,0xffc5faff},new float[]{0,.34f,.81f,1},CLAMP);
    // 首页直接用飞汐的竖向玻璃作为拾音头，托架与短柄在镜片之外。
    void microphone(Canvas c,float x,float y,float r,boolean pressed) {
        c.save();
        c.translate(x,y);
        c.scale(r/60,r/60);
        c.save();
        c.translate(0,-12);
        c.scale(.61f,.85f);
        shade(shadeUnder);
        paint.setAlpha(135);
        c.drawCircle(0,14,83,paint);
        c.restore();
        rect.set(-27,-58,27,29);
        shade(body);
        c.drawRoundRect(rect,27,27,paint);
        c.save();
        shape.rewind();
        shape.addRoundRect(rect,27,27,Path.Direction.CW);
        c.clipPath(shape);
        shade(innerLight);
        c.drawCircle(21,-14,39,paint);
        shade(sheen);
        c.drawOval(-28,-63,31,-32,paint);
        shape.rewind();
        shape.moveTo(-31,6);
        shape.cubicTo(-19,9,-8,9,2,5);
        shape.cubicTo(13,.6f,18,-1,31,0);
        shape.lineTo(31,32);shape.lineTo(-31,32);shape.close();
        shade(waterline);
        c.drawPath(shape,paint);
        stroke(0x4e59f0ff,4.8f);
        c.drawPath(shape,paint);
        line(glint,1.55f);
        c.drawPath(shape,paint);
        stroke(0xa8f4ffff,1.3f);
        c.drawArc(-24,-55,24,-7,201,75,false,paint);
        c.restore();
        // 只提亮拾音头，不位移、不缩放，也不触发额外动画。
        if(pressed){
            fill(0x38cbfaff);
            c.drawRoundRect(rect,27,27,paint);
        }
        line(edge,pressed?2.1f:1.45f);
        c.drawRoundRect(rect,27,27,paint);
        stroke(dark?0xffabe3ff:0xff345781,4.8f);
        shape.rewind();
        shape.moveTo(-36,-5);shape.lineTo(-36,3);
        shape.cubicTo(-36,22.88f,-19.88f,39,0,39);
        shape.cubicTo(19.88f,39,36,22.88f,36,3);
        shape.lineTo(36,-5);
        c.drawPath(shape,paint);
        c.drawLine(0,39,0,56,paint);
        c.restore();
    }
    void mic(Canvas c,float x,float y,float r) {
        boolean small=r<d(43);
        c.save();
        c.translate(x,y);
        c.scale(r/60,r/60);
        rect.set(-10.5f,-29,10.5f,10.5f);
        shade(capsule);
        c.drawRoundRect(rect,10.5f,10.5f,paint);
        c.save();
        shape.rewind();
        shape.addRoundRect(rect,10.5f,10.5f,Path.Direction.CW);
        c.clipPath(shape);
        shade(inset);
        c.drawCircle(8,-8.5f,15.5f,paint);
        if(!small){
            stroke(0xb1ffffff,1.2f);
            c.drawArc(-8.6f,-26.8f,8.6f,-9.6f,198,75,false,paint);
        }
        shape.rewind();
        shape.moveTo(-12,1.9f);
        shape.cubicTo(-6,3.3f,-2,2.1f,1,1);
        shape.cubicTo(5,-.8f,7,-2.3f,12,-1.1f);
        shape.lineTo(12,12);shape.lineTo(-12,12);shape.close();
        shade(surface);
        c.drawPath(shape,paint);
        if(!small){
            stroke(0x889effff,3.6f);
            c.drawPath(shape,paint);
        }
        line(glint,small?2.6f:1.5f);
        c.drawPath(shape,paint);
        c.restore();
        stroke(Color.WHITE,small?2.9f:1.95f);
        c.drawRoundRect(rect,10.5f,10.5f,paint);
        stroke(Color.WHITE,small?4.6f:3.6f);
        shape.rewind();
        shape.moveTo(-17.8f,-3.4f);
        shape.lineTo(-17.8f,.5f);
        shape.cubicTo(-17.8f,23.5f,17.8f,23.5f,17.8f,.5f);
        shape.lineTo(17.8f,-3.4f);
        c.drawPath(shape,paint);
        c.drawLine(0,18,0,25.5f,paint);
        c.drawLine(-7,25.5f,7,25.5f,paint);
        c.restore();
    }
    void waveform(Canvas c,float x,float y,float rx,float ry,float[] levels) {
        c.save();
        c.translate(x,y);
        c.save();
        c.scale(rx/60,ry/60);
        shade(shadeUnder);
        c.drawCircle(0,14,83,paint);
        c.restore();
        c.scale(ry/60,ry/60);
        float end=rx/ry*60;
        rect.set(-end,-60,end,60);
        shade(blue);
        c.drawRoundRect(rect,60,60,paint);
        line(edge,2.4f);
        c.drawRoundRect(rect,60,60,paint);
        for(int i=0;i<levels.length;i++){
            float px=(i-6)*(end-39)/6f;
            // 仅对真实振幅施加空间权重，保留传到两侧的短峰，静音时各柱均收成点。
            float dist=Math.abs(i-6)/6f;
            float gain=1-.56f*dist*dist*(3-2*dist);
            float half=.15f+levels[i]*32*gain;
            stroke(i%2==0?0xfff8feff:0xffcbf9ff,5.4f);
            c.drawLine(px,-half,px,half,paint);
        }
        c.restore();
    }
    void receipt(Canvas c,float x,float y,float r,Phone.Cue cue) {
        float q=r/60f;
        stroke(Color.WHITE,3.4f*q);
        if(cue==Phone.Cue.COPIED){
            c.drawRoundRect(x-7*q,y-18*q,x+15*q,y+9*q,4*q,4*q,paint);
            c.drawLine(x-15*q,y-8*q,x-15*q,y+17*q,paint);
            c.drawLine(x-15*q,y+17*q,x+6*q,y+17*q,paint);
        } else {
            c.drawCircle(x,y,17*q,paint);
            c.drawLine(x,y-8*q,x,y+2*q,paint);
            c.drawPoint(x,y+9*q,paint);
        }
    }
    void status(Canvas c,float x,float y,Link.Status status) {
        glass(c,x,y,d(19));
        if(status==Link.Status.UNPAIRED){
            stroke(subtle(),d(1.9f));
            c.drawCircle(x,y,d(6.6f),paint);
            return;
        }
        int color=status==Link.Status.READY?0xff008361:status==Link.Status.CONNECTING?0xffa56107:0xffc74550;
        fill(color);
        c.drawCircle(x,y,d(8.6f),paint);
        stroke(Color.WHITE,d(1.9f));
        if(status==Link.Status.READY) {
            c.drawLine(x-d(3.5f),y,x-d(.7f),y+d(2.5f),paint);
            c.drawLine(x-d(.7f),y+d(2.5f),x+d(3.6f),y-d(2.6f),paint);
        } else if(status==Link.Status.CONNECTING) {
            c.drawArc(x-d(3.6f),y-d(3.6f),x+d(3.6f),y+d(3.6f),-76,255,false,paint);
        }
        else c.drawLine(x-d(3.2f),y,x+d(3.2f),y,paint);
    }
    void more(Canvas c,float x,float y) {
        glass(c,x,y,d(19));
        fill(ink());
        for(int i=-1;i<=1;i++) c.drawCircle(x+i*d(6.9f),y,d(1.95f),paint);
    }
}
