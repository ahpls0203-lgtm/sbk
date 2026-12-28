package local.sbk.mobile;

import android.content.ContentResolver;
import android.graphics.Bitmap;
import android.graphics.ColorSpace;
import android.graphics.ImageDecoder;
import android.net.Uri;
import java.io.*;
import java.nio.ByteBuffer;
import java.util.concurrent.*;
import java.util.function.Consumer;

// 不请求相册读取权限。单任务、不排队，避免慢内容提供方和迟到回调堆积。
final class ClipImage {
    private static final int LIMIT=4*1024*1024;
    private static final ThreadPoolExecutor worker=new ThreadPoolExecutor(0,1,8,TimeUnit.SECONDS,
            new SynchronousQueue<>(),r->new Thread(r,"voicepen-image"));
    private volatile InputStream stream;
    private volatile boolean cancelled;
    private static final class Limited extends ByteArrayOutputStream {
        @Override public void write(byte[] data,int start,int length){
            if(length>LIMIT-count) throw new IllegalArgumentException();
            super.write(data,start,length);
        }
        @Override public void write(int value){
            if(count>=LIMIT) throw new IllegalArgumentException();
            super.write(value);
        }
    }
    void cancel(){
        cancelled=true;
        InputStream input=stream;
        if(input!=null) new Thread(()->{
            try{ input.close(); }catch(IOException|RuntimeException ignored){}
        },"voicepen-image-close").start();
    }
    boolean read(ContentResolver resolver,Uri uri,Consumer<byte[]> completion){
        if(uri==null || !"content".equals(uri.getScheme()) || uri.getAuthority()==null || uri.getAuthority().isEmpty()) return false;
        try {
            worker.execute(()->{
                byte[] result=null;
                try(InputStream input=resolver.openInputStream(uri)){
                    stream=input;
                    if(input==null || cancelled) return;
                    Limited source=new Limited();
                    byte[] block=new byte[16384];
                    int count;
                    while(!cancelled && (count=input.read(block))>0) source.write(block,0,count);
                    if(!cancelled) result=normalize(source.toByteArray());
                } catch(IOException|RuntimeException ignored){ }
                finally {
                    stream=null;
                    if(!cancelled) completion.accept(result);
                }
            });
            return true;
        } catch(RejectedExecutionException busy){return false;}
    }
    private static byte[] normalize(byte[] data) throws IOException {
        if(data.length<8 || !((data[0]==(byte)137 && data[1]==80 && data[2]==78 && data[3]==71) ||
                (data[0]==(byte)255 && data[1]==(byte)216 && data[2]==(byte)255))) throw new IOException();
        ImageDecoder.Source src=ImageDecoder.createSource(ByteBuffer.wrap(data));
        Bitmap bitmap=ImageDecoder.decodeBitmap(src,(decoder,info,source)->{
            int w=info.getSize().getWidth(),h=info.getSize().getHeight();
            String mime=info.getMimeType();
            if(w<1 || h<1 || w>4096 || h>4096 || (long)w*h>4194304L || info.isAnimated() ||
                !("image/png".equals(mime) || "image/jpeg".equals(mime))) throw new IllegalArgumentException();
            decoder.setAllocator(ImageDecoder.ALLOCATOR_SOFTWARE);
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB));
        });
        try {
            Limited png=new Limited();
            if(!bitmap.compress(Bitmap.CompressFormat.PNG,100,png)) throw new IOException();
            return png.toByteArray();
        } finally { bitmap.recycle(); }
    }
}
