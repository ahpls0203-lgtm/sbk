package local.sbk.mobile;

import android.graphics.*;

final class Glass {
    final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    final RectF rect = new RectF();
    private final float density;
    boolean dark;
    Glass(float density) { this.density = density; }
    float d(float units) { return units * density; }
    int ink() { return dark ? 0xfffaf8f6 : 0xff2b292d; }
    static int alpha(int color, int a) { return (a << 24) | (color & 0xffffff); }
    void fill(int color) {
        paint.setShader(null);
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(color);
    }
    void stroke(int color, float width) {
        fill(color);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(width);
        paint.setStrokeCap(Paint.Cap.ROUND);
        paint.setStrokeJoin(Paint.Join.ROUND);
    }
    void mist(Canvas c, float w, float h, boolean blur) {
        if (blur) {
            c.drawColor(dark ? 0xaa171619 : 0x99faf7f3);
            return;
        }
        fill(Color.WHITE);
        int[] colors = dark ? new int[]{0xff282427,0xff352f2b,0xff171719}
                            : new int[]{0xffeae4e4,0xfff5eee4,0xffd6d5d4};
        paint.setShader(new LinearGradient(0,0,0,h,colors,null,Shader.TileMode.CLAMP));
        c.drawRect(0,0,w,h,paint);
        glow(c, w*.27f,h*.65f,Math.max(h*.43f,w*.75f),dark ? 0x626f5241 : 0x70ffdebc);
        glow(c, w*.92f,h*.77f,Math.max(h*.32f,w*.55f),dark ? 0x8e151619 : 0x516a6869);
        glow(c, w*.32f,h*.36f,w*.6f,dark ? 0x253f362d : 0x7bfff7e4);
    }
    void glow(Canvas c,float x,float y,float r,int color) {
        if (r <= 0) return;
        fill(Color.WHITE);
        paint.setShader(new RadialGradient(x,y,r,color,alpha(color,0),Shader.TileMode.CLAMP));
        c.drawCircle(x,y,r,paint);
        paint.setShader(null);
    }
    void glass(Canvas c,float x,float y,float r) {
        glow(c,x,y+r*.22f,r*1.43f,dark ? 0x6f000000 : 0x40312224);
        fill(Color.WHITE);
        paint.setShader(new LinearGradient(x-r*.5f,y-r,x+r*.6f,y+r,
                dark ? 0x48ffffff : 0xbdffffff,dark ? 0x12ffffff : 0x5bffffff,Shader.TileMode.CLAMP));
        c.drawCircle(x,y,r,paint);
        stroke(dark ? 0x5effffff : 0xddffffff,d(1.1f));
        c.drawCircle(x,y,r-d(.65f),paint);
    }
    void mic(Canvas c,float x,float y,float r) {
        int color=ink();
        float q = r/60f;
        fill(color);
        rect.set(x-7.5f*q,y-20*q,x+7.5f*q,y+5*q);
        c.drawRoundRect(rect,8*q,8*q,paint);
        stroke(color,3.8f*q);
        rect.set(x-13.5f*q,y-14*q,x+13.5f*q,y+13*q);
        c.drawArc(rect,0,180,false,paint);
        c.drawLine(x,y+13*q,x,y+19*q,paint);
        c.drawLine(x-6*q,y+19*q,x+6*q,y+19*q,paint);
    }
    void receipt(Canvas c,float x,float y,float r,Phone.Cue cue) {
        float q=r/60f;
        stroke(ink(),3.4f*q);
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
        int color = status == Link.Status.READY ? (dark ? 0xff58eaa7 : 0xff00925f)
                : status == Link.Status.CONNECTING ? 0xffecaa38 : 0xffdf514e;
        glow(c,x,y,d(12),alpha(color,60));
        fill(color);
        c.drawCircle(x,y,d(7.6f),paint);
        stroke(0xfffafafa,d(1.65f));
        if(status==Link.Status.READY) {
            c.drawLine(x-d(3.5f),y,x-d(.7f),y+d(2.5f),paint);
            c.drawLine(x-d(.7f),y+d(2.5f),x+d(3.6f),y-d(2.6f),paint);
        } else if(status==Link.Status.CONNECTING) {
            c.drawArc(x-d(3.6f),y-d(3.6f),x+d(3.6f),y+d(3.6f),-76,255,false,paint);
        } else if(status==Link.Status.UNPAIRED) c.drawCircle(x,y,d(3.3f),paint);
        else c.drawLine(x-d(3.2f),y,x+d(3.2f),y,paint);
    }
    void more(Canvas c,float x,float y) {
        fill(ink());
        for(int i=-1;i<=1;i++) c.drawCircle(x+i*d(9),y,d(2.75f),paint);
    }
}
