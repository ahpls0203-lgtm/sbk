package local.sbk.mobile;

import android.graphics.*;

final class Glass {
    // 悬浮玻璃用独立长短轴，绘制和离屏读回取同一套尺寸（dp）。
    static final float SIDE_RADIUS=10.5f, SIDE_HALF_HEIGHT=38;
    private static final float SIDE_ASPECT=SIDE_HALF_HEIGHT/SIDE_RADIUS;
    private static float cap(float v,boolean vertical){
        return Math.max(0,vertical?1-(1-Math.abs(v))*SIDE_ASPECT:2*Math.abs(v)-1);
    }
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
    private final Path shape=new Path();
    private static final int SEGMENTS=72;
    private final float[] mesh=new float[(SEGMENTS+1)*4];
    private final Matrix transform=new Matrix();
    private Bitmap skin;
    private boolean skinNight,skinSide;
    private final Shader pearl=new LinearGradient(-20,0,20,0,
            new int[]{0x00fffbeb,0x43ffefdd,0xdcfffffc,0x4dfff9ee,0x00fffdf3},
            new float[]{0,.3f,.5f,.7f,1},CLAMP);
    private final Shader flow=new SweepGradient(0,0,
            new int[]{0xffaceeff,0xffeeccff,0xffffe1c3,0xffaffff0,0xffa6ceff,0xffaceeff},null);
    // 把着色器极角换成胶囊弧长，与 Mac 一样从左上切点顺时针分配七段颜色。
    private static final float[] perimeter=new float[160];
    static {
        double pi=Math.PI;
        for(int i=0;i<perimeter.length;i++){
            double angle=2*pi*i/perimeter.length,dx=Math.cos(angle),dy=Math.sin(angle);
            double s;
            if(Math.abs(dx)<=Math.abs(dy)){
                double x=dx/Math.abs(dy);
                s=dy<0?1+x:3+pi-x;
            } else if(dx>0) s=2+pi/2+2*(angle>pi?angle-2*pi:angle);
            else s=4+1.5*pi+2*(angle-pi);
            perimeter[i]=(float)(s/(4+2*pi));
        }
    }
    private final int[] rimColors=new int[perimeter.length+1];
    private static int channel(float hue,float saturation,float value){
        float pigment=Math.min(1,Math.max(0,Math.abs(hue%6-3)-1));
        return byteValue(255*value*(1-(1-pigment)*saturation));
    }
    private void spectrum(Canvas c,Motion motion,boolean vertical){
        float phase=motion.phase(),energy=motion.energy;
        for(int i=0;i<perimeter.length;i++){
            float u=perimeter[i],behind=phase-u;
            behind-=Math.round(behind);
            float tail=Math.max(0,1-Math.abs(behind)/(behind<0?.055f:.36f));
            float head=ease((.038f-Math.abs(behind))/.029f)*energy;
            float band=(u+1.63f-phase)%1*7;
            int segment=(int)band;
            float hue=(segment+ease((band-segment-.24f)/.52f))*6/7;
            float saturation=Math.min(1,energy*1.3f)*(dark?.75f:.94f)*(1-head);
            float value=dark?1:.84f+head*.16f;
            float fade=1.25f*(.23f+.39f*energy+.13f*tail*tail+(vertical?.04f:0));
            rimColors[i]=Color.argb(byteValue(255*fade),channel(hue,saturation,value),
                    channel(hue+4,saturation,value),channel(hue+2,saturation,value));
        }
        rimColors[perimeter.length]=rimColors[0];
        Shader edge=new SweepGradient(0,0,rimColors,null);
        if(vertical){
            transform.setScale(SIDE_ASPECT*.5f,1);
            edge.setLocalMatrix(transform);
        }
        // 微光与亮芯走同一条实时轮廓。亮芯最后合成，避开玻璃白高光的冲淡。
        line(edge,vertical?5.1f:3.2f);
        paint.setAlpha(vertical?56:37);
        c.drawPath(shape,paint);
        line(edge,vertical?2.05f:.92f);
        if(!vertical) paint.setAlpha(238);
        c.drawPath(shape,paint);
    }
    private final Shader spot=new RadialGradient(0,0,1,0xeaffffff,0x00faffff,CLAMP);
    private final Shader contact=new RadialGradient(0,0,39,
            new int[]{0xf5ffffff,0x6adbfbff,0x00dbfbff},null,CLAMP);
    private static float soft(float x){ return (float)Math.exp(-x*x); }
    private static float ease(float x){ x=Math.max(0,Math.min(1,x));return x*x*(3-2*x); }
    private static int byteValue(float x){ return Math.max(0,Math.min(255,Math.round(x))); }
    // 缓存透镜的光学表皮，中心透明。仅这一小块材质随轮廓拉伸，不取其他窗口像素。
    private Bitmap surface(boolean vertical){
        int n=144;
        int[] colors=new int[n*n*2];
        for(int j=0;j<n*2;j++){
            float v=(j+.5f)/n-1, cap=cap(v,vertical);
            for(int i=0;i<n;i++){
                float u=(2*i+1f)/n-1, rr=(float)Math.sqrt(u*u+cap*cap);
                if(rr>1) continue;
                float d=(1-rr)*13,nz=(float)Math.sqrt(1-rr*rr);
                float sky=soft((u+.37f-.23f*v)/.72f)*soft((v+.67f)/.42f);
                float foot=soft((v-.891f+.1f*u*u)/.064f)*soft((u-.24f)/.62f);
                float fold=.65f*soft((rr-.71f)/.19f)*(.41f+.54f*(float)Math.sin(v*3.6f+u*2+1));
                float shade=soft((rr-.84f)/.14f)*(.48f+.26f*soft((v+.51f)*2.7f));
                float prism=.34f*soft((d-1.86f)/1.08f)+.63f*fold;
                float body=.34f+.46f*(.55f-.23f*u-.18f*v)+.215f*nz-.19f*shade;
                float spec=.66f*soft((rr-.961f)/.035f)+.48f*soft((d-.29f)/.23f);
                float shine=Math.min(1,spec+.83f*foot+.25f*sky+
                        .46f*soft((u+.62f+.18f*(v+.53f))/.16f)*soft((v+.55f)/.42f)+
                        .95f*soft((u+.38f)/.38f)*soft((v+.9f-.09f*u*u)/.048f)+
                        .34f*soft((u-.78f+.1f*v*v)/.08f)*soft((v-.33f)/.45f));
                float a=.70f*ease((rr-.67f)/.32f)+.055f*fold+.095f*soft((d-1.86f)/1.08f);
                if(vertical){
                    // 只抬起玻璃肩部和侧壁。内折、亮唇都以实际圆弧为基准，中央仍透底。
                    float shoulder=soft((Math.abs(v)-.735f)/.19f);
                    float gleam=.5f+.5f*(float)Math.sin(5*v+u*2);
                    float inside=soft((rr-.795f)/.084f);
                    body-=.27f*inside*(.9f-.36f*gleam);
                    a+=.30f*inside+.09f*shoulder*ease((rr-.59f)/.25f);
                    shine=Math.min(1,shine+(.2f+.39f*shoulder+.22f*gleam)*soft((rr-.904f)/.044f)
                            +.29f*shoulder*gleam*soft((rr-.68f)/.115f));
                }
                float reflection=(.26f+.70f*ease((rr-.23f)/.55f))*shine;
                // 网格三角形边界不抗锯齿。竖键留一个透明纹素，再平滑过渡到内侧反射。
                float coverage=vertical?ease((1-rr)*n*.5f-.5f):Math.min(1,.5f+d*n/26);
                a=(a+(1-a)*reflection)*coverage;
                float white=255*shine, f=1-shine;
                colors[i*2*n+j]=Color.argb(byteValue(255*a),
                        byteValue(white+f*((dark?74:165)*body+53*sky+24*(1-nz)+46*prism)),
                        byteValue(white+f*((dark?120:206)*body+46*sky+26*(1-nz)+77*prism)),
                        byteValue(white+f*((dark?156:240)*body+39*sky+31*(1-nz)+82*prism)));
            }
        }
        return Bitmap.createBitmap(colors,n*2,n,Bitmap.Config.ARGB_8888);
    }
    // 到边后玻璃常态仅留 2.85dp。形变和回执共用光心，手机首页不调用。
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
        float end=54+2.55f*tip+1.08f*power, base=27+1.75f*power;
        if(vertical) end*=SIDE_ASPECT*.5f;
        // 纹理列仍按原图均分。轮廓另按弧角取样，圆头处加密，避免等距截面切出平角。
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
    void touchLight(float x,float y) {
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
    private static final float[] axis=new float[73];
    static {
        for(int i=0;i<axis.length;i++) axis[i]=-(float)Math.cos(i*Math.PI/72);
    }
    // 仅缓存主水线下方的窄渐变条，沿同一截面铺开，避免描边叠成几条色带。
    private final float[] causticMesh=new float[axis.length*4];
    private static final Bitmap caustic=causticStrip();
    private static Bitmap causticStrip(){
        Bitmap strip=Bitmap.createBitmap(2,32,Bitmap.Config.ARGB_8888);
        Paint tint=new Paint();
        tint.setShader(new LinearGradient(0,0,0,32,
                new int[]{0x206ebcd7,0x976cbad8,0x6989dceb,0x2abaf7f2,0x00affcef},
                new float[]{0,.24f,.48f,.73f,1},CLAMP));
        new Canvas(strip).drawRect(0,0,2,32,tint);
        return strip;
    }
    private final Path sea=new Path(),lee=new Path(),curl=new Path(),water=new Path();
    private final Shader nearWater=new LinearGradient(-54,0,54,0,
            new int[]{0xff6fc1de,0xff7fd2e2,0xff94b2ee},null,CLAMP);
    private final Shader distantWater=new LinearGradient(-54,0,54,0,0xff9cc4f2,0xffd4b4f2,CLAMP);
    private final Shader lip=new LinearGradient(-54,0,54,0,
            new int[]{0x1affffff,0xe8f4ffff,0xa3fff0cf,0xfaffead0,0x26ffffff},
            new float[]{0,.21f,.49f,.76f,1},CLAMP);
    private final Shader beam=new LinearGradient(-38,0,38,0,
            new int[]{0x00b7feff,0x59b7feff,0xe6fffff5,0x49aafffa,0x00c7fbff},null,CLAMP);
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
        float level=.76f+.24f*(.38f*p+.36f*aft+.26f*tip),thin=vertical?.53f:1;
        float light=level*.45f;
        float tilt=18*(p-aft)+9*(aft-tip);
        float end=vertical?54+11*p:54+2.55f*tip+1.08f*p;
        sea.rewind();lee.rewind();curl.rewind();
        for(int i=0;i<=72;i++){
            float u=axis[i],x=end*u;
            float front=Motion.surface(u,p,aft,tip,vertical);
            float lag=Motion.surface(u,.32f*p+.68f*aft,.38f*aft+.62f*tip,tip,vertical);
            float back=.74f*lag+.043f+.11f*u;
            float ray=.67f*front+.33f*lag+.21f-.125f*u*u;
            // 边端按实际截面高度逐渐汇入玻璃，折光跟在主峰后面。
            float cap=Math.max(0,2*Math.abs(u)-1);
            float radius=vertical?27:27+1.75f*p+3.8f*p*soft(1.95f*u)+
                    2.48f*aft*soft((Math.abs(u)-.56f)*3.8f);
            float half=radius*(float)Math.sqrt(1-cap*cap);
            float y=front*half,z=back*half,q=ray*half;
            int row=i*2,bottom=row+axis.length*2;
            causticMesh[row]=causticMesh[bottom]=x;
            causticMesh[row+1]=y;
            causticMesh[bottom+1]=y+thin*(8.8f+1.5f*aft)*Math.min(1,half/12);
            if(i==0){sea.moveTo(x,y);lee.moveTo(x,z);curl.moveTo(x,q);}
            else {sea.lineTo(x,y);lee.lineTo(x,z);curl.lineTo(x,q);}
        }
        // 两层液面错开，水下折光受近层裁切。只叠加透明光色，不铺实色底。
        water.set(lee);water.lineTo(end,36);water.lineTo(-end,36);water.close();
        shade(distantWater);paint.setAlpha(byteValue(16*light));c.drawPath(water,paint);
        float shine=level*.75f*(dark?.63f:.79f);
        lip.setLocalMatrix(null);
        strand(c,lee,lip,2.2f*thin,.29f*shine);
        water.set(sea);water.lineTo(end,36);water.lineTo(-end,36);water.close();
        c.save();c.clipPath(water);
        shade(nearWater);paint.setAlpha(byteValue(26*light));c.drawPath(water,paint);
        fill(Color.WHITE);
        paint.setAlpha(byteValue(153*light));
        c.drawBitmapMesh(caustic,axis.length-1,1,causticMesh,0,null,0,paint);
        // 水下亮部由一束渐消的折光衔接，不叠加平行色带。
        transform.setTranslate(-tilt,0);beam.setLocalMatrix(transform);
        strand(c,curl,beam,4.6f*thin,.11f*light);
        strand(c,curl,beam,1.6f*thin,.20f*light);
        transform.setScale(37,14*thin);transform.postTranslate(tilt,12-11*aft);
        spot.setLocalMatrix(transform);shade(spot);paint.setAlpha(byteValue(37*light));
        c.drawPath(water,paint);
        c.restore();
        transform.setTranslate(tilt*.42f,0);lip.setLocalMatrix(transform);
        strand(c,sea,lip,5.6f*thin,.26f*shine);
        strand(c,sea,lip,2.7f*thin,.49f*shine);
        strand(c,sea,lip,1.36f*thin,.98f*shine);
        c.restore();
    }
    void liquid(Canvas c,float x,float y,float r,boolean vertical,boolean pressed,
                Motion motion,boolean draining,Phone.Cue cue,long elapsedMs,boolean reduced){
        boolean active=motion!=null;
        boolean good=cue==Phone.Cue.VERIFIED && elapsedMs>=0 && elapsedMs<940;
        boolean warning=cue==Phone.Cue.COPIED || cue==Phone.Cue.CHECK ||
                cue==Phone.Cue.FAILED || cue==Phone.Cue.NETWORK || cue==Phone.Cue.HELD;
        float p=active&&!reduced?motion.center:0, aft=active&&!reduced?motion.echo:0;
        float tip=active&&!reduced?motion.tip:0;
        contour(p,aft,tip,vertical);
        c.save();
        c.translate(x,y);
        if(vertical) c.rotate(90);
        c.scale(r/27,r/27);
        if(skin==null || skinNight!=dark || skinSide!=vertical){
            skin=surface(vertical);
            skinSide=vertical;
            skinNight=dark;
        }
        if(!vertical && backing!=null){
            if(lens==null || lx!=x || ly!=y || lr!=r){
                lx=x;ly=y;lr=r;
                lens=refract(backing,x,y,r);
                shadow.setColor(dark?0x65050d1e:0x23527498);
                shadow.setShadowLayer(7,0,3,dark?0x65000714:0x5340648c);
            }
            c.drawPath(shape,shadow);
            // 折射仅采自己的底图，原位替换避免重复覆盖系统合成的透色。
            shade(lens);
            paint.setBlendMode(BlendMode.SRC);
            c.drawPath(shape,paint);
            paint.setBlendMode(null);
        }
        float density=active?.057f+.041f*p:draining?.081f:pressed?.055f:.025f;
        fill(alpha(dark?0xffa7ddff:0xff78c4fc,byteValue(density*255)));
        c.drawPath(shape,paint);
        fill(Color.WHITE);
        c.drawBitmapMesh(skin,SEGMENTS,1,mesh,0,null,0,paint);
        if(vertical){
            stroke(dark?0xa6cee9ff:0x955481a2,27/r);
            c.drawPath(shape,paint);
            if(tuck>0 && tuck<1){
                // 折光落在真实弯曲的内沿上，随接触线分开、消退，不另画波纹。
                float phase=returning?1-tuck:tuck+spread*(1-2*tuck);
                int step=Math.round(SEGMENTS*.43f*ease((phase-.14f)/.58f));
                float light=returning?pulse(phase)*spread:pulse(tuck);
                for(int side=-1;side<=1;side+=2){
                    int i=SEGMENTS+side*step*2+(wall<0?2*(SEGMENTS+1):0);
                    glint(c,mesh[i],mesh[i+1]+wall*3,27,.77f*light);
                }
            }
        }
        if(active && !draining && cue==null) tide(c,motion,vertical,reduced);
        if(active||draining){
            boolean colorful=active && !draining && cue==null && !reduced && motion.energy>0;
            if(!colorful){
                transform.setRotate(active?motion.phase()*360:0);
                flow.setLocalMatrix(transform);
                line(flow,vertical?1.85f:1.05f);
                paint.setAlpha(byteValue(119+65*p+(active?46*motion.energy:0)));
                c.drawPath(shape,paint);
            }
            // 折光只沿两侧内壁掠向端部，中央仍透出原底。
            for(int side=-1;side<=1;side+=2){
                glint(c,side*5,-side*(24+4*p),34,.14f+.68f*p);
                glint(c,side*(vertical?60:25),-side*(24+2*aft),31,.64f*aft);
                glint(c,side*(vertical?87:46),-side*18,24,.67f*tip);
            }
            if(colorful) spectrum(c,motion,vertical);
        }
        if(pressed){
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
            int tint=cue==Phone.Cue.COPIED?0xfffaad43:cue==Phone.Cue.CHECK||cue==Phone.Cue.HELD?0xff8ab5cf:0xffea635a;
            stroke(alpha(tint,218),1.6f);
            c.drawPath(shape,paint);
            fill(alpha(tint,72));
            c.drawPath(shape,paint);
        }
        c.restore();
        if(warning) receipt(c,x,y,vertical?r*1.65f:r,cue);
    }
    void receipt(Canvas c,float x,float y,float r,Phone.Cue cue) {
        float q=r/42f;
        stroke(dark?Color.WHITE:0xff0b3159,3.4f*q);
        if(cue==Phone.Cue.HELD){
            c.drawRoundRect(x-10*q,y-17*q,x+10*q,y+17*q,4*q,4*q,paint);
            c.drawLine(x-3*q,y+11*q,x+3*q,y+11*q,paint);
        } else if(cue==Phone.Cue.COPIED){
            c.drawRoundRect(x-7*q,y-18*q,x+15*q,y+9*q,4*q,4*q,paint);
            c.drawLine(x-15*q,y-8*q,x-15*q,y+17*q,paint);
            c.drawLine(x-15*q,y+17*q,x+6*q,y+17*q,paint);
        } else if(cue==Phone.Cue.CHECK){
            c.drawOval(x-18*q,y-11*q,x+18*q,y+11*q,paint);
            c.drawCircle(x,y,4*q,paint);
        } else {
            c.drawCircle(x,y,17*q,paint);
            c.drawLine(x,y-8*q,x,y+2*q,paint);
            c.drawPoint(x,y+9*q,paint);
        }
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
    // 点光源由亮心、稳定色缘和短晕组成。仅等待和异常改变节奏，已连没有周期动画。
    private static Shader lamp(int core,int tint,int edge){
        return new RadialGradient(0,0,1,new int[]{core,tint,edge,alpha(tint,65),alpha(tint,0)},
                new float[]{0,.29f,.49f,.52f,1},CLAMP);
    }
    private final Shader readyLamp=lamp(0xffb0ffdc,0xff27e89c,0xff00885c);
    private final Shader waitingLamp=lamp(0xfffff4c6,0xffffcb43,0xffbe7607);
    private final Shader errorLamp=lamp(0xffffd9d7,0xffff5c65,0xffbe2340);
    void status(Canvas c,float x,float y,Link.Status status,boolean failed,long age) {
        glass(c,x,y,d(19));
        if(!failed && (status==Link.Status.UNPAIRED || status==Link.Status.OFFLINE)){
            stroke(subtle(),d(1.9f));
            c.drawCircle(x,y,d(6.6f),paint);
            return;
        }
        float glow=age<0?0:(float)(.5-.5*Math.cos(age*Math.PI/(failed?235:820)));
        boolean steady=status==Link.Status.READY && !failed;
        float radius=d(steady?15:13+3*glow);
        c.save();
        c.translate(x,y);
        c.scale(radius,radius);
        shade(failed?errorLamp:steady?readyLamp:waitingLamp);
        if(!steady && age>=0) paint.setAlpha((int)(188+67*glow));
        c.drawCircle(0,0,1,paint);
        c.restore();
    }
    void more(Canvas c,float x,float y) {
        glass(c,x,y,d(19));
        fill(ink());
        for(int i=-1;i<=1;i++) c.drawCircle(x+i*d(6.9f),y,d(1.95f),paint);
    }
}
