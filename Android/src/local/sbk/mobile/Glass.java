package local.sbk.mobile;

import android.graphics.*;

final class Glass {
    final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
    final RectF rect = new RectF();
    private static final Shader.TileMode CLAMP=Shader.TileMode.CLAMP;
    private final float density;
    private Bitmap backing;
    private int width,height;
    private boolean night,blurred;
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
    // 仅这一张自绘底色能进入折射采样。原生模糊在窗口后方，由系统负责合成。
    void mist(Canvas c,float w,float h,boolean blur) {
        if(w<1 || h<1) return;
        if(backing==null || width!=w || height!=h || night!=dark || blurred!=blur){
            width=(int)w;
            height=(int)h;
            night=dark;
            blurred=blur;
            float scale=Math.min(1,(float)Math.sqrt(2800000f/(w*h)));
            int cols=Math.max(1,Math.round(w*scale)),rows=Math.max(1,Math.round(h*scale));
            if(backing==null || backing.getWidth()!=cols || backing.getHeight()!=rows)
                backing=Bitmap.createBitmap(cols,rows,Bitmap.Config.ARGB_8888);
            else backing.eraseColor(Color.TRANSPARENT);
            Canvas layer=new Canvas(backing);
            layer.scale(cols/w,rows/h);
            scene(layer,w,h,blur);
            lens=null;
        }
        fill(Color.WHITE);
        rect.set(0,0,w,h);
        c.drawBitmap(backing,null,rect,paint);
    }
    private void scene(Canvas c,float w,float h,boolean blur) {
        int opacity=blur?(dark?213:199):255;
        int[] bed=dark?new int[]{0xff0e223d,0xff071324,0xff040b17}:
                new int[]{0xfff4f8ff,0xffeaf1fc,0xffd7e3f9};
        for(int i=0;i<bed.length;i++) bed[i]=alpha(bed[i],opacity);
        shade(new LinearGradient(0,0,w,h,bed,new float[]{0,.48f,1},CLAMP));
        c.drawRect(0,0,w,h,paint);
    }

    private BitmapShader lens;
    private float lx,ly,lr;
    private static int mix(int a,int b,int weight){
        int rb=0x00ff00ff,other=256-weight;
        return ((((a&rb)*other+(b&rb)*weight)>>>8)&rb) |
                (((((a>>>8)&rb)*other+((b>>>8)&rb)*weight))&0xff00ff00);
    }
    // 取胶囊下方的小块底图。沿中轴线段的法线偏移，中心轻微放大，侧缘快速回折。
    // 变形在几何或底色变化时生成一次，按压与实时声波只重绘前景。
    private BitmapShader refract(Bitmap source,float x,float y,float r) {
        float sx=source.getWidth()/(float)width,sy=source.getHeight()/(float)height;
        int left=Math.max(0,(int)((x-2*r)*sx)-1),top=Math.max(0,(int)((y-r)*sy)-1);
        int w=Math.min(source.getWidth(),(int)Math.ceil((x+2*r)*sx)+1)-left;
        int h=Math.min(source.getHeight(),(int)Math.ceil((y+r)*sy)+1)-top;
        int rows=Math.min(256,Math.max(2,Math.round(2*r))),cols=rows*2;
        int[] src=new int[w*h],out=new int[rows*cols];
        source.getPixels(src,0,w,left,top,w,h);
        for(int j=0;j<rows;j++){
            float v=(2*j+1)/(float)rows-1;
            for(int i=0;i<cols;i++){
                float u=(2*i+1)/(float)rows-2;
                float dx=u-Math.max(-1,Math.min(1,u));
                float q=Math.min(1,dx*dx+v*v);
                float bend=.69f*q*q*q*q;
                float fx=(x+r*(.97f*u-dx*bend))*sx-left-.5f;
                float fy=(y+r*v*(.97f-bend))*sy-top-.5f;
                fx=Math.max(0,Math.min(w-1,fx));
                fy=Math.max(0,Math.min(h-1,fy));
                int ix=(int)fx,iy=(int)fy,a=iy*w+ix,b=a+(ix+1<w?1:0),row=iy+1<h?w:0;
                int wx=(int)((fx-ix)*256),wy=(int)((fy-iy)*256);
                out[j*cols+i]=mix(mix(src[a],src[b],wx),mix(src[a+row],src[b+row],wx),wy);
            }
        }
        BitmapShader shader=new BitmapShader(Bitmap.createBitmap(out,cols,rows,Bitmap.Config.ARGB_8888),CLAMP,CLAMP);
        Matrix transform=new Matrix();
        transform.setScale(108f/cols,54f/rows);
        transform.postTranslate(-54,-27);
        shader.setLocalMatrix(transform);
        return shader;
    }
    private final Paint shadow=new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Shader ice=new LinearGradient(0,-27,0,27,
            new int[]{0xbfffffff,0x5c7da5cb,0x172f669e,0x1f8ecbfa,0x56688caf,0x9df5fdff,0x946184a9},
            new float[]{0,.085f,.26f,.69f,.866f,.963f,1},CLAMP);
    private final Shader deep=new LinearGradient(0,-27,0,27,
            new int[]{0x8acfe8ff,0x465688b4,0x1b598bc7,0x174974a8,0x45588aba,0x926fa2c9,0x25182738},
            new float[]{0,.085f,.26f,.69f,.866f,.963f,1},CLAMP);
    private final Shader facets=new LinearGradient(-36,-26,34,29,
            new int[]{0xf5ffffff,0x28a3dcff,0x70365f86,0x169adfff,0xe8f4ffff},
            new float[]{0,.32f,.57f,.76f,1},CLAMP);
    private final Shader catchLight=new RadialGradient(-36,-31,41,0xd9ffffff,0x00fbffff,CLAMP);
    private final Shader lowerFold=new RadialGradient(29,38,35,0xb77dd6ff,0x0056a2e1,CLAMP);
    private final Shader contact=new RadialGradient(0,0,56,
            new int[]{0xd9ffffff,0x697ad4ff,0x002474b6},null,CLAMP);
    private final Matrix lightPosition=new Matrix();
    void touchLight(float x,float y) {
        lightPosition.setTranslate(94*(x-.5f),46*(y-.5f));
        contact.setLocalMatrix(lightPosition);
    }
    private final Shader edge=new LinearGradient(-25,-55,28,55,
            new int[]{0xffffffff,0x80dafbff,0x4e6fc8ff,0xf0e5ffff},null,CLAMP);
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
    void pill(Canvas c,float x,float y,float r,boolean pressed,boolean active) {
        c.save();
        c.translate(x,y);
        c.scale(r/27,r/27);
        rect.set(-54,-27,54,27);
        if(backing!=null){
            if(lens==null || lx!=x || ly!=y || lr!=r){
                lx=x;ly=y;lr=r;
                lens=refract(backing,x,y,r);
                shadow.setColor(dark?0x99050d1e:0x55527498);
                shadow.setShadowLayer(9,0,4,dark?0x99000714:0x8240648c);
            }
            c.drawRoundRect(rect,27,27,shadow);
            // 替换这一小块的底色，保留底图的透明度，避免把系统磨砂叠成实心。
            shade(lens);
            paint.setBlendMode(BlendMode.SRC);
            c.drawRoundRect(rect,27,27,paint);
            paint.setBlendMode(null);
        } else {
            // 悬浮小键没有应用内底纹，只用自身的透色，不取窗后图像。
            fill(dark?0xd82a486a:0xcfbed9f3);
            c.drawRoundRect(rect,27,27,paint);
        }
        shade(dark?deep:ice);
        c.drawRoundRect(rect,27,27,paint);
        shade(catchLight);
        paint.setAlpha(dark?88:158);
        c.drawRoundRect(rect,27,27,paint);
        shade(lowerFold);
        c.drawRoundRect(rect,27,27,paint);
        if(active && dark){
            fill(0x22072040);
            c.drawRoundRect(rect,27,27,paint);
        }
        if(pressed){
            fill(dark?0x181e8ad7:0x19345f8a);
            c.drawRoundRect(rect,27,27,paint);
            shade(contact);
            c.drawRoundRect(rect,27,27,paint);
        }
        line(facets,1.15f);
        rect.inset(.58f,.58f);
        c.drawRoundRect(rect,26.42f,26.42f,paint);
        c.restore();
    }
    void waveform(Canvas c,float x,float y,float r,float[] levels) {
        c.save();
        c.translate(x,y);
        c.scale(r/60,r/60);
        for(int i=0;i<levels.length;i++){
            float px=(i-6)*12.5f;
            // 只有真实振幅经过空间加权。静音时各柱收成点。
            float dist=Math.abs(i-6)/6f;
            float gain=1-.56f*dist*dist*(3-2*dist);
            float half=.15f+levels[i]*32*gain;
            int color=dark?(i%2==0?0xfff8feff:0xffdbfbff):(i%2==0?0xff0b3159:0xff18476e);
            stroke(color,5.4f);
            c.drawLine(px,-half,px,half,paint);
        }
        c.restore();
    }
    void receipt(Canvas c,float x,float y,float r,Phone.Cue cue) {
        float q=r/42f;
        stroke(dark?Color.WHITE:0xff0b3159,3.4f*q);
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
