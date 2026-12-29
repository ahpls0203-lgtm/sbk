package local.sbk.mobile;

import com.google.zxing.BinaryBitmap;
import com.google.zxing.DecodeHintType;
import com.google.zxing.PlanarYUVLuminanceSource;
import com.google.zxing.ReaderException;
import com.google.zxing.common.HybridBinarizer;
import com.google.zxing.qrcode.QRCodeReader;
import java.util.Collections;

// 仅识别像素。邀请格式、站点和身份仍由原入口分别核验。
final class InviteReader {
    private final QRCodeReader reader=new QRCodeReader();
    private static BinaryBitmap bitmap(byte[] y,int w,int h){
        return new BinaryBitmap(new HybridBinarizer(new PlanarYUVLuminanceSource(y,w,h,0,0,w,h,false)));
    }
    String decode(byte[] y,int w,int h,boolean retry)throws ReaderException {
        try {
            return reader.decode(bitmap(y,w,h)).getText();
        } catch(ReaderException first){
            if(!retry) throw first;
            // 输入仅为这一帧连续的亮度副本。原方向未找到时倒向一次，改变定位图形的扫描顺序。
            for(int a=0,b=w*h-1;a<b;a++,b--){
                byte temp=y[a]; y[a]=y[b]; y[b]=temp;
            }
            reader.reset();
            return reader.decode(bitmap(y,w,h),Collections.singletonMap(DecodeHintType.TRY_HARDER,Boolean.TRUE)).getText();
        } finally { reader.reset(); }
    }
}
