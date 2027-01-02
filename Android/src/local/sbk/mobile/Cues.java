package local.sbk.mobile;

import android.content.Context;
import android.content.res.AssetFileDescriptor;
import android.media.*;
import android.os.Handler;
import android.os.Looper;
import java.io.*;
import android.view.accessibility.AccessibilityManager;
import java.nio.*;
import java.util.*;

// 仅前台预载。音效不改变音量、焦点或路由，未加载完成就跳过，绝不补响。
final class Cues {
    private final AudioManager audio;
    private final Context context;
    private final EnumMap<Phone.Cue,Integer> sounds=new EnumMap<>(Phone.Cue.class);
    private final Set<Integer> ready=new HashSet<>();
    private SoundPool player;
    private int playing;
    private int volume=80;
    private final EnumMap<Phone.Cue,Float> boost=new EnumMap<>(Phone.Cue.class);
    void volume(int percent){ volume=Math.max(0,Math.min(100,percent)); }

    // 只调播放副本，原始 WAV 不落入可分享目录。先解除文件名，再向私有描述符写入。
    private int load(Phone.Cue cue,AssetFileDescriptor file) throws IOException {
        float gain;
        switch(cue){
            case START: case LOCAL: case COPIED: gain=2.2f;break;
            case VERIFIED: gain=2.6f;break;
            case CANCEL: gain=3.6f;break;
            case NETWORK: gain=1.6f;break;
            case CHECK: gain=1.9f;break;
            default: gain=1.45f;
        }
        if(file.getLength()<46 || file.getLength()>256*1024) throw new IOException();
        byte[] bytes=new byte[(int)file.getLength()];
        try(DataInputStream input=new DataInputStream(file.createInputStream())){ input.readFully(bytes); }
        ByteBuffer data=ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN);
        if(data.getShort(34)!=16 || data.getInt(36)!=0x61746164 || data.getInt(40)!=bytes.length-44) throw new IOException();
        int peak=1;
        for(int i=44;i<bytes.length;i+=2) peak=Math.max(peak,Math.abs(data.getShort(i)));
        gain=Math.min(gain,27000f/peak);
        boost.put(cue,gain);
        for(int i=44;i<bytes.length;i+=2) data.putShort(i,(short)Math.round(data.getShort(i)*gain));
        File temp=File.createTempFile("cue",".wav",context.getCacheDir());
        try(RandomAccessFile audioFile=new RandomAccessFile(temp,"rw")){
            if(!temp.delete()) throw new IOException();
            audioFile.write(bytes);
            return player.load(audioFile.getFD(),0,bytes.length,1);
        }finally{ if(temp.exists()) temp.delete(); }
    }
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
                    sounds.put(cue,load(cue,file));
                }
            }
        } catch(IOException | RuntimeException ignored){ close(); }
    }
    void silence(){
        if(player!=null && playing!=0) player.stop(playing);
        playing=0;
    }
    void play(Phone.Cue cue){ play(cue,false); }
    void preview(){ play(Phone.Cue.START,true); }
    private void play(Phone.Cue cue,boolean preview){
        silence();
        Integer sample=sounds.get(cue==Phone.Cue.HELD?Phone.Cue.CHECK:cue);
        if(player==null || sample==null || !ready.contains(sample)) return;
        try {
            if(audio.getRingerMode()!=AudioManager.RINGER_MODE_NORMAL || audio.isStreamMute(AudioManager.STREAM_SYSTEM)) return;
            if(volume==0) return;
            float gain=volume/100f;
            AccessibilityManager reader=context.getSystemService(AccessibilityManager.class);
            if(reader!=null && reader.isTouchExplorationEnabled())
                gain=Math.min(gain,.4f/boost.get(cue==Phone.Cue.HELD?Phone.Cue.CHECK:cue));
            if(preview) gain*=.68f;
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
