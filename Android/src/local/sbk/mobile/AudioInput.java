package local.sbk.mobile;

import android.media.*;
import android.os.*;
import java.util.Arrays;
import java.util.concurrent.atomic.AtomicBoolean;

final class AudioInput implements Capture {
    private final Handler ui=new Handler(Looper.getMainLooper());
    private volatile AtomicBoolean active;
    private AudioRecord recorder;
    private boolean intercepted;

    @Override public synchronized boolean start(String id,Link link,Listener listener) {
        if (active!=null || link.status()!=Link.Status.READY) return false;
        intercepted=false;
        int min=AudioRecord.getMinBufferSize(16000,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT);
        if(min<=0) return false;
        try {
            recorder=new AudioRecord.Builder().setAudioSource(MediaRecorder.AudioSource.VOICE_RECOGNITION)
                    .setAudioFormat(new AudioFormat.Builder().setSampleRate(16000)
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_IN_MONO).build())
                    .setBufferSizeInBytes(Math.max(min*2,6400)).build();
            recorder.startRecording();
            if (recorder.getRecordingState()!=AudioRecord.RECORDSTATE_RECORDING) { stop(); return false; }
            AtomicBoolean token=new AtomicBoolean(true);
            active=token;
            AudioRecord source=recorder;
            new Thread(()->pump(source,token,id,link,listener),"voicepen-pcm").start();
            return true;
        } catch(RuntimeException e){ stop(); return false; }
    }
    private void pump(AudioRecord source,AtomicBoolean token,String id,Link link,Listener listener) {
        android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO);
        byte[] block=new byte[1280];
        long seq=0;
        try {
            while(token.get()){
                int count=source.read(block,0,block.length,AudioRecord.READ_BLOCKING);
                if(!token.get()) return;
                if(count<=0 || (count&1)!=0) break;
                if(seq%5==0 && silenced()) break;
                double energy=0;
                for(int i=0;i<count;i+=2){
                    int sample=(block[i]&255)|(block[i+1]<<8);
                    energy+=(double)sample*sample;
                }
                float rms=(float)Math.sqrt(energy/(count/2));
                float volume=(float)Math.max(0,Math.min(1,(20*Math.log10(Math.max(1,rms)/32768.0)+54)/53));
                synchronized(this){
                    if(!token.get() || !link.audio(id,seq++,Arrays.copyOf(block,count))) break;
                }
                ui.post(()->{ if(token.get()) listener.level(volume); });
            }
        } catch(RuntimeException e){ /* 交由主线程统一标记中断并释放。 */ }
        if(token.get()) ui.post(()->{ if(token.get()) listener.failed(); });
    }
    @Override public synchronized boolean silenced(){
        if(recorder==null || intercepted) return true;
        try {
            AudioRecordingConfiguration config=recorder.getActiveRecordingConfiguration();
            intercepted=config!=null && config.isClientSilenced();
        } catch(RuntimeException ex){ intercepted=true; }
        return intercepted;
    }
    @Override public synchronized void stop() {
        if(active!=null) active.set(false);
        active=null;
        if(recorder!=null){
            try { recorder.stop(); } catch(IllegalStateException ignored){ }
            recorder.release();
            recorder=null;
        }
    }
}
