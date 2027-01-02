package local.sbk.mobile;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.*;
import java.security.spec.ECGenParameterSpec;
import java.util.*;
import java.util.concurrent.*;

// 父进程只消费匿名管道中的临时配对信息，永不输出身份或邀请。
final class Loop implements Direct.Identity,Link.Events {
    private String address="";
    private KeyPair pair;
    private final BlockingQueue<String> signals=new LinkedBlockingQueue<>();
    private final ExecutorService ui=Executors.newSingleThreadExecutor();
    private final Direct link=new Direct(this,ui);
    private volatile String finalText,preview;
    private volatile int updates;
    public String saved(){ return address; }
    public void remember(String value){address=value;}
    public void forget(){address="";pair=null;}
    public KeyPair key(boolean fresh) throws GeneralSecurityException {
        if(fresh){
            KeyPairGenerator g=KeyPairGenerator.getInstance("EC");
            g.initialize(new ECGenParameterSpec("secp256r1"));
            pair=g.generateKeyPair();
        }
        return pair;
    }
    public void status(Link.Status next){
        if(next==Link.Status.READY) signals.offer("ready");
        if(next!=Link.Status.READY && next!=Link.Status.CONNECTING && !link.detail().isEmpty())
            signals.offer("offline");
    }
    public void transcript(String id,long seq,String value,boolean finished){
        if(!finished){ updates++;return; }
        finalText=value;
        signals.offer("final");
    }
    public void refined(String id,String value){ preview=value; signals.offer("preview"); }
    public void delivered(String id,Link.Result result){signals.offer(result.name());}
    public void imageReady(String id){ signals.offer("image-ready"); }
    public void failed(String id){signals.offer("failed");}
    private void expect(String event) throws Exception {
        String value=signals.poll(24,TimeUnit.SECONDS);
        if(!event.equals(value)) throw new AssertionError("预期 "+event+"，实际 "+value);
    }
    static void check(boolean ok){ if(!ok) throw new AssertionError(); }
    static String id(){return UUID.randomUUID().toString();}
    static void checkJoin() throws IOException {
        String field=Wire.encode(new byte[32]);
        String saved="sbkr1:"+field+":"+field+":"+field;
        String code=saved+":"+Wire.encode(new byte[16]);
        check(code.length()==160 && Wire.validInvitation(code) && !Wire.validInvitation(saved));
        check(!Wire.validInvitation(code+":443") && !Wire.validInvitation(code.replace(field,"example.org")));
        Wire.Peer peer=new Wire.Peer(code,true);
        check(peer.relayOnly() && peer.address==null && peer.saved().equals(saved));
        check(new Wire.Peer(saved,false).token.isEmpty());
        try { Wire.socket(peer); throw new AssertionError("跨网首配不能绕开外层连接"); }
        catch(IOException expected){ }
        catch(GeneralSecurityException wrong){ throw new AssertionError(wrong); }
        Loop isolated=new Loop();
        isolated.link.connect(code);
        check(isolated.link.status()==Link.Status.UNPAIRED && isolated.saved().isEmpty() && isolated.pair==null);
        isolated.address=saved;
        Direct restored=new Direct(isolated,Runnable::run);
        check(restored.voiceOnly() && Direct.RELAY.equals(restored.route()) &&
              !restored.route("") && !restored.route("example.org:38919"));
        isolated.ui.shutdownNow();
        Wire.RelaySite.acceptJoin('+');
        try { Wire.RelaySite.acceptJoin('-'); throw new AssertionError("线路未登记仍进入内层"); }
        catch(Wire.RelaySite.Unregistered expected) { }
        try { Wire.RelaySite.acceptJoin(-1); throw new AssertionError("站点已关闭仍进入内层"); }
        catch(Wire.RelaySite.Unregistered wrong) { throw new AssertionError("旧站点关闭不等于未登记"); }
        catch(IOException expected) { }
    }
    void run() throws Exception {
        checkJoin();
        byte[] audio=Files.readAllBytes(Paths.get(".build/phone.pcm"));
        Process mac=new ProcessBuilder(".build/PhoneLoop").redirectError(ProcessBuilder.Redirect.INHERIT).start();
        try(BufferedReader in=new BufferedReader(new InputStreamReader(mac.getInputStream(),StandardCharsets.UTF_8));
            PrintWriter command=new PrintWriter(mac.getOutputStream(),true)){
            String invite=in.readLine();
            check(invite!=null && invite.startsWith("sbk1:127.0.0.1:"));
            link.attach(this);
            check(!link.route("example.org:38919"));
            check(Wire.validRoute("example.org:38919") && !Wire.validRoute("127.0.0.256:123") &&
                  !Wire.validRoute("https://example.org:38919") && !Wire.validRoute("host.name:0"));
            try {
                new Wire.Peer(invite.replace("127.0.0.1","203.0.113.9"),true);
                throw new AssertionError("不允许公网首配");
            } catch(IOException expected){ }
            String[] fields=invite.split(":");
            String valid=fields[3];
            fields[3]=Wire.encode(new byte[32]);
            link.connect(String.join(":",fields));
            expect("offline");
            check(saved().isEmpty());
            fields[3]=valid;
            fields[4]=Wire.encode(new byte[16]);
            link.connect(String.join(":",fields));
            expect("offline");
            check(saved().isEmpty());
            link.connect(invite);
            expect("ready");
            check(in.readLine().equals("READY") && saved().split(":").length==4);
            check(!link.pairingInProgress());
            check(!link.deferredText());
            for(boolean expected:new boolean[]{true,false}){
                command.println(expected?"DEFER":"STREAM");
                long end=System.nanoTime()+TimeUnit.SECONDS.toNanos(6);
                while(link.deferredText()!=expected && System.nanoTime()<end) Thread.sleep(30);
                check(link.deferredText()==expected);
            }
            for(boolean message:new boolean[]{true,false}){
                command.println(message?"MESSAGE":"STREAM");
                long end=System.nanoTime()+TimeUnit.SECONDS.toNanos(6);
                while(link.onlyFinal()!=message && System.nanoTime()<end) Thread.sleep(30);
                check(link.onlyFinal()==message && !link.deferredText());
            }
            System.out.println("PASS 配对后心跳切换停录成稿和实时返字，原连接保持");
            System.out.println("PASS Java ↔ Swift TLS 1.3，错误证书固定值、错误邀请拒绝，正确邀请与临时身份已配对");
            String job=id();
            check(link.start(job));
            for(int i=0;i<audio.length;i+=1280){
                check(link.audio(job,i/1280,Arrays.copyOfRange(audio,i,Math.min(audio.length,i+1280))));
                Thread.sleep(40);
            }
            check(link.finish(job));
            expect("final");
            check(finalText.contains("星期三") && finalText.contains("公园") && finalText.contains("散步") && updates>0);
            command.println("DRAFT");check("DRAFT".equals(in.readLine()));
            check(link.polish(id(),finalText));
            expect("preview");
            check(!preview.contains(" ，") && preview.contains("公园"));
            command.println("BUSY");check("BUSY".equals(in.readLine()));
            check(link.beginEditing(id()));
            check(link.send(id(),Link.Source.REFINED,preview));
            expect("VERIFIED");
            check(in.readLine().equals("VERIFIED "+preview.getBytes(StandardCharsets.UTF_8).length));
            command.println("BUSY");check("IDLE".equals(in.readLine()));
            System.out.println("PASS 配对态释放、单稿同步、终稿先保留、预览锁站与发送后解锁");
            System.out.println("PASS 合成音频 "+audio.length+" 字节 → 真实本机中文识别 "+updates+" 次更新 → 本机整理预览 → 隔离框读回");
            command.println("MANUAL");check("MANUAL".equals(in.readLine()));
            check(link.send(id(),Link.Source.CLIPBOARD,"https://example.org"));
            expect("MAC_CLIPBOARD");
            check("COPIED".equals(in.readLine()));
            ByteArrayOutputStream bytes=new ByteArrayOutputStream();
            java.awt.image.BufferedImage img=new java.awt.image.BufferedImage(239,187,java.awt.image.BufferedImage.TYPE_INT_RGB);
            Random colors=new Random(31);
            for(int y=0;y<img.getHeight();y++) for(int x=0;x<img.getWidth();x++) img.setRGB(x,y,colors.nextInt());
            check(javax.imageio.ImageIO.write(img,"png",bytes) && bytes.size()>65536);
            String image=id();
            check(link.beginImage(image) && link.image(image,bytes.toByteArray()));
            expect("image-ready");
            check(link.commitImage(image));expect("MAC_CLIPBOARD");
            check("IMAGE 239x187".equals(in.readLine()));
            image=id();
            check(link.beginImage(image) && link.image(image,bytes.toByteArray()));
            expect("image-ready");
            command.println("COPY");check("COPY".equals(in.readLine()));
            check(link.commitImage(image));expect("NEW_COPY");check("PROTECTED".equals(in.readLine()));
            image=id();
            check(link.beginImage(image) && link.image(image,new byte[]{1,2,3}));
            expect("REFUSED");
            System.out.println("PASS 单图分块、确认后专用板读回、保护期间新复制、拒绝无效图像");
            String cancelled=id();
            check(link.start(cancelled));
            link.cancel(cancelled);
            for(Link.Action action:Link.Action.values()){
                if(action==Link.Action.DOWN || action==Link.Action.RELEASE_ALL) continue;
                check(link.pointer(action,1,2));
                check(("PAD "+action).equals(in.readLine()));
            }
            check(link.pointer(Link.Action.DOWN,0,0));
            check("PAD DOWN".equals(in.readLine()));
            link.disconnect();
            check("RELEASE".equals(in.readLine()) && "DISCONNECTED".equals(in.readLine()));
            KeyPair retained=pair;
            key(true);
            link.connect(null); expect("offline");
            pair=retained;
            check(!link.route(Direct.RELAY));
            check(!link.route(Direct.AUTO));
            check(link.route("127.0.0.1:"+fields[2]));
            check(!link.route("abc:70000"));
            link.connect(null); expect("ready");check("READY".equals(in.readLine()));
            check(!link.pointer(Link.Action.COPY,0,0) && !link.beginImage(id()) &&
                  !link.send(id(),Link.Source.CLIPBOARD,"仅限同网"));
            check(link.send(id(),Link.Source.ORIGINAL,"无依据的伪原稿")); expect("failed");
            check(link.polish(id(),"无依据的待润色内容")); expect("failed");
            link.forget();
            check(link.route().isEmpty());
            check(link.status()==Link.Status.UNPAIRED && saved().isEmpty() && pair==null);
            check("DISCONNECTED".equals(in.readLine()));
            link.connect(invite);
            expect("offline");
            check(saved().isEmpty());
            command.println("STOP");
            check(mac.waitFor(10,TimeUnit.SECONDS) && mac.exitValue()==0);
            System.out.println("PASS 手机链接留专用板、触控模拟出口与断线释放、公钥重连与解除、拒绝旧邀请和错身份");
        } finally {
            link.close();
            if(mac.isAlive()) mac.destroy();
            // 会话退出时还会投递最后一次状态。测试线程池须比连接线程活得更久。
            try {
                for(Thread task:Thread.getAllStackTraces().keySet()){
                    if(!task.getName().equals("voicepen-direct")) continue;
                    task.join(10000);
                    check(!task.isAlive());
                }
            } finally {
                ui.shutdown();
                check(ui.awaitTermination(10,TimeUnit.SECONDS));
            }
        }
    }
    public static void main(String[] args) throws Exception {
        // 仅在离线测试进程内生效。后台未捕获异常必须使整轮失败。
        Thread.setDefaultUncaughtExceptionHandler((thread,error)->{
            System.err.println("回环异常 "+thread.getName()+" "+error.getClass().getSimpleName());
            for(StackTraceElement frame:error.getStackTrace()) System.err.println(frame);
            System.exit(1);
        });
        new Loop().run();
    }
}
