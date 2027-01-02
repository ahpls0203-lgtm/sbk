package local.sbk.mobile;

import android.graphics.*;

// 场景只含应用内绘制的内容。所有透镜都引用同一帧的显示列表，无像素读回、递归或相互采样。
final class Optics {
    static boolean supported(int sdk,boolean hardware){return sdk>=33 && hardware;}
    static float unit(float v){return Float.isFinite(v)?Math.max(-1,Math.min(1,v)):0;}
    private final RenderNode scene=new RenderNode("底幕与正文");
    private final Lens[] lenses={new Lens(),new Lens(),new Lens(),new Lens()};
    private final Border border=new Border();
    Optics(){
        // 同一帧重用一次正文羽化和底幕合成，采样节点只占各自控件的外接矩形。
        scene.setUseCompositingLayer(true,null);
    }
    Canvas begin(int width,int height){
        scene.setPosition(0,0,width,height);
        return scene.beginRecording();
    }
    void finish(Canvas target,Glass g,float[] corners,float[] reach){
        scene.endRecording();
        border.update(scene,g,corners,reach);
        target.drawRenderNode(scene);
    }
    void draw(Canvas target,int slot,float x,float y,float cx,float cy,float radius,Glass g,
              float pressure,float tx,float ty,float power,float echo,float tip){
        Lens lens=lenses[slot];
        boolean pill=slot==3;
        int w=(int)Math.ceil(radius*(pill?2.36f:1.0f)+g.d(8))+2;
        int h=(int)Math.ceil(radius*(pill?1.38f:1.0f)+g.d(8))+2;
        int left=Math.round(cx)-w,top=Math.round(cy)-h;
        lens.prepare(w*2,h*2,left,top,scene);
        lens.update(cx-left,cy-top,radius,pill,g,pressure,tx,ty,power,echo,tip);
        target.save();
        target.translate(x-cx+left,y-cy+top);
        target.drawRenderNode(lens.node);
        target.restore();
    }

    // 只在 API 33+ 的硬件画布首次使用时加载 RuntimeShader。
    static final class Lens {
        final RenderNode node=new RenderNode("局部透镜");
        private final Sweep sweep=new Sweep();
        final RuntimeShader shader=new RuntimeShader(SOURCE);
        private int originX,originY;
        private final float[] previous=new float[14],params=new float[14];
        private boolean bound;
        Lens(){
            // 外接矩形内输出包含原始透明度，替换原图以免透过玻璃再看到一份未折射的字。
            Paint replace=new Paint();
            replace.setBlendMode(BlendMode.SRC);
            node.setUseCompositingLayer(true,replace);
        }
        void prepare(int width,int height,int left,int top,RenderNode scene){
            if(!node.setPosition(0,0,width,height) && originX==left && originY==top && node.hasDisplayList()) return;
            originX=left;originY=top;
            RecordingCanvas c=node.beginRecording();
            c.translate(-left,-top);
            c.drawRenderNode(scene);
            node.endRecording();
        }
        void update(float x,float y,float r,boolean pill,Glass g,float pressure,float tx,float ty,
                    float power,float echo,float tip){
            float[] p=params;
            p[0]=x;p[1]=y;p[2]=Math.max(1,r);p[3]=pill?1:0;
            p[4]=unit(pressure);p[5]=unit(tx);p[6]=unit(ty);p[7]=g.dark?1:0;
            p[8]=unit(power);p[9]=unit(echo);p[10]=unit(tip);p[11]=g.d(1);
            p[12]=unit(g.tiltX);p[13]=unit(g.tiltY);
            RuntimeShader shader=sweep.select(this.shader,VOICE,pill?g.speaking:null);
            if(!sweep.changed && bound && java.util.Arrays.equals(p,previous)) return;
            illuminate(shader,p[12],p[13]);
            shader.setFloatUniform("lens",p[0],p[1],p[2],p[3]);
            shader.setFloatUniform("touch",p[4],p[5],p[6],p[7]);
            shader.setFloatUniform("voice",p[8],p[9],p[10],p[11]);
            // RenderEffect 拍下当前 uniform。更新快照复用已编译程序，滚动不改变参数时直接复用效果。
            node.setRenderEffect(RenderEffect.createRuntimeShaderEffect(shader,"backdrop"));
            System.arraycopy(p,0,previous,0,p.length);
            bound=true;
        }
    }


    static float radius(float raw,int width,int height){
        return Float.isFinite(raw)?Math.max(0,Math.min(raw,Math.min(width,height)*.5f)):0;
    }
    private static void illuminate(RuntimeShader shader,float x,float y){
        double angle=-2.21+.97*x-.62*y;
        shader.setFloatUniform("lightDir",(float)Math.cos(angle),(float)Math.sin(angle));
        shader.setFloatUniform("lean",x,y);
    }
    // 直接在已有场景合成层处理四边，不再为整屏分配第二份图层。正文内区原样返回。
    static final class Border {
        private final Sweep sweep=new Sweep();
        final RuntimeShader shader=new RuntimeShader(FRAME);
        private final float[] last=new float[14],params=new float[14];
        void update(RenderNode scene,Glass g,float[] corners,float[] reach){
            float[] p=params;
            int w=scene.getWidth(),h=scene.getHeight();
            p[0]=w;p[1]=h;p[2]=g.d(1);p[3]=g.dark?1:0;
            for(int i=0;i<4;i++){
                p[4+i]=radius(corners[i],w,h);
                p[8+i]=reach[i];
            }
            p[12]=unit(g.tiltX);p[13]=unit(g.tiltY);
            RuntimeShader shader=sweep.select(this.shader,EDGE,g.speaking);
            if(!sweep.changed && java.util.Arrays.equals(last,p)) return;
            illuminate(shader,p[12],p[13]);
            shader.setFloatUniform("pane",p[0],p[1],p[2],p[3]);
            shader.setFloatUniform("radii",p[4],p[5],p[6],p[7]);
            shader.setFloatUniform("reach",p[8],p[9],p[10],p[11]);
            scene.setRenderEffect(RenderEffect.createRuntimeShaderEffect(shader,"backdrop"));
            System.arraycopy(p,0,last,0,p.length);
        }
    }

    // 仅发声时编译有色变体。静音恢复原玻璃程序，不增加整屏节点或逐像素分支。
    private static final class Sweep {
        private RuntimeShader active;
        private float phase,fade,energy,surge;
        private boolean changed;
        RuntimeShader select(RuntimeShader crystal,String source,Motion m) {
            float f=m==null?0:m.fade;
            changed=fade!=f;
            fade=f;
            if(f<=0) return crystal;
            if(active==null) active=new RuntimeShader(source);
            changed|=phase!=m.phase() || energy!=m.center || surge!=m.surge;
            phase=m.phase();energy=m.center;surge=m.surge;
            if(changed) active.setFloatUniform("violet",phase,fade,energy,surge);
            return active;
        }
    }

    // 悬浮窗只把自己的动态轮廓写入小节点。模糊的是这张透明遮罩，绝不取下层应用的像素。
    static final class Rail {
        private final RenderNode node=new RenderNode("竖键自身轮廓");
        private final Sweep sweep=new Sweep();
        final RuntimeShader shader=new RuntimeShader(SIDE);
        private final RenderEffect field=RenderEffect.createBlurEffect(4.2f,4.2f,Shader.TileMode.DECAL);
        private final Paint mask=new Paint(Paint.ANTI_ALIAS_FLAG);
        private float x=Float.NaN,y;
        private boolean night;
        Rail(){
            mask.setColor(Color.WHITE);
            node.setPosition(0,0,256,112);
        }
        void draw(Canvas canvas,Glass g,Path shape){
            // 与 contour 相同的局部单位。留出收颈时的横移、声峰及两端的投影。
            RecordingCanvas c=node.beginRecording();
            c.translate(128,56);
            c.drawPath(shape,mask);
            node.endRecording();
            float u=unit(g.tiltX),v=unit(g.tiltY);
            RuntimeShader shader=sweep.select(this.shader,KEY,g.speaking);
            if(sweep.changed || u!=x || v!=y || night!=g.dark){
                illuminate(shader,u,v);
                shader.setFloatUniform("night",g.dark?1:0);
                node.setRenderEffect(RenderEffect.createChainEffect(
                        RenderEffect.createRuntimeShaderEffect(shader,"backdrop"),field));
                x=u;y=v;night=g.dark;
            }
            canvas.save();
            canvas.translate(-128,-56);
            canvas.drawRenderNode(node);
            canvas.restore();
        }
    }

    // 控件与屏缘共用同一套刃光、侧壁、内反射和预乘透明度处理。
    static final String MATERIAL=
        "uniform shader backdrop;\n" +
        "uniform float2 lightDir,lean;\n" +
        "float sq(float x) { return x*x; }\n" +
        "float bell(float x) { return exp(-x*x); }\n" +
        "half4 glaze(half4 c,float3 pigment,float amount) {\n" +
        "    float k=clamp(amount,0.0,1.0);\n" +
        "    return half4(mix(float3(c.rgb),pigment,k),mix(float(c.a),1.0,k));\n" +
        "}\n" +
        "half4 through(float2 uv,float2 split) {\n" +
        "    half4 mid=backdrop.eval(uv);\n" +
        "    float3 rgb=float3(backdrop.eval(uv+split).r,mid.g,backdrop.eval(uv-split).b);\n" +
        "    float lum=dot(rgb,float3(0.213,0.715,0.072));\n" +
        "    return half4(clamp(mix(float3(lum),rgb,1.035),0.0,float(mid.a)),mid.a);\n" +
        "}\n" +
        "half4 crystal(half4 c,float t,float wall,float2 axis,float night) {\n" +
        "    float f=dot(axis,lightDir);\n" +
        "    float lit=pow(max(f,0.0),5.0), back=pow(max(-f,0.0),4.0);\n" +
        "    float front=0.5+0.5*f;\n" +
        "    float2 tangent=float2(-axis.y,axis.x);\n" +
        "    float travel=dot(tangent,lightDir);\n" +
        "    float blade=bell((t-0.12/wall)/(0.11/wall));\n" +
        "    float inner=0.76+0.075*travel+0.043*lean.y;\n" +
        "    float facet=bell((t-0.40)/0.26);\n" +
        "    float caustic=bell((t-inner)/0.112);\n" +
        "    float bounce=bell((t-inner+0.14)/0.29);\n" +
        "    float3 ice=float3(0.964,0.982,1.0);\n" +
        "    float3 glass=mix(float3(0.45,0.49,0.54),float3(0.47,0.51,0.56),night);\n" +
        "    float3 steel=mix(float3(0.44,0.49,0.56),float3(0.018,0.022,0.030),night);\n" +
        "    float light=0.16+0.84*max(lit,back);\n" +
        "    float feather=1.0-smoothstep(0.76,1.0,t);\n" +
        "    float body=(0.16+0.53*front+0.31*lit)*facet;\n" +
        "    c=glaze(c,steel,(0.17+0.04*night)*facet*(0.78-0.54*lit+0.20*back));\n" +
        "    c=glaze(c,glass,0.09*feather*(1.0-front));\n" +
        "    c=glaze(c,ice,(0.44-0.29*night)*body);\n" +
        "    c=glaze(c,ice,(0.18+0.40*back)*bounce*(0.35+0.65*light)*(1.0-0.54*night));\n" +
        "    c=glaze(c,steel,0.20*light*bell((t-inner-0.10)/0.084));\n" +
        "    c=glaze(c,ice,(0.15*lit+0.76*back+0.055)*caustic);\n" +
        "    c=glaze(c,float3(1.0),blade*(0.012+0.15*abs(f)+0.945*lit+0.53*back));\n" +
        "    return c;\n" +
        "}\n";

    // 轮廓的覆盖率梯度给出法线。以半覆盖处为零，用高斯分布的逆近似还原壁厚。
    // 坐标随竖键旋转了九十度，光轴转回屏幕方向后再进入共用的材质。
    static final String SIDE=MATERIAL+
        "uniform float night;\n" +
        "float maskAt(float2 p){return float(backdrop.eval(p).a);}\n" +
        "half4 main(float2 p){\n" +
        "    float a=maskAt(p);\n" +
        "    if(a<0.01) return half4(0.0);\n" +
        "    float2 dx=float2(1.5,0.0);\n" +
        "    float2 g=float2(maskAt(p-dx)-maskAt(p+dx),maskAt(p-dx.yx)-maskAt(p+dx.yx));\n" +
        "    float2 n=float2(-g.y,g.x)/max(0.0001,length(g));\n" +
        "    float along=(p.x-128.0)/"+Glass.SIDE_EXTENT+";\n" +
        "    float2 axis=normalize(n+float2(0.0001,0.83*along));\n" +
        "    float f=dot(axis,lightDir);\n" +
        "    float z=clamp((a-0.49)*2.0,-0.99,0.99);\n" +
        "    float depth=5.26*z*(1.0+0.30*z*z+0.50*sq(z*z));\n" +
        "    float down=smoothstep(-0.58,0.98,n.y);\n" +
        "    float shadow=(0.08+0.22*down+0.08*night)*smoothstep(0.01,0.41,a);\n" +
        "    half4 base=glaze(half4(0.0),float3(0.09,0.105,0.12),shadow);\n" +
        "    base=glaze(base,float3(0.99,0.996,1.0),pow(max(-f,0.0),5.0)*bell((a-0.17)/0.11)*(0.72-night*0.5));\n" +
        "    float t=depth/7.95;\n" +
        "    float sky=bell((along+0.55+0.29*lean.y)/0.53);\n" +
        "    half4 c=glaze(half4(0.0),mix(float3(0.976,0.985,1.0),float3(0.19,0.206,0.23),night),0.23+0.17*sky+0.14*night);\n" +
        "    c=glaze(c,float3(1.0),0.11*sky+0.06*max(0.0,f)*(1.0-smoothstep(0.68,1.1,t)));\n" +
        "    c=mix(c,crystal(c,t,0.59,axis,night),1.0-smoothstep(0.96,1.17,t));\n" +
        "    return mix(base,c,smoothstep(-0.72,0.72,depth));\n" +
        "}\n";

    // 可变胶囊的声波截面与 Glass.contour 同步，外部投影也取该轮廓。
    static final String SOURCE=MATERIAL+
        "uniform float4 lens, touch, voice;\n" +
        "half4 main(float2 xy) {\n" +
        "    float r=lens.z, pill=lens.w, press=touch.x, night=touch.w, dp=voice.w;\n" +
        "    float2 delta=xy-lens.xy;\n" +
        "    float2 f=delta/r-press*touch.yz*float2(0.14815,0.11111)*pill;\n" +
        "    f/=float2(1.0+0.048*press*pill,1.0-0.103*press*pill);\n" +
        "    float end=1.0+pill*(1.0+(2.55*voice.z+1.08*voice.x)/27.0);\n" +
        "    float u=f.x/end;\n" +
        "    float height=1.0+((1.75+3.8*bell(1.95*u))*voice.x+2.48*voice.y*bell((abs(u)-0.56)*3.8))/27.0;\n" +
        "    f.y=(f.y-0.02667*(voice.y-voice.x)*sin(3.0*u))/height;\n" +
        "    float2 q=float2(u*(1.0+pill),f.y);\n" +
        "    q.x-=clamp(q.x,-pill,pill);\n" +
        "    float d=length(q), depth=(1.0-d)*r;\n" +
        "    half4 raw=backdrop.eval(xy);\n" +
        "    float2 n=q/max(0.0001,d);\n" +
        "    float2 axis=normalize(float2(n.x+0.77*u,n.y)+float2(0.0001,0.0));\n" +
        "    float dir=dot(axis,lightDir);\n" +
        "    half4 base=raw;\n" +
        "    if(depth<1.0){\n" +
        "        float outD=max(0.0,-depth/dp);\n" +
        "        float down=smoothstep(-0.28,0.96,n.y);\n" +
        "        float back=pow(max(-dir,0.0),5.0);\n" +
        "        float contact=(0.19+0.34*night)*down*bell((outD-0.57)/1.29);\n" +
        "        float cloud=(0.096+0.16*night)*(0.13+0.87*down)*bell(outD/4.3);\n" +
        "        base=glaze(base,mix(float3(0.23,0.27,0.32),float3(0.0),night),(contact+cloud)*(1.0-0.28*press));\n" +
        "        float pool=back*(0.6*bell((outD-2.24)/1.08)+0.34*bell((outD-3.2)/2.65));\n" +
        "        base=glaze(base,float3(0.98,0.99,1.0),pool*(0.83-0.54*night));\n" +
        "        if(depth < -0.82) return base;\n" +
        "    }\n" +
        "    float t=clamp(depth/(dp*(3.45+1.35*pill)),0.0,1.33);\n" +
        "    float edge=smoothstep(0.29,1.0,d);\n" +
        "    float slope=1.0-sqrt(max(0.0,1.0-0.94*sq(edge)));\n" +
        "    float bend=(0.49+0.075*press)*slope+0.090*(1.0-smoothstep(0.0,0.92,t));\n" +
        "    float2 local=f-touch.yz*float2(3.0,1.7);\n" +
        "    float focus=press*bell(length(local)*0.83);\n" +
        "    float2 uv=xy-0.123*delta-r*(n*bend+0.20*local*focus+lean*0.029*(1.0-edge));\n" +
        "    half4 c=through(uv,0.625*edge*n);\n" +
        "    float sky=bell((f.y+0.61+0.13*f.x+0.12*lean.y)/0.46);\n" +
        "    float mask=0.13+0.15*focus+0.15*sky+0.11*bell((d-0.80)/0.15)*max(0.0,dir);\n" +
        "    c=glaze(c,mix(float3(0.992,0.996,1.0),float3(0.49,0.52,0.56),night),mask);\n" +
        "    half4 wall=crystal(c,t,0.79+0.21*pill,axis,night);\n" +
        "    c=mix(c,wall,1.0-smoothstep(0.96,1.19,t));\n" +
        "    return mix(base,c,smoothstep(-0.75,0.75,depth));\n" +
        "}\n";

    // 分象限圆角矩形距离场。主折射不跨过轴心，侧壁的掠射采样在进入圆角前归零。
    static final String FRAME=MATERIAL+
        "uniform float4 pane, radii, reach;\n" +
        "half4 main(float2 xy) {\n" +
        "    half4 raw=backdrop.eval(xy);\n" +
        "    float2 halfSize=pane.xy*0.5;\n" +
        "    float2 p=xy-halfSize;\n" +
        "    float rad=p.y<0.0?(p.x<0.0?radii.x:radii.y):(p.x<0.0?radii.w:radii.z);\n" +
        "    float2 edge=halfSize-abs(p);\n" +
        "    float dp=pane.z, width=dp*10.0;\n" +
        "    if(min(edge.x,edge.y)>width+0.293*rad) return raw;\n" +
        "    float2 q=rad-edge;\n" +
        "    float2 arc=max(q,0.0);\n" +
        "    float h=length(arc);\n" +
        "    float depth=rad-h-min(0.0,max(q.x,q.y));\n" +
        "    if(depth>=width || depth<0.0) return raw;\n" +
        "    float t=clamp(depth/width,0.0,1.0);\n" +
        "    float corner=1.0-smoothstep(0.0,width*1.6,max(edge.x,edge.y)-max(width,rad));\n" +
        "    float side=smoothstep(-1.0,1.0,(q.x-q.y)/max(1.0,width-h));\n" +
        "    float2 normal=normalize(float2(side,1.0-side));\n" +
        "    normal=normalize(mix(normal,arc/max(0.001,h),smoothstep(0.0,width*0.55,h)))*sign(p);\n" +
        "    float2 tangent=float2(-normal.y,normal.x);\n" +
        "    float along=dot(p/halfSize,tangent);\n" +
        "    float2 axis=normalize(normal+tangent*along*0.77*(1.0-corner));\n" +
        "    float safe=mix(width,min(width,max(0.0,h*0.58)),corner);\n" +
        "    float shift=min(0.62*width*sq(1.0-t),safe);\n" +
        "    float2 uv=clamp(xy-normal*shift,float2(0.5),pane.xy-0.5);\n" +
        "    half4 ray=through(uv,normal*min(0.54,0.12*shift));\n" +
        "    float2 limit=float2(p.x<0.0?reach.x:reach.z,p.y<0.0?reach.y:reach.w);\n" +
        "    float distanceIn=min(64.0*dp,dot(limit,abs(normal))+width*(0.19+1.48*t));\n" +
        "    float2 bounce=clamp(xy-normal*(distanceIn*(1.0-corner)),float2(0.5),pane.xy-0.5);\n" +
        "    float echo=0.185*bell((t-0.52)/0.21)*(1.0-corner);\n" +
        "    ray=mix(ray,backdrop.eval(bounce),echo);\n" +
        "    half4 wall=crystal(ray,t,1.78,axis,pane.w);\n" +
        "    return mix(raw,wall,1.0-smoothstep(0.82,1.0,t));\n" +
        "}\n";

    // 右侧中点起算，每个象限由两段直线和一段四分之一圆弧组成。按各角实际半径积分。
    // 两个峰共用一条时钟，弧长控制切向宽度，距真实轮廓的深度控制法向收敛。
    static final String VIOLET=
        "uniform float4 violet;\n" +
        "float perimeterParam(float2 p,float2 h,float4 radii) {\n" +
        "    float4 span=float4(h.x+h.y)-0.4292036732*radii;\n" +
        "    float total=dot(span,float4(1.0));\n" +
        "    bool right=p.x>=0.0, bottom=p.y>=0.0;\n" +
        "    float r=bottom?(right?radii.z:radii.w):(right?radii.y:radii.x);\n" +
        "    float2 a=abs(p), k=h-r;\n" +
        "    float s;\n" +
        "    if(a.x>k.x && a.y>k.y) s=k.y+r*atan(a.y-k.y,a.x-k.x);\n" +
        "    else if(h.x-a.x<h.y-a.y) s=a.y;\n" +
        "    else s=k.y+1.570796327*r+k.x-a.x;\n" +
        "    float d=bottom?(right?s:span.z+span.w-s):(right?total-s:span.z+span.w+s);\n" +
        "    return fract(d/total);\n" +
        "}\n" +
        "float2 boundaryPoint(float u,float2 h,float4 radii) {\n" +
        "    float4 span=float4(h.x+h.y)-0.4292036732*radii;\n" +
        "    float total=dot(span,float4(1.0));\n" +
        "    float s=fract(u)*total;\n" +
        "    bool bottom=s<span.z+span.w;\n" +
        "    bool right=bottom?s<span.z:s>=total-span.y;\n" +
        "    float r=bottom?(right?radii.z:radii.w):(right?radii.y:radii.x);\n" +
        "    float t=bottom?(right?s:span.z+span.w-s):(right?total-s:s-span.z-span.w);\n" +
        "    float2 k=h-r;\n" +
        "    float arcEnd=k.y+1.570796327*r;\n" +
        "    float2 point;\n" +
        "    if(t<=k.y) point=float2(h.x,t);\n" +
        "    else if(t>=arcEnd) point=float2(k.x+arcEnd-t,h.y);\n" +
        "    else {\n" +
        "        float theta=(t-k.y)/max(0.001,r);\n" +
        "        point=k+r*float2(cos(theta),sin(theta));\n" +
        "    }\n" +
        "    return point*float2(right?1.0:-1.0,bottom?1.0:-1.0);\n" +
        "}\n" +
        "float3 metalColor(float3 rgb) { return pow(rgb/255.0,float3(2.2)); }\n" +
        "float4 titanium(float2 p,float2 h,float4 radii,float depth,float thick,float night,float4 pulse) {\n" +
        "    float energy=pulse.z, surge=pulse.w;\n" +
        "    float down=smoothstep(0.18,0.96,p.y/h.y);\n" +
        "    float band=thick*(1.0+0.30*down)*(0.93+0.14*energy);\n" +
        "    float v=depth/band;\n" +
        "    if(v>9.0 || v< -0.8) return float4(0.0);\n" +
        "    float u=perimeterParam(p,h,radii);\n" +
        "    float phase=pulse.x;\n" +
        "    float d=abs(fract(u-phase+0.5)-0.5);\n" +
        "    float other=0.5-d;\n" +
        "    float satin=min(1.0,bell(d/(0.12445+0.031*energy))+0.84*bell(other/(0.11031+0.028*energy)));\n" +
        "    float rim=bell((d-0.042)/0.036)+0.84*bell((other-0.038)/0.034);\n" +
        "    float core=bell(d/(0.0297+0.0113*energy))+0.84*bell(other/(0.02687+0.0099*energy));\n" +
        "    float fold=0.61+0.27*sin(6.28318531*(2.0*u-phase))+0.18*down;\n" +
        "    float tilt=0.5+0.5*cos(6.28318531*(u+phase));\n" +
        "    float bar=down*pow(0.5+0.5*sin(6.28318531*(3.0*u-phase)),3.0);\n" +
        "    float3 c0=metalColor(mix(float3(43.0,18.0,97.0),float3(31.0,13.0,77.0),night));\n" +
        "    float3 c1=metalColor(mix(float3(84.0,36.0,168.0),float3(77.0,33.0,163.0),night));\n" +
        "    float3 c2=metalColor(mix(float3(168.0,110.0,232.0),float3(181.0,122.0,242.0),night));\n" +
        "    float3 c3=metalColor(mix(float3(171.0,133.0,240.0),float3(181.0,143.0,250.0),night));\n" +
        "    float3 c4=metalColor(mix(float3(245.0,235.0,255.0),float3(242.0,232.0,255.0),night));\n" +
        "    float3 line=mix(c0,c1,min(1.0,fold));\n" +
        "    line=mix(line,c2,pow(tilt,2.2)*(0.36+0.16*energy));\n" +
        "    line=mix(line,c2,min(0.88,satin*0.72+bar*0.25));\n" +
        "    line=mix(line,c3,min(0.88,rim*0.78+bar*0.45));\n" +
        "    float blade=1.0/sq(1.0+sq((v-0.72)/0.34));\n" +
        "    line=mix(line,c4,min(0.96,core*(0.66+0.18*energy)+0.12*surge*satin+0.42*blade*satin));\n" +
        "    float perimeter=4.0*(h.x+h.y)-0.4292036732*dot(radii,float4(1.0));\n" +
        "    float peak=phase+(d<0.25?0.0:0.5);\n" +
        "    float2 dv=boundaryPoint(peak,h,radii)-p;\n" +
        "    float tangential=max(0.0,dot(dv,dv)-depth*depth);\n" +
        "    float blob=exp(-0.5*tangential/sq(0.048*perimeter)-0.5*sq(v/3.1))*(d<0.25?1.0:0.84);\n" +
        "    float weight=0.48+0.42*satin+0.52*core+0.16*down+0.21*surge*satin;\n" +
        "    float bevel=1.15*(1.0-smoothstep(0.35,1.85,v))+0.26*blade;\n" +
        "    float groove=bell((v-2.3)/1.5)*(0.48+0.22*down);\n" +
        "    float halo=(0.32+0.14*night)*exp(-max(0.0,v)/1.6)+(0.10+0.08*night)*exp(-max(0.0,v)/3.8);\n" +
        "    float lit=(bevel+halo)*weight+(0.22+0.18*night)*blob;\n" +
        "    float3 rgb=mix(line,c0,0.55*groove/max(0.001,lit+groove));\n" +
        "    float lumScale=0.52+0.85*0.36;\n" +
        "    float opacity=clamp((lit+groove)*lumScale*(0.78+0.12*energy+0.05*night),0.0,1.0);\n" +
        "    opacity*=pulse.y*smoothstep(-0.8,0.1,v)*(1.0-smoothstep(6.0,9.0,v));\n" +
        "    return float4(pow(max(rgb,float3(0.0)),float3(1.0/2.2)),opacity);\n" +
        "}\n" +
        "half4 illuminateEdge(half4 base,float2 p,float2 h,float4 radii,float depth,float thick,float night) {\n" +
        "    float4 tint=titanium(p,h,radii,depth,thick,night,violet);\n" +
        "    return glaze(base,tint.rgb,tint.a);\n" +
        "}\n";
    private static String metallic(String base,String result,String sample) {
        return base.replace("half4 main(",VIOLET+"half4 main(")
                .replace("return "+result+";","return illuminateEdge("+result+","+sample+");");
    }
    static final String EDGE=metallic(FRAME,"mix(raw,wall,1.0-smoothstep(0.82,1.0,t))",
            "p,halfSize,radii,depth,dp*1.24,pane.w");
    static final String VOICE=metallic(SOURCE,"mix(base,c,smoothstep(-0.75,0.75,depth))",
            "float2(u*2.0,f.y)*r,float2(2.0*r,r),float4(r),depth,dp*1.18,night");
    static final String KEY=metallic(SIDE,"mix(base,c,smoothstep(-0.72,0.72,depth))",
            "float2(56.0-p.y,p.x-128.0),float2(27.0,"+Glass.SIDE_EXTENT+"),float4(27.0),depth,2.36,night");
}
