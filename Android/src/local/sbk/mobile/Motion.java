package local.sbk.mobile;

final class Motion {
    private float phase=.62f,speed,desired,input,level;
    float energy,fade,surge;
    private long voice=-10000,started=-10000,progress=-10000,last,sampled,audioAt=-10000;
    private int high;
    float center,echo,tip;
    // 与玻璃形变共用三处包络。横坐标为屏幕左右方向，正值向下。
    static float surface(float x,float center,float echo,float tip,boolean vertical){
        float dx=vertical?.232f:.123f;
        float f=.48f*section(x,center,echo,tip)+.26f*(section(x-dx,center,echo,tip)+section(x+dx,center,echo,tip));
        return vertical?.81f*f+.048f+.049f*(1-echo)*x:f;
    }
    private static float section(float x,float center,float echo,float tip){
        float u=Math.abs(x);
        float middle=(x+.105f*(center-echo))/(.39f+.17f*center);
        float shoulder=(u-.54f-.04f*x)/(.235f+.088f*echo),end=(u-.89f)/.24f;
        float a=(float)Math.exp(-middle*middle);
        float b=(float)Math.exp(-shoulder*shoulder);
        float c=(float)Math.exp(-end*end);
        float sum=a+b+c;
        float weight=.5f*(1+sum+(float)Math.sqrt((1-sum)*(1-sum)+.026f));
        float pressure=(1.16f*a*center+.89f*b*echo+.69f*c*tip)/weight;
        return .61f+.055f*x-.105f*x*x-pressure*(1-.085f*x);
    }
    float phase(){ return phase; }
    private final float[] history=new float[20];
    private static float power(float value){
        float strength=(float)Math.pow(Math.max(0,value-.016f),.74);
        // 轻音让开，常用音量区间平滑拉开音节反差，重音沿用原峰值。
        float t=Math.max(0,Math.min(1,(strength-.12f)/.58f));
        float gain=-.20f+.52f*t*t*(3-2*t);
        return strength+gain*strength*(1-strength);
    }
    void audio(float value,long now) {
        if(!Float.isFinite(value)) return;
        value=(float)Math.pow(Math.max(0,Math.min(1,value)),1.8);
        if(value>.055f){
            if(now-voice>650) started=now;
            voice=now;
        }
        input=value;
        audioAt=now;
    }
    void update(String value,long now) {
        int count=0;
        for(int i=0;i<value.length();) {
            int code=value.codePointAt(i);
            if(Character.isLetterOrDigit(code)) count++;
            i+=Character.charCount(code);
        }
        if(count<=high) return;
        long dt=high==0?700:Math.max(160,Math.min(1000,now-progress));
        desired=.18f+.039f*Math.min(12,(count-high)*1000f/dt);
        high=count;
        progress=now;
    }
    boolean waiting(long now) { return now-voice<650 && now-Math.max(started,progress)>=3000; }
    float breathe(long now) { return .76f+.16f*(float)Math.sin(now*Math.PI/2000); }
    float frame(long now) {return frame(now,false);}
    float frame(long now,boolean reduced) {
        long dt=Math.min(70,Math.max(0,now-last));
        last=now;
        float target=now-audioAt<=55?input:0, before=level;
        level+=(target-level)*(1-(float)Math.exp(-dt/(target>level?35f:98f)));
        // 以短窗历史采样肩部与端部。停帧后清掉过期历史，不在恢复时播放积压反馈。
        if(now-sampled>200){ sampled=now-dt; java.util.Arrays.fill(history,0); }
        while(now-sampled>=8){
            sampled+=8;
            System.arraycopy(history,0,history,1,history.length-1);
            history[0]=before+(level-before)*Math.max(0,1-(now-sampled)/(float)Math.max(1,dt));
        }
        center=power(level);
        echo=power(history[11]);
        tip=power(history[19]);
        // 声音推动整圈，返字仅在新增时加速。两种信号独立衰减，停录前不依赖中间稿。
        float a=Math.max(0,Math.min(1,(320-(now-voice))/220f));
        float sound=a*a*(3-2*a);
        float t=Math.max(0,Math.min(1,(560-(now-progress))/280f));
        float text=t*t*(3-2*t);
        energy=reduced?0:Math.max(.78f*sound,text);
        surge=reduced?0:text*desired;
        fade=reduced?0:sound;
        // 保留原有字速反馈，并为静音切回素晶设置明确的零点。
        if(energy==0){speed=0;return phase;}
        float goal=(.23f+.10f*level)*sound+desired*text;
        speed+=(goal-speed)*(1-(float)Math.exp(-dt/65f));
        phase=(phase+dt*.001f*speed)%1;
        return phase;
    }
    static float offset(long ms) {
        if(ms<0 || ms>=350) return 0;
        return (float)(10*Math.sin(ms*Math.PI/70)*Math.pow(1-ms/350f,1.42));
    }
}
