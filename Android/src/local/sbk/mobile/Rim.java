package local.sbk.mobile;

import android.graphics.*;

final class Rim {
    private final RectF rect=new RectF();
    private final Matrix rotation=new Matrix();
    private final Paint paint=new Paint(Paint.ANTI_ALIAS_FLAG);
    private SweepGradient gradient;
    private final Path track=new Path(),stroke=new Path();
    private final PathMeasure measure=new PathMeasure();
    private float previousRadius=-1;
    private int width,height;
    private static final int[] COLORS={0xfffe6d82,0xffffab47,0xffffe45c,0xff63f98e,0xff41f8e6,
            0xff68aeff,0xffab76ff,0xffff63cf,0xfffe6d82};
    void draw(Canvas canvas,Glass glass,int w,int h,float radius,float phase,float strength,float energy){
        if(w<=1 || h<=1) return;
        if(width!=w || height!=h || gradient==null || previousRadius!=radius){
            width=w; height=h;
            previousRadius=radius;
            gradient=new SweepGradient(w/2f,h/2f,COLORS,null);
            float inset=glass.d(2);
            rect.set(inset,inset,w-inset,h-inset);
            track.rewind();
            track.addRoundRect(rect,radius,radius,Path.Direction.CW);
            measure.setPath(track,true);
        }
        rotation.setRotate(phase*360,w/2f,h/2f);
        rotation.postScale(1,h/(float)w,w/2f,h/2f);
        gradient.setLocalMatrix(rotation);
        paint.setShader(gradient);
        paint.setStyle(Paint.Style.STROKE);
        for(int i=5;i>0;i--){
            paint.setStrokeWidth(glass.d(i==1 ? 1.9f:i*3f));
            paint.setAlpha(Math.min(255,(int)(1.25f*strength*(i==1 ? 224:73*Math.exp(-.60f*(i-2))))));
            canvas.drawRoundRect(rect,radius,radius,paint);
        }
        if(energy<=0) return;
        // 按真实周长画单向尾迹，在圆角与接缝处不跳位。
        paint.setShader(null);
        paint.setStrokeCap(Paint.Cap.ROUND);
        float length=measure.getLength(),end=length*phase;
        for(int i=5;i>0;i--){
            float start=end-length*.006f*i*i;
            stroke.rewind();
            if(start<0) measure.getSegment(length+start,length,stroke,true);
            measure.getSegment(Math.max(0,start),end,stroke,true);
            paint.setStrokeWidth(glass.d(i==1?1.75f:i*2.65f));
            paint.setColor(i==1?Color.WHITE:i<=3?0xff32bfff:0xff7860ff);
            paint.setAlpha(Math.min(255,(int)(1.25f*energy*(i==1?255:340/(i*i)))));
            canvas.drawPath(stroke,paint);
        }
    }
}
