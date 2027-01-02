package local.sbk.mobile;

import java.io.*;
import java.nio.file.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.security.spec.ECGenParameterSpec;
import java.util.Arrays;
import java.util.function.BooleanSupplier;

// 仅接受本次回环站和临时身份。沿用正式连接器，绝不写入新的配对。
final class StationChecks implements Direct.Identity {
    private String binding;
    private KeyPair pair;
    public String saved(){return binding;}
    public KeyPair key(boolean fresh){check(!fresh);return pair;}
    public void remember(String value){throw new AssertionError();}
    public void forget(){throw new AssertionError();}
    private static void check(boolean ok){if(!ok) throw new AssertionError();}
    private static void await(BooleanSupplier ready) throws Exception {
        for(int i=0;i<400;i++){ if(ready.getAsBoolean()) return; Thread.sleep(20); }
        throw new AssertionError("等待双端状态超时");
    }
    private static void reject(Stations book,byte[] root,byte[] data) throws Exception {
        try { Stations.install(book,root,data); throw new AssertionError("不应接受清单"); }
        catch(IOException|GeneralSecurityException expected){ }
    }
    public static void main(String[] args) throws Exception {new StationChecks().run(Paths.get(args[0]));}
    private void run(Path dir) throws Exception {
        byte[] key=Stations.publicKey(Files.readAllBytes(dir.resolve("keys/station.pub")));
        byte[] first=Files.readAllBytes(dir.resolve("first.vrsites")), second=Files.readAllBytes(dir.resolve("second.vrsites"));
        Stations one=Stations.install(null,key,first);
        check(one.sites.length==2 && one.index==0 && one.serial==1);
        for(Wire.RelaySite site:one.sites) check(site.host.equals("127.0.0.1"));
        byte[] modified=second.clone(); modified[8]^=1;
        reject(one,key,modified);
        reject(one,new byte[32],second);
        reject(one,key,first);
        reject(null,key,Files.readAllBytes(dir.resolve("expired.vrsites")));
        reject(one,key,Files.readAllBytes(dir.resolve("mismatch.vrsites")));
        reject(one,key,Files.readAllBytes(dir.resolve("duplicate.vrsites")));
        File file=dir.resolve("android-state").toFile();
        one.save(file);
        Stations backup=Stations.load(file).select(1);
        Stations newer=Stations.install(backup,null,second);
        String old=Wire.encode(MessageDigest.getInstance("SHA-256").digest(Files.readAllBytes(dir.resolve("previous.der"))));
        String route=new String(Files.readAllBytes(dir.resolve("test-id")),StandardCharsets.US_ASCII);
        KeyPairGenerator generator=KeyPairGenerator.getInstance("EC");
        generator.initialize(new ECGenParameterSpec("secp256r1"));
        pair=generator.generateKeyPair();
        byte[] pub=pair.getPublic().getEncoded();
        Files.write(dir.resolve("phone-point"),Arrays.copyOfRange(pub,pub.length-65,pub.length));
        await(()->Files.exists(dir.resolve("mac-pin")));
        binding="sbkr1:"+old+":"+route+":"+Wire.encode(Files.readAllBytes(dir.resolve("mac-pin")));
        Direct link=new Direct(this,Runnable::run,one.current());
        try {
            check(link.canRelay() && !link.switchSite(backup.current(),false,()->{throw new AssertionError();}));
            Stations foreign=Stations.install(null,key,Files.readAllBytes(dir.resolve("foreign.vrsites")));
            check(!link.switchSite(foreign.current(),true,()->{throw new AssertionError();}));
            check(Stations.load(file).index==0);
            try { link.switchSite(backup.current(),true,()->{throw new IOException();});throw new AssertionError(); }
            catch(IOException expected){check(Stations.load(file).index==0);}
            System.out.println("PASS 手机验签、异钥、篡改、过期、主机错配、重复叶、忙时、落盘失败与迁移限制");
            for(Stations next:new Stations[]{one,backup,newer}){
                String step=next.serial+"-"+next.index;
                await(()->Files.exists(dir.resolve("station-"+step)));
                if(next!=one) check(link.switchSite(next.current(),true,()->next.save(file)));
                check(Stations.load(file).index==next.index && link.binding().equals(binding));
                link.connect(null);
                await(()->link.status()!=Link.Status.CONNECTING);
                if(link.status()!=Link.Status.READY) throw new AssertionError(link.detail());
                check(link.voiceOnly() && link.engine()==Link.Engine.LOCAL && !link.pointer(Link.Action.COPY,0,0)
                      && !link.beginImage("probe") && !link.send("probe",Link.Source.CLIPBOARD,"test"));
                Files.createFile(dir.resolve("phone-"+step));
                await(link::padAllowed);
                check(!link.beginImage("probe") && !link.send("probe",Link.Source.CLIPBOARD,"test"));
                for(int i=0;i<33;i++) check(link.pointer(Link.Action.MOVE,1,0));
                for(Link.Action action:new Link.Action[]{Link.Action.LEFT_CLICK,Link.Action.RIGHT_CLICK,
                    Link.Action.SCROLL,Link.Action.DOWN,Link.Action.UP,Link.Action.BACKSPACE,Link.Action.COPY,
                    Link.Action.PASTE,Link.Action.DOWN}) check(link.pointer(action,0,action==Link.Action.SCROLL?8:0));
                await(()->!link.padAllowed());
                check(!link.pointer(Link.Action.LEFT_CLICK,0,0));
                Files.createFile(dir.resolve("released-"+step));
            }
            reject(Stations.load(file),null,first);
            await(()->Files.exists(dir.resolve("done")));
            System.out.println("PASS Android 核心主备主三次双层 TLS 与身份挑战，跨网触控单独授权、持久防回滚");
        } finally { link.close(); }
    }
}
