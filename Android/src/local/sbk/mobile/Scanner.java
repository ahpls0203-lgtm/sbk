package local.sbk.mobile;

import android.app.*;
import android.content.Context;
import android.graphics.*;
import android.hardware.camera2.*;
import android.media.Image;
import android.media.ImageReader;
import android.os.*;
import android.util.Size;
import android.view.*;
import android.widget.*;
import com.google.zxing.*;
import com.google.zxing.common.HybridBinarizer;
import com.google.zxing.qrcode.QRCodeReader;
import java.nio.ByteBuffer;
import java.util.*;
import java.util.function.Consumer;

// 只在配对框正在显示时使用后置镜头的亮度平面。无文件、相册、网络或后台扫码。
final class Scanner implements TextureView.SurfaceTextureListener {
    private final Activity app;
    private final Consumer<String> completion;
    private final HandlerThread worker=new HandlerThread("voicepen-scan");
    private final TextureView preview;
    private final AlertDialog dialog;
    private Handler queue;
    private volatile boolean stopped;
    private CameraDevice device;
    private ImageReader reader;
    private Surface output;
    private final QRCodeReader decoder=new QRCodeReader();
    Scanner(Activity app,boolean dark,Consumer<String> completion){
        this.app=app;
        this.completion=completion;
        preview=new TextureView(app);
        int side=(int)Math.min(320*app.getResources().getDisplayMetrics().density,
                app.getResources().getDisplayMetrics().widthPixels*.8);
        FrameLayout shell=new FrameLayout(app);
        shell.addView(preview,new FrameLayout.LayoutParams(side,side,Gravity.CENTER));
        dialog=new AlertDialog.Builder(app,dark?android.R.style.Theme_Material_Dialog_Alert:
                android.R.style.Theme_Material_Light_Dialog_Alert)
                .setTitle("扫描 Mac 配对码").setView(shell).setNegativeButton("取消",null).create();
        dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        dialog.setOnDismissListener(d->stop());
    }
    void show(){
        worker.start();
        queue=new Handler(worker.getLooper());
        preview.setSurfaceTextureListener(this);
        dialog.show();
    }
    void close(){ stop(); dialog.dismiss(); }
    private void stop(){
        if(stopped) return;
        stopped=true;
        queue.post(()->{
            if(device!=null) device.close();
            if(reader!=null) reader.close();
            if(output!=null) output.release();
            worker.quitSafely();
        });
    }
    private void finish(String code){
        app.runOnUiThread(()->{
            if(stopped) return;
            close();
            completion.accept(code);
        });
    }
    public void onSurfaceTextureAvailable(SurfaceTexture surface,int width,int height){
        queue.post(()->open(surface));
    }
    public boolean onSurfaceTextureDestroyed(SurfaceTexture surface){ stop(); return true; }
    public void onSurfaceTextureSizeChanged(SurfaceTexture surface,int w,int h){}
    public void onSurfaceTextureUpdated(SurfaceTexture surface){}
    private void open(SurfaceTexture surface){
        if(stopped) return;
        try {
            CameraManager manager=(CameraManager)app.getSystemService(Context.CAMERA_SERVICE);
            for(String id:manager.getCameraIdList()){
                CameraCharacteristics attrs=manager.getCameraCharacteristics(id);
                if(!Integer.valueOf(CameraCharacteristics.LENS_FACING_BACK).equals(attrs.get(CameraCharacteristics.LENS_FACING))) continue;
                android.hardware.camera2.params.StreamConfigurationMap map=attrs.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
                if(map==null) continue;
                List<Size> outputs=Arrays.asList(map.getOutputSizes(SurfaceTexture.class));
                Size size=null;
                for(Size option:map.getOutputSizes(ImageFormat.YUV_420_888)){
                    if(!outputs.contains(option) || option.getWidth()>1280 || option.getHeight()>960) continue;
                    if(size==null || size.getHeight()<option.getHeight()) size=option;
                }
                if(size==null) continue;
                surface.setDefaultBufferSize(size.getWidth(),size.getHeight());
                float ratio=(float)size.getWidth()/size.getHeight();
                app.runOnUiThread(()->{ if(!stopped) preview.setScaleY(ratio); });
                output=new Surface(surface);
                reader=ImageReader.newInstance(size.getWidth(),size.getHeight(),ImageFormat.YUV_420_888,3);
                reader.setOnImageAvailableListener(this::inspect,queue);
                manager.openCamera(id,new CameraDevice.StateCallback(){
                    public void onOpened(CameraDevice camera){
                        if(stopped){ camera.close(); return; }
                        if(!queue.post(()->{ if(stopped) camera.close(); else { device=camera; configure(); } })) camera.close();
                    }
                    public void onDisconnected(CameraDevice camera){ camera.close(); finish(null); }
                    public void onError(CameraDevice camera,int error){ camera.close(); finish(null); }
                },new Handler(Looper.getMainLooper()));
                return;
            }
        } catch(CameraAccessException|RuntimeException ignored){ }
        finish(null);
    }
    @SuppressWarnings("deprecation")
    private void configure(){
        try{
            CaptureRequest.Builder request=device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
            request.addTarget(output);
            request.addTarget(reader.getSurface());
            request.set(CaptureRequest.CONTROL_AF_MODE,CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE);
            device.createCaptureSession(Arrays.asList(output,reader.getSurface()),new CameraCaptureSession.StateCallback(){
                public void onConfigured(CameraCaptureSession session){
                    if(stopped){session.close();return;}
                    try{session.setRepeatingRequest(request.build(),null,queue);}
                    catch(CameraAccessException|RuntimeException ex){finish(null);}
                }
                public void onConfigureFailed(CameraCaptureSession session){finish(null);}
            },queue);
        } catch(CameraAccessException|RuntimeException ex){finish(null);}
    }
    private void inspect(ImageReader source){
        if(stopped) return;
        try(Image image=source.acquireLatestImage()){
            if(image==null) return;
            Image.Plane plane=image.getPlanes()[0];
            ByteBuffer buf=plane.getBuffer();
            int w=image.getWidth(), h=image.getHeight(), stride=plane.getRowStride();
            byte[] bytes=new byte[w*h];
            for(int row=0;row<h;row++){buf.position(row*stride);buf.get(bytes,row*w,w);}
            LuminanceSource y=new PlanarYUVLuminanceSource(bytes,w,h,0,0,w,h,false);
            String code=decoder.decode(new BinaryBitmap(new HybridBinarizer(y))).getText();
            if(code!=null && code.startsWith("sbk1:") && code.length()<160) finish(code);
        } catch(ReaderException ignored){ }
        catch(RuntimeException ex){finish(null);}
        finally {decoder.reset();}
    }
}
