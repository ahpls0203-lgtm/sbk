package local.sbk.mobile;

import android.content.Context;
import android.content.res.AssetFileDescriptor;
import android.media.*;
import android.os.Handler;
import android.os.Looper;
import java.io.IOException;
import java.util.*;

// 仅前台预载。音效不改变音量、焦点或路由，未加载完成就跳过，绝不补响。
final class Cues {
    private final AudioManager audio;
    private final Context context;
    private final EnumMap<Phone.Cue,Integer> sounds=new EnumMap<>(Phone.Cue.class);
    private final Set<Integer> ready=new HashSet<>();
    private SoundPool player;
    private int playing;
    private boolean watching;
    private final AudioDeviceCallback devices=new AudioDeviceCallback(){
        @Override public void onAudioDevicesRemoved(AudioDeviceInfo[] devices){ silence(); }
        @Override public void onAudioDevicesAdded(AudioDeviceInfo[] devices){ silence(); }
    };
    Cues(Context context){
        this.context=context;
        audio=context.getSystemService(AudioManager.class);
    }
    void prepare(){
        if(player!=null || audio==null) return;
        try {
            AudioAttributes attributes=new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build();
            player=new SoundPool.Builder().setMaxStreams(1).setAudioAttributes(attributes).build();
            audio.registerAudioDeviceCallback(devices,new Handler(Looper.getMainLooper()));
            watching=true;
            player.setOnLoadCompleteListener((pool,id,status)->{
                if(pool==player && status==0) ready.add(id);
            });
            for(Phone.Cue cue:Phone.Cue.values()){
                if(cue==Phone.Cue.HELD) continue;
                String name=cue.name().toLowerCase(Locale.ROOT);
                try(AssetFileDescriptor file=context.getAssets().openFd("Tones/"+name+".wav")){
                    sounds.put(cue,player.load(file,1));
                }
            }
        } catch(IOException | RuntimeException ignored){ close(); }
    }
    void silence(){
        if(player!=null && playing!=0) player.stop(playing);
        playing=0;
    }
    void play(Phone.Cue cue){
        silence();
        Integer sample=sounds.get(cue==Phone.Cue.HELD?Phone.Cue.CHECK:cue);
        if(player==null || sample==null || !ready.contains(sample)) return;
        try {
            if(audio.getRingerMode()!=AudioManager.RINGER_MODE_NORMAL || audio.isStreamMute(AudioManager.STREAM_SYSTEM)) return;
            float gain=(cue==Phone.Cue.START || cue==Phone.Cue.LOCAL)?.60f:.82f;
            playing=player.play(sample,gain,gain,1,0,1);
        } catch(RuntimeException ignored){ close(); }
    }
    void close(){
        if(watching){ audio.unregisterAudioDeviceCallback(devices); watching=false; }
        if(player!=null){ player.release(); player=null; }
        sounds.clear();
        ready.clear();
        playing=0;
    }
}
