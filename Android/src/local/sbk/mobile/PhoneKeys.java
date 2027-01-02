package local.sbk.mobile;

import android.content.*;
import android.security.keystore.*;
import java.security.*;
import java.security.spec.ECGenParameterSpec;
import java.io.IOException;

// 地址和公开证书摘要随应用私有偏好保存。邀请不落盘，手机私钥不离开 AndroidKeyStore。
final class PhoneKeys implements Direct.Identity {
    private static final String ALIAS="local.sbk.mobile.direct";
    private final SharedPreferences prefs;
    PhoneKeys(Context context){ prefs=context.getSharedPreferences("direct",Context.MODE_PRIVATE); }
    public String saved(){ return prefs.getString("peer",""); }
    public void remember(String value){ prefs.edit().remove("relay").putString("peer",value).apply(); }
    public String relay(){ return prefs.getString("relay",""); }
    public void relay(String record){ prefs.edit().putString("relay",record).apply(); }
    private KeyStore store() throws GeneralSecurityException {
        KeyStore keys=KeyStore.getInstance("AndroidKeyStore");
        try{ keys.load(null); }catch(IOException ex){ throw new KeyStoreException(ex); }
        return keys;
    }
    public synchronized KeyPair key(boolean pairing) throws GeneralSecurityException {
        KeyStore keys=store();
        if(pairing){
            KeyPairGenerator generator=KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC,"AndroidKeyStore");
            generator.initialize(new KeyGenParameterSpec.Builder(ALIAS,KeyProperties.PURPOSE_SIGN)
                    .setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_SHA256).build());
            return generator.generateKeyPair();
        }
        PrivateKey key=(PrivateKey)keys.getKey(ALIAS,null);
        if(key==null) throw new KeyStoreException();
        return new KeyPair(keys.getCertificate(ALIAS).getPublicKey(),key);
    }
    public synchronized void forget(){
        try { store().deleteEntry(ALIAS); }
        catch(GeneralSecurityException | RuntimeException ex){ throw new IllegalStateException("未能确认密钥已删除",ex); }
        finally { prefs.edit().remove("peer").remove("relay").apply(); }
    }
}
