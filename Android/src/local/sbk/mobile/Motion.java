package local.sbk.mobile;

final class Motion {
    private float phase=.62f,speed,desired,input,level;
    float energy;
    private long voice=-10000,started=-10000,progress=-10000,last,sampled,audioAt=-10000;
    private int high;
    final float[] wave=new float[13];
    private final float[] history=new float[7];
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
        level+=(target-level)*(1-(float)Math.exp(-dt/(target>level?35f:130f)));
        // 声波从中线向两侧传播约 100 毫秒，和文字亮芯各自计时。
        if(now-sampled>120) sampled=now-dt;
        while(now-sampled>=17){
            sampled+=17;
            System.arraycopy(history,1,history,0,history.length-1);
            history[6]=before+(level-before)*Math.max(0,1-(now-sampled)/(float)Math.max(1,dt));
        }
        for(int i=0;i<wave.length;i++){
            int distance=Math.abs(i-6);
            float sample=reduced || distance==0?level:history[6-distance];
            wave[i]=(float)Math.pow(Math.max(0,sample-.016f),.74);
        }
        // 声音推动整圈，返字仅在新增时加速。两种信号独立衰减，停录前不依赖中间稿。
        float a=Math.max(0,Math.min(1,(320-(now-voice))/220f));
        float sound=a*a*(3-2*a);
        float t=Math.max(0,Math.min(1,(560-(now-progress))/280f));
        float text=t*t*(3-2*t);
        energy=reduced?0:Math.max(.78f*sound,text);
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
