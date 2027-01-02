package local.sbk.mobile;

import java.io.*;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.util.concurrent.*;
import javax.net.ssl.SSLSocket;

// 与 Activity 解耦，桌面互通测试也直接使用这一实现。会话切换时旧队列、旧回调一起作废。
final class Direct implements Link {
    interface Identity {
        String saved();
        KeyPair key(boolean pairing) throws GeneralSecurityException;
        void remember(String address);
        void forget();
        default String relay(){ return ""; }
        default void relay(String record) {}
    }
    static final String RELAY="relay", AUTO="auto";
    static final String UNREGISTERED="线路未登记，请核对线路指纹";
    static final String WAITING="已到跨网站点，等待 Mac 接入（最多 12 秒）";
    static final String NEGOTIATING="已会合，正在核对 Mac 身份";
    static final String ABSENT="暂未等到 Mac，请在 Mac 开启跨网连接";
    static final String SITE_ERROR="跨网站点连接失败，请检查网络或稍后重试";
    private Wire.RelaySite site;
    private final Object relayLane=new Object();
    private String routeId="";
    private final Identity identity;
    private final Executor ui;
    private volatile Session active;
    private Events events;
    private volatile Status state;
    public boolean onlyFinal(){Session owner=active;return owner!=null && (owner.onlyFinal || owner.deferredText);}
    public boolean deferredText(){Session owner=active;return owner!=null && owner.deferredText;}
    private Engine engine=Engine.UNKNOWN;
    private String detail="", route="";
    private boolean closed,connectionError;
    public boolean connectionError(){return connectionError;}
    Direct(Identity identity,Executor ui) { this(identity,ui,null); }
    Direct(Identity identity,Executor ui,Wire.RelaySite site) {
        this.site=site;
        this.identity=identity;
        if(relayOnly()) route=RELAY;
        routeId=routeFor(site);
        this.ui=ui;
        state=identity.saved().isEmpty()?Status.UNPAIRED:Status.OFFLINE;
    }
    private String routeFor(Wire.RelaySite candidate){
        if(candidate==null || !paired()) return "";
        if(relayOnly()){
            try {
                Wire.Peer saved=new Wire.Peer(identity.saved(),false);
                if(candidate.permits(saved.sitePin)) return saved.relayRoute;
            } catch(IOException ignored){ /* 无效的跨网记录只能解除，不能转为同网。 */ }
            return "";
        }
        return candidate.offered(identity.relay());
    }
    interface Commit { void save() throws IOException; }
    // 主线程在最终落盘前再查一次授权和空闲状态。只拆旧会合连接，不触碰本地直连和设备身份。
    boolean pairingInProgress(){ return active!=null && active.pairing; }
    boolean switchSite(Wire.RelaySite next,boolean idle,Commit commit) throws IOException {
        if(closed || !idle || next==null || !next.valid() || pairingInProgress()) return false;
        String id=routeFor(next);
        if(paired() && (relayOnly() || !identity.relay().isEmpty()) && id.isEmpty()) return false;
        commit.save();
        site=next;
        routeId=id;
        if(active!=null && RELAY.equals(active.remote)) disconnect();
        return true;
    }
    public void attach(Events listener){ events=listener; events.status(state); }
    public Status status(){ return state; }
    public Engine engine(){ return state==Status.READY ? engine : Engine.UNKNOWN; }
    String detail(){ return detail; }
    boolean paired(){return !identity.saved().isEmpty();}
    boolean relayOnly(){return identity.saved().startsWith("sbkr1:");}
    String binding(){return identity.saved();}
    String route(){
        Session current=active;
        return current!=null && current.peer.relayOnly() ? RELAY:route;
    }
    boolean canRelay(){ return paired() && !routeId.isEmpty() && hasSite(); }
    boolean hasSite(){ return site!=null && site.valid(); }
    boolean canRetry(){ return !RELAY.equals(route) || canRelay(); }
    public boolean padAllowed(){
        Session connection=active;
        return !voiceOnly() || (connection!=null && !connection.ended && connection.padGrant!=null);
    }
    public boolean voiceOnly(){
        Session connection=active;
        if(connection!=null && connection.peer.relayOnly()) return true;
        if(AUTO.equals(route)) return connection==null || !connection.remote.isEmpty();
        return !route.isEmpty();
    }
    String routeName(){
        if(AUTO.equals(route)) return active==null?"同网优先，跨网备用":voiceOnly()?"跨网备用":"同网直连 · 跨网备用";
        return route.isEmpty()?"同网直连":RELAY.equals(route)?"跨网":"自管远程";
    }
    boolean preferLocal(String mode){
        if(active==null || !active.remote.isEmpty() || state!=Status.READY ||
                !(mode.isEmpty() || (AUTO.equals(mode) && canRelay()))) return false;
        route=mode;
        return true;
    }
    boolean route(String destination){
        if(closed || active!=null || !paired() || relayOnly() || destination==null ||
                ((RELAY.equals(destination) || AUTO.equals(destination)) ? !canRelay() : !destination.isEmpty() && !Wire.validRoute(destination))) return false;
        route=destination;
        return true;
    }
    private void change(Status next,String message){
        if(next!=Status.READY) engine=Engine.UNKNOWN;
        connectionError=next==Status.OFFLINE && !message.isEmpty();
        state=next; detail=message;
        if(!closed && events!=null) events.status(next);
    }
    void connect(String invitation) {
        if(closed || active!=null) return;
        boolean pair=invitation!=null;
        if(pair!=identity.saved().isEmpty()) return;
        Wire.Peer peer;
        try { peer=new Wire.Peer(pair?invitation:identity.saved(),pair); }
        catch(IOException bad){ change(state,pair?"配对码无效，请重新扫描":"地址无效，请解除后重新配对"); return; }
        if(peer.relayOnly()){
            if(!hasSite() || !(pair?site.fingerprint.equals(peer.sitePin):site.permits(peer.sitePin))){
                change(state,!hasSite()?"请导入有效的跨网站点清单":
                        pair?"配对码与当前站点不匹配，请核对两端站点":"配对来源未获当前站点授权");
                return;
            }
            connect(peer,RELAY);
        } else if(!pair && !canRetry()) change(state,"请导入有效的跨网站点清单");
        else connect(peer,pair || AUTO.equals(route)?"":route);
    }
    private void connect(Wire.Peer peer,String destination){
        Session fresh=new Session(peer,destination);
        active=fresh;
        change(Status.CONNECTING,!peer.token.isEmpty()?"正在核对 Mac 身份":
                RELAY.equals(destination)?"正在连接跨网站点":"正在连接 Mac");
        fresh.limitReconnect();
        new Thread(fresh,"voicepen-direct").start();
    }
    void disconnect(){ disconnect(""); }
    void networkChanged(){
        if(paired() && active!=null) disconnect("网络已切换，等待重新连接");
    }
    private void disconnect(String reason){
        Session old=active;
        active=null;
        if(old!=null) old.stop();
        change(identity.saved().isEmpty()?Status.UNPAIRED:Status.OFFLINE,reason);
    }
    void forget(){
        disconnect();
        route="";
        routeId="";
        identity.relay("");
        try { identity.forget(); }
        finally { if(identity.saved().isEmpty()) change(Status.UNPAIRED,"已解除本机配对"); }
    }
    public void close(){ closed=true; disconnect(); events=null; }

    private final class Session implements Runnable {
        private final ArrayBlockingQueue<byte[]> frames=new ArrayBlockingQueue<>(100);
        private final Wire.Peer peer;
        private volatile SSLSocket socket;
        private volatile boolean ended;
        private volatile boolean intentEnabled,editorAware,deferredText,onlyFinal,pairing;
        private volatile Thread pump;
        private volatile String padGrant;
        private java.util.Timer motionTimer;
        private java.util.TimerTask batch;
        private Action motion;
        private float moveX,moveY;
        private long started;
        private synchronized void clearMotion(){
            if(motionTimer!=null) motionTimer.cancel();
            motionTimer=null; batch=null; motion=null;
            moveX=moveY=0;
        }
        private synchronized boolean padFrame(Action action,float x,float y){
            if(ended || active!=this || padGrant==null || state!=Status.READY) return false;
            if(frames.offer(Wire.packet("pad "+action+" "+x+" "+y+" "+padGrant,null))) return true;
            stop();
            return false;
        }
        private synchronized boolean flushMotion(){
            if(batch!=null) batch.cancel();
            batch=null;
            Action action=motion;
            float x=moveX,y=moveY;
            motion=null;moveX=moveY=0;
            if(action==null || System.nanoTime()-started>TimeUnit.MILLISECONDS.toNanos(180)) return true;
            if(Math.abs(x)+Math.abs(y)<.22f) return true;
            return padFrame(action,x,y);
        }
        // 仅合并相邻同类增量。按下、抬起和快捷键是顺序边界，绝不跨会话补发。
        synchronized boolean remotePointer(Action action,float x,float y){
            if(ended || active!=this || padGrant==null) return false;
            if(action==Action.RELEASE_ALL) clearMotion();
            if(motion!=action && !flushMotion()) return false;
            if(action!=Action.MOVE && action!=Action.SCROLL) return padFrame(action,x,y);
            if(Math.abs(moveX+x)>4096 || Math.abs(moveY+y)>4096){
                if(!flushMotion()) return false;
            }
            moveX+=x;moveY+=y;
            if(motion==null){
                motion=action;started=System.nanoTime();
                if(motionTimer==null) motionTimer=new java.util.Timer("voicepen-motion",true);
                batch=new java.util.TimerTask(){
                    @Override public void run(){
                        synchronized(Session.this){ if(batch==this) flushMotion(); }
                    }
                };
                motionTimer.schedule(batch,22);
            }
            return true;
        }
        private volatile long lastRead;
        private final String remote;
        private final boolean tryLocal;
        private final String rendezvous;
        private final Wire.RelaySite endpoint;
        private java.util.Timer limit;
        private java.util.Timer expiry;
        // DNS、建链和握手合计有界。首次扫码仍使用邀请本身的期限。
        void limitReconnect(){
            if(endpoint!=null && endpoint.expires!=Long.MAX_VALUE){
                expiry=new java.util.Timer("voicepen-expiry",true);
                expiry.schedule(new java.util.TimerTask(){
                    @Override public void run(){
                        if(!endpoint.valid()) notifyCurrent(()->disconnect("签名清单已过期，跨网已停止"));
                    }
                },1000,1000);
            }
            if(!RELAY.equals(remote) || !peer.token.isEmpty()) return;
            limit=new java.util.Timer("voicepen-connect",true);
            limit.schedule(new java.util.TimerTask(){
                @Override public void run(){
                    notifyCurrent(()->{
                        if(state==Status.CONNECTING) disconnect(WAITING.equals(detail)?ABSENT:"连接超时，请检查网络并重试");
                    });
                }
            },27000L);
        }
        Session(Wire.Peer peer,String remote){
            this.peer=peer;this.pairing=!peer.token.isEmpty();this.remote=remote;rendezvous=peer.relayOnly()?peer.relayRoute:routeId;
            endpoint=RELAY.equals(remote)?site:null;
            tryLocal=remote.isEmpty() && AUTO.equals(route) && peer.token.isEmpty();
        }
        private InetSocketAddress destination(){
            if(remote.isEmpty()) return new InetSocketAddress(peer.address,peer.port);
            int colon=remote.lastIndexOf(':');
            return new InetSocketAddress(remote.substring(0,colon),Integer.parseInt(remote.substring(colon+1)));
        }
        void stop(){
            if(ended) return;
            ended=true;
            padGrant=null;
            clearMotion();
            if(expiry!=null) expiry.cancel();
            if(limit!=null) limit.cancel();
            frames.clear();
            Thread writer=pump;
            if(writer!=null) writer.interrupt();
            SSLSocket current=socket;
            if(current!=null) new Thread(()->{try{ current.close(); }catch(IOException ignored){}},
                    "voicepen-close").start();
        }
        void notifyCurrent(Runnable callback){
            ui.execute(()->{ if(active==this && !ended && !closed) callback.run(); });
        }
        @Override public void run() {
            // 旧站的 TLS 套接字完全退出后才允许新站拨号，等待不会阻塞界面。
            if(endpoint==null) runConnection();
            else synchronized(relayLane){ runConnection(); }
        }
        private void runConnection() {

            String failure=pairing?"配对未完成，请检查连接或刷新配对码":"无法连接，请检查同网、Mac 开关与配对";
            try {
                KeyPair key;
                synchronized(identity){
                    if(ended || active!=this) return;
                    key=identity.key(pairing);
                }
                if(ended) return;
                boolean relay=RELAY.equals(remote);
                if(relay) failure=SITE_ERROR;
                try(SSLSocket outer=relay?endpoint.open():null){
                    if(relay){
                        socket=outer;
                        if(ended) return;
                        endpoint.join(outer,rendezvous,()->notifyCurrent(()->change(Status.CONNECTING,WAITING)));
                        if(ended) return;
                        failure="已会合，未能完成 Mac 握手，请重试";
                        notifyCurrent(()->change(Status.CONNECTING,NEGOTIATING));
                    }
                    try(SSLSocket channel=Wire.socket(peer,outer)){
                        socket=channel;
                        if(ended) return;
                        if(!relay){
                            if(!remote.isEmpty()) failure="无法连接自管远程，请检查地址、端口和转发服务";
                            InetSocketAddress target=destination();
                            if(ended) return;
                            channel.connect(target,tryLocal?1700:5000);
                            if(tryLocal) channel.setSoTimeout(3200);
                        }
                        failure="Mac 身份未通过核验，请检查线路或重新配对";
                        channel.startHandshake();
                        DataInputStream in=new DataInputStream(channel.getInputStream());
                        OutputStream out=channel.getOutputStream();
                        failure=pairing?"邀请已过期或不可用，请在 Mac 刷新配对码":"Mac 未接受连接，请检查配对和连接开关";
                        Wire hello=new Wire(in);
                        if(!hello.matches("challenge",2)) throw new IOException();
                        editorAware=java.util.Arrays.equals(hello.body,"EDITOR".getBytes(StandardCharsets.US_ASCII));
                        out.write(Wire.proof(peer,key,Wire.decode(hello.fields[1],32)));
                        Wire reply=new Wire(in);
                        if(pairing){
                            if(!reply.matches("wait",2) || !reply.fields[1].matches("[0-9]{6}")) throw new IOException();
                            failure="Mac 未允许配对或确认已超时，请刷新配对码";
                            String code=reply.fields[1];
                            notifyCurrent(()->change(Status.CONNECTING,"请在 Mac 上核对 "+code+" 并允许配对"));
                            if(outer!=null) outer.setSoTimeout(95000);
                            channel.setSoTimeout(95000);
                            reply=new Wire(in);
                        }
                        if(!reply.matches("ready",2) ||
                            !("LOCAL".equals(reply.fields[1]) || "CLOUD".equals(reply.fields[1]))) throw new IOException();
                        Engine negotiated=Engine.valueOf(reply.fields[1]);
                        String header=reply.text();
                        intentEnabled=header.equals("VR1") || header.startsWith("VR1 ");
                        if(pairing && peer.relayOnly()){
                            if(!intentEnabled || ended) throw new IOException();
                            // 首次跨网批准后用已有心跳完成存活确认。没有确认就不落配对信息。
                            out.write(Wire.packet("ping",null));
                            if(outer!=null) outer.setSoTimeout(10000);
                            channel.setSoTimeout(10000);
                            Wire ack=new Wire(in);
                            if(!ack.matches("pong",1) || ack.body.length!=0 || ended) throw new IOException();
                        }
                        if(relay && header.equals("VR1 PAD")) out.write(Wire.packet("pad-ready",null));
                        if(outer!=null) outer.setSoTimeout(7000);
                        channel.setSoTimeout(7000);
                        if(limit!=null) limit.cancel();
                        lastRead=System.nanoTime();
                        pump=new Thread(()->write(out),"voicepen-writer");
                        pump.start();
                        notifyCurrent(()->{
                            if(pairing){
                                identity.remember(peer.saved());
                                pairing=false;
                                if(peer.relayOnly()){ route=RELAY; routeId=peer.relayRoute; }
                            }
                            if(remote.isEmpty() && site!=null){
                                routeId=site.offered(header);
                                identity.relay(routeId.isEmpty()?"":header);
                            }
                            engine=negotiated;
                            change(Status.READY,"已连接 Mac · "+(engine==Engine.LOCAL?"本机中文":"千问云端"));
                        });
                        failure="连接中断，未重新发送";
                        while(!ended){
                            Wire frame=new Wire(in);
                            lastRead=System.nanoTime();
                            receive(frame);
                        }
                    }
                }
            } catch(Wire.RelaySite.Unregistered denied){
                failure=UNREGISTERED;
            } catch(Wire.RelaySite.WaitingExpired timeout){
                failure=ABSENT;
            } catch(IOException|GeneralSecurityException|RuntimeException ignored){
                // 禁止把邀请、正文和密钥材料写入日志。
            } finally {
                stop();
                String message=failure;
                ui.execute(()->{
                    if(active!=this || closed) return;
                    active=null;
                    // 只有尚未就绪的同网尝试可在同一次连接内改走备用。活动会话必须先上报断开、停采保稿。
                    if(tryLocal && state==Status.CONNECTING && AUTO.equals(route) && canRelay()){
                        connect(peer,RELAY);
                        return;
                    }
                    change(identity.saved().isEmpty()?Status.UNPAIRED:Status.OFFLINE,message);
                });
            }
        }
        private void write(OutputStream out){
            try {
                long next=System.nanoTime();
                while(!ended){
                    byte[] data=frames.poll(1250,TimeUnit.MILLISECONDS);
                    if(ended || (endpoint!=null && !endpoint.valid())) break;
                    if(data!=null) out.write(data);
                    long now=System.nanoTime();
                    if(now-lastRead>TimeUnit.SECONDS.toNanos(7)) break;
                    if(now>=next){ out.write(Wire.packet("ping",null)); next=now+TimeUnit.SECONDS.toNanos(2); }
                }
            } catch(IOException|InterruptedException ignored){ }
            finally { stop(); }
        }
        private void receive(Wire frame) throws IOException {
            String[] f=frame.fields;
            if(frame.matches("pong",1)){
                boolean before=onlyFinal, delayed=deferredText;
                deferredText=java.util.Arrays.equals(frame.body,"FINAL".getBytes(StandardCharsets.US_ASCII));
                onlyFinal=deferredText || java.util.Arrays.equals(frame.body,"MESSAGE".getBytes(StandardCharsets.US_ASCII));
                if(before!=onlyFinal || delayed!=deferredText) notifyCurrent(()->events.routeChanged());
                return;
            }
            if(frame.matches("pad-grant",2) && RELAY.equals(remote) && frame.body.length==0){
                if(!f[1].equals("off") && !f[1].matches("[A-Fa-f0-9-]{36}")) throw new IOException();
                synchronized(this){
                    clearMotion();
                    padGrant=f[1].equals("off")?null:f[1];
                }
                notifyCurrent(()->{ if(events!=null) events.routeChanged(); });
                return;
            }
            if(frame.matches("denied",1)){
                notifyCurrent(()->events.padDenied());
                return;
            }
            if(f.length<2) throw new IOException();
            String id=f[1];
            if(frame.matches("part",3) || frame.matches("final",3)){
                long sequence=Long.parseLong(f[2]);
                String value=frame.text();
                notifyCurrent(()->events.transcript(id,sequence,value,f[0].equals("final")));
            } else if(frame.matches("image-ready",2)){
                notifyCurrent(()->events.imageReady(id));
            } else if(frame.matches("polished",2)){
                String value=frame.text();
                notifyCurrent(()->events.refined(id,value));
            } else if(frame.matches("receipt",3)){
                Result result=Result.valueOf(f[2]);
                // 超长附体不可伪装成核验成功所要求的空附体。
                String detail=frame.body.length<=16 ? frame.text() : null;
                notifyCurrent(()->events.delivered(id,result,detail));
            } else if(frame.matches("fail",2)) {
                String reason=frame.body.length<=16 ? frame.text() : "";
                notifyCurrent(()->events.failed(id,reason));
            }
            else throw new IOException();
        }
    }
    private boolean offer(String line,byte[] body) {
        Session connection=active;
        if(connection==null || connection.ended || state!=Status.READY) return false;
        if(connection.endpoint!=null && !connection.endpoint.valid()) return false;
        if(body!=null && body.length>Wire.MAX-512) return false;
        if(connection.frames.offer(Wire.packet(line,body))) return true;
        connection.stop();
        return false;
    }
    private long next;
    private String streaming;
    public synchronized boolean start(String id) {
        streaming=id; next=0;
        return offer("start "+id,null);
    }
    public synchronized boolean audio(String id,long sequence,byte[] pcm) {
        if(!id.equals(streaming) || sequence!=next || pcm.length<2 || pcm.length>1280 || pcm.length%2!=0) return false;
        if(!offer("audio "+id+" "+sequence,pcm)) return false;
        next++;
        return true;
    }
    public boolean finish(String id) { return finish(id,""); }
    public synchronized boolean finish(String id,String intent) {
        if(!id.equals(streaming)) return false;
        streaming=null;
        Session owner=active;
        return offer("finish "+id+" "+next,owner!=null && owner.intentEnabled ? intent.getBytes(StandardCharsets.US_ASCII):null);
    }
    public boolean beginEditing(String id){
        Session owner=active;
        return owner!=null && owner.editorAware && offer("edit "+id,null);
    }
    public synchronized void cancel(String id) {
        if(id.equals(streaming)) streaming=null;
        offer("cancel "+id,null);
    }
    public boolean polish(String id,String original){ return offer("polish "+id,original.getBytes(StandardCharsets.UTF_8)); }
    public boolean send(String id,Source source,String text){
        if(source==Source.CLIPBOARD && voiceOnly()) return false;
        return offer("send "+id+" "+source,text.getBytes(StandardCharsets.UTF_8));
    }
    public boolean beginImage(String id){return !voiceOnly() && offer("image-begin "+id,null);}
    public boolean image(String id,byte[] png){
        if(voiceOnly() || png==null || png.length==0 || png.length>4*1024*1024) return false;
        int seq=0;
        for(int pos=0;pos<png.length;pos+=65536){
            byte[] part=java.util.Arrays.copyOfRange(png,pos,Math.min(pos+65536,png.length));
            if(!offer("image "+id+" "+seq++,part)) return false;
        }
        return offer("image-check "+id+" "+seq,null);
    }
    public boolean commitImage(String id){ return !voiceOnly() && offer("image-commit "+id,null); }
    public boolean pointer(Action action,float dx,float dy){
        Session connection=active;
        if(connection==null || !Float.isFinite(dx) || !Float.isFinite(dy) || Math.abs(dx)>4096 || Math.abs(dy)>4096) return false;
        if(voiceOnly()) return connection.remotePointer(action,dx,dy);
        return offer("pad "+action+" "+dx+" "+dy,null);
    }
}
