package local.sbk.mobile;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.media.*;
import android.os.*;
import android.telephony.TelephonyCallback;
import android.telephony.TelephonyManager;
import java.util.Arrays;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

final class AudioInput implements Capture {
    // 全进程串行开关麦。UI 只撤销本轮资格，录音线程独占 read、stop、release。
    private static final ExecutorService worker=Executors.newSingleThreadExecutor(r->new Thread(r,"voicepen-pcm"));
    private final Handler ui=new Handler(Looper.getMainLooper());
    private final Context context;
    private final java.util.function.Function<AudioRecord,AudioDeviceInfo> inputRoute;
    private volatile Round active;
    AudioInput(Context app){ this(app,AudioRecord::getRoutedDevice); }
    AudioInput(Context app,java.util.function.Function<AudioRecord,AudioDeviceInfo> route){
        context=app.getApplicationContext();
        inputRoute=route;
    }
    private static final class Round {
        volatile boolean interrupted,heard;
    }
    private static final class Calls extends TelephonyCallback implements TelephonyCallback.CallStateListener {
        final Round round;
        Calls(Round r){round=r;}
        @Override public void onCallStateChanged(int state){
            if(state!=TelephonyManager.CALL_STATE_IDLE) round.interrupted=true;
        }
    }
    @Override public boolean start(String id,Link link,Listener listener) {
        if(active!=null || link.status()!=Link.Status.READY) return false;
        Round r=new Round();
        active=r;
        worker.execute(()->pump(r,id,link,listener));
        return true;
    }
    private boolean live(Round r){return active==r && !r.interrupted;}
    private static boolean inCall(int mode){
        return mode==AudioManager.MODE_IN_CALL || mode==AudioManager.MODE_RINGTONE ||
                mode==AudioManager.MODE_IN_COMMUNICATION || mode==AudioManager.MODE_CALL_SCREENING;
    }
    private static boolean headset(AudioDeviceInfo device){
        return device!=null && (device.getType()==AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                device.getType()==AudioDeviceInfo.TYPE_BLE_HEADSET);
    }
    private static final long ROUTE_WAIT=800, CHECK_INTERVAL=400;
    private static void release(AudioRecord source){
        if(source==null) return;
        try {source.stop();} catch(RuntimeException ignored){}
        try {source.release();} catch(RuntimeException ignored){}
    }
    private static void clearRoute(AudioManager manager){
        try {manager.clearCommunicationDevice();} catch(RuntimeException ignored){}
    }
    private static AudioRecord open(AudioManager manager,int min,AudioDeviceInfo headset,boolean builtIn){
        AudioRecord source=new AudioRecord.Builder()
                .setAudioSource(headset!=null?MediaRecorder.AudioSource.VOICE_COMMUNICATION:
                        MediaRecorder.AudioSource.VOICE_RECOGNITION)
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(16000)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_IN_MONO).build())
                .setBufferSizeInBytes(Math.max(min*2,6400)).build();
        try {
            if(headset!=null || builtIn){
                for(AudioDeviceInfo mic:manager.getDevices(AudioManager.GET_DEVICES_INPUTS)){
                    boolean target=headset==null?mic.getType()==AudioDeviceInfo.TYPE_BUILTIN_MIC:
                            mic.getType()==headset.getType() && mic.getAddress().equals(headset.getAddress());
                    if(!target) continue;
                    if(!source.setPreferredDevice(mic) && headset!=null) throw new IllegalStateException();
                    break;
                }
            }
            source.startRecording();
            if(source.getRecordingState()!=AudioRecord.RECORDSTATE_RECORDING) throw new IllegalStateException();
            return source;
        } catch(RuntimeException e){release(source);throw e;}
    }
    private void pump(Round r,String id,Link link,Listener listener) {
        if(!live(r)) return;
        AudioManager manager=context.getSystemService(AudioManager.class);
        TelephonyManager phone=context.getSystemService(TelephonyManager.class);
        AudioManager.OnModeChangedListener modes=mode->{if(inCall(mode)) r.interrupted=true;};
        AudioFocusRequest focus=new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
                .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ASSISTANT)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                .setWillPauseWhenDucked(true)
                .setOnAudioFocusChangeListener(change->{if(change<0) r.interrupted=true;},ui).build();
        AudioRecord source=null;
        Calls calls=null;
        boolean routed=false,focused=false,watching=false;
        try {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO);
            manager.addOnModeChangedListener(context.getMainExecutor(),modes);
            watching=true;
            if(inCall(manager.getMode())) return;
            if(phone!=null && context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)==PackageManager.PERMISSION_GRANTED){
                calls=new Calls(r);
                phone.registerTelephonyCallback(context.getMainExecutor(),calls);
                if(phone.getCallState()!=TelephonyManager.CALL_STATE_IDLE) return;
            }
            focused=manager.requestAudioFocus(focus)==AudioManager.AUDIOFOCUS_REQUEST_GRANTED;
            if(!focused || !live(r)) return;
            int min=AudioRecord.getMinBufferSize(16000,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT);
            if(min<=0 || !live(r)) return;
            boolean triedHeadset=false;
            try {
                AudioDeviceInfo chosen=manager.getCommunicationDevice();
                if(!headset(chosen)){
                    for(AudioDeviceInfo device:manager.getAvailableCommunicationDevices()){
                        if(headset(device)){chosen=device;break;}
                    }
                }
                if(headset(chosen)){
                    triedHeadset=true;
                    long until=SystemClock.elapsedRealtime()+ROUTE_WAIT;
                    routed=manager.setCommunicationDevice(chosen);
                    while(routed && live(r) && SystemClock.elapsedRealtime()<until){
                        AudioDeviceInfo route=manager.getCommunicationDevice();
                        if(route!=null && route.getId()==chosen.getId()){
                            source=open(manager,min,chosen,false);
                            break;
                        }
                        SystemClock.sleep(20);
                    }
                }
            } catch(RuntimeException ignored){triedHeadset=true;}
            byte[] block=new byte[1280];
            long seq=0,deadline=SystemClock.elapsedRealtime()+1800,checkAt=0;
            int filled=0;
            boolean confirmBuiltIn=false;
            while(live(r)){
                // 仅重开本地音源，保留同一听写请求与连续帧序号。来电、静音抢占和失焦绝不触发降级。
                if(source==null){
                    if(routed){clearRoute(manager);routed=false;}
                    if(!live(r) || inCall(manager.getMode())) return;
                    source=open(manager,min,null,triedHeadset);
                    confirmBuiltIn=triedHeadset;
                    filled=0;checkAt=0;deadline=SystemClock.elapsedRealtime()+1800;
                }
                int n;
                try { n=source.read(block,filled,block.length-filled,AudioRecord.READ_NON_BLOCKING); }
                catch(IllegalStateException disconnected){ n=AudioRecord.ERROR_DEAD_OBJECT; }
                if(!live(r)) return;
                long now=SystemClock.elapsedRealtime();
                if(n<0 || (n==0 && now>deadline)){
                    if(!routed) return;
                    release(source);source=null;continue;
                }
                if((n&1)!=0) return;
                if(n==0){SystemClock.sleep(5);continue;}
                if(now>=checkAt){
                    checkAt=now+CHECK_INTERVAL;
                    AudioRecordingConfiguration config=source.getActiveRecordingConfiguration();
                    if((config!=null && config.isClientSilenced()) || inCall(manager.getMode())) return;
                    if(routed){
                        boolean bluetooth;
                        try { bluetooth=headset(inputRoute.apply(source)); }
                        catch(RuntimeException disconnected){ bluetooth=false; }
                        if(!bluetooth){release(source);source=null;continue;}
                    }else if(confirmBuiltIn){
                        AudioDeviceInfo actual=null;
                        try { actual=inputRoute.apply(source); } catch(RuntimeException ignored){}
                        if(actual!=null && actual.getType()==AudioDeviceInfo.TYPE_BUILTIN_MIC){
                            confirmBuiltIn=false;
                            ui.post(()->{if(live(r)) listener.fallback();});
                        }
                    }
                }
                filled+=n;
                if(filled<block.length && n>=320) continue;
                double energy=0;
                for(int i=0;i<filled;i+=2){
                    int sample=(block[i]&255)|(block[i+1]<<8);
                    energy+=(double)sample*sample;
                }
                float rms=(float)Math.sqrt(energy/(filled/2));
                float volume=(float)Math.max(0,Math.min(1,(20*Math.log10(Math.max(1,rms)/32768.0)+54)/53));
                if(!live(r) || !link.audio(id,seq++,Arrays.copyOf(block,filled))) return;
                r.heard=true;
                deadline=SystemClock.elapsedRealtime()+1800;
                filled=0;
                ui.post(()->{if(live(r)) listener.level(volume);});
            }
        } catch(RuntimeException ex){ /* 统一在 finally 中撤销本轮，错误不含录音或设备信息。 */ }
        finally {
            r.interrupted=true;
            release(source);
            if(routed) clearRoute(manager);
            if(focused) try {manager.abandonAudioFocusRequest(focus);} catch(RuntimeException ignored){}
            if(watching) try {manager.removeOnModeChangedListener(modes);} catch(RuntimeException ignored){}
            if(calls!=null) try {phone.unregisterTelephonyCallback(calls);} catch(RuntimeException ignored){}
            ui.post(()->{if(active==r) listener.failed();});
        }
    }
    @Override public boolean silenced(){ Round r=active; return r==null || r.interrupted || !r.heard; }
    @Override public void stop(){ active=null; }
}
