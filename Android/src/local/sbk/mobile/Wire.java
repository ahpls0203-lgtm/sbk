package local.sbk.mobile;

import java.io.*;
import java.net.*;
import java.nio.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.security.cert.CertificateException;
import java.security.cert.X509Certificate;
import java.security.interfaces.ECPublicKey;
import java.util.*;
import javax.net.ssl.*;

// 每个 TLS 帧是大端长度、ASCII 控制行和可选原始字节。正文不参与控制行解析。
final class Wire {
    static final int MAX=1024*1024;
    static String encode(byte[] bytes){ return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes); }
    static byte[] decode(String value,int length) throws IOException {
        try {
            byte[] bytes=Base64.getUrlDecoder().decode(value);
            if(bytes.length==length && encode(bytes).equals(value)) return bytes;
        } catch(IllegalArgumentException ignored){ }
        throw new IOException("编码无效");
    }
    static boolean validInvitation(String value) {
        if(value==null || value.length()>192) return false;
        try { new Peer(value,true); return true; } catch(IOException invalid){ return false; }
    }
    static final class Peer {
        final InetAddress address;
        final int port;
        final byte[] pin;
        final String token;
        final String sitePin,relayRoute;
        boolean relayOnly(){return !sitePin.isEmpty();}
        Peer(String invitation,boolean pairing) throws IOException {
            if(invitation==null || invitation.length()>192) throw new IOException("配对码无效");
            String[] parts=invitation.trim().split(":",-1);
            if("sbkr1".equals(parts[0])){
                if(parts.length!=(pairing?5:4)) throw new IOException("跨网配对码不完整");
                sitePin=encode(decode(parts[1],32));
                relayRoute=encode(decode(parts[2],32));
                pin=decode(parts[3],32);
                token=pairing?encode(decode(parts[4],16)):"";
                address=null;
                port=0;
                return;
            }
            sitePin=relayRoute="";
            if(parts.length!=(pairing?5:4) || !"sbk1".equals(parts[0]) || !parts[2].matches("[1-9][0-9]{0,4}"))
                throw new IOException("配对码不完整");
            port=Integer.parseInt(parts[2]);
            if(port<1024 || port>65535) throw new IOException("端口无效");
            String[] octets=parts[1].split("\\.",-1);
            if(octets.length!=4) throw new IOException("请使用本地 IPv4 地址");
            byte[] ip=new byte[4];
            for(int i=0;i<4;i++){
                if(!octets[i].matches("0|[1-9][0-9]{0,2}") || Integer.parseInt(octets[i])>255)
                    throw new IOException("地址无效");
                ip[i]=(byte)Integer.parseInt(octets[i]);
            }
            address=InetAddress.getByAddress(ip);
            if(!(address.isSiteLocalAddress() || address.isLoopbackAddress() ||
                (ip[0]==100 && (ip[1]&0xc0)==64))) throw new IOException("仅支持局域网或私有隧道");
            pin=decode(parts[3],32);
            token=pairing?encode(decode(parts[4],16)):"";
        }
        String saved() {
            if(relayOnly()) return "sbkr1:"+sitePin+":"+relayRoute+":"+encode(pin);
            return "sbk1:"+address.getHostAddress()+":"+port+":"+encode(pin);
        }
    }

    // 远程配置仅改变 TCP 目的地。扫码、手动邀请和已固定的 Mac 证书完全独立。
    static boolean validRoute(String value){
        if(value==null || value.length()>260) return false;
        int colon=value.indexOf(':');
        if(colon<1 || colon>253 || value.lastIndexOf(':')!=colon) return false;
        String host=value.substring(0,colon),port=value.substring(colon+1);
        if(!port.matches("[1-9][0-9]{0,4}") || Integer.parseInt(port)>65535) return false;
        String[] labels=host.split("\\.",-1);
        if(host.matches("[0-9.]+")){
            if(labels.length!=4) return false;
            for(String label:labels){
                if(!label.matches("0|[1-9][0-9]{0,2}") || Integer.parseInt(label)>255) return false;
            }
            int first=Integer.parseInt(labels[0]);
            return first>0 && first<224;
        }
        if(labels.length<2 || !labels[labels.length-1].matches("[a-zA-Z][a-zA-Z0-9-]*")) return false;
        for(String label:labels){
            if(!label.matches("[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?")) return false;
        }
        return true;
    }
    static final class Pinned implements X509TrustManager {
        final byte[] pin;
        Pinned(Peer peer){ pin=peer.pin.clone(); }
        public X509Certificate[] getAcceptedIssuers(){ return new X509Certificate[0]; }
        public void checkClientTrusted(X509Certificate[] chain,String type) throws CertificateException {
            throw new CertificateException();
        }
        public void checkServerTrusted(X509Certificate[] chain,String type) throws CertificateException {
            if(chain==null || chain.length!=1 || chain[0]==null) throw new CertificateException();
            X509Certificate cert=chain[0];
            try {
                cert.checkValidity();
                if(!MessageDigest.isEqual(pin,MessageDigest.getInstance("SHA-256").digest(cert.getEncoded())))
                    throw new CertificateException();
                cert.verify(cert.getPublicKey());
            } catch(GeneralSecurityException ex){ throw new CertificateException("Mac 身份不符",ex); }
        }
    }
    // 内置站点和签名站点都固定叶证书。同网对端只能下发相遇号。
    static final class RelaySite {
        final String host, fingerprint;
        final int port;
        private final X509Certificate leaf;
        final long expires;
        private final Set<String> authorized;
        RelaySite(String endpoint,byte[] der) throws GeneralSecurityException,IOException {
            this(endpoint,der,Long.MAX_VALUE,Collections.emptySet());
        }
        RelaySite(String endpoint,byte[] der,long expires,Set<String> authorized) throws GeneralSecurityException,IOException {
            this.expires=expires;
            this.authorized=Collections.unmodifiableSet(new HashSet<>(authorized));
            String line=endpoint.replaceFirst("\\r?\\n\\z","");
            if(!(validRoute(line) || line.matches("localhost:[1-9][0-9]{0,4}")) ||
                    !line.equals(line.toLowerCase(Locale.ROOT)) || der.length==0 || der.length>65536) throw new IOException();
            int colon=line.indexOf(':');
            host=line.substring(0,colon);
            port=Integer.parseInt(line.substring(colon+1));
            if(port>65535) throw new IOException();
            leaf=(X509Certificate)java.security.cert.CertificateFactory.getInstance("X.509")
                    .generateCertificate(new ByteArrayInputStream(der));
            if(!Arrays.equals(der,leaf.getEncoded())) throw new CertificateException();
            fingerprint=encode(MessageDigest.getInstance("SHA-256").digest(der));
        }
        boolean valid(){ return expires>System.currentTimeMillis()/1000; }
        boolean permits(String original){ return valid() && (fingerprint.equals(original) || authorized.contains(original)); }
        String offered(String header) {
            String[] f=header.split(" ",-1);
            if(f.length==3 && f[0].equals("VR1") && permits(f[1])){
                try { decode(f[2],32); return f[2]; } catch(IOException ignored){}
            }
            return "";
        }
        SSLSocket open() throws GeneralSecurityException,IOException {
            KeyStore anchors=KeyStore.getInstance(KeyStore.getDefaultType());
            anchors.load(null,null);
            anchors.setCertificateEntry("relay",leaf);
            TrustManagerFactory factory=TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
            factory.init(anchors);
            SSLContext context=SSLContext.getInstance("TLS");
            context.init(null,factory.getTrustManagers(),null);
            SSLSocket socket=(SSLSocket)context.getSocketFactory().createSocket();
            SSLParameters parameters=socket.getSSLParameters();
            parameters.setEndpointIdentificationAlgorithm("HTTPS");
            socket.setSSLParameters(parameters);
            socket.setEnabledProtocols(new String[]{"TLSv1.3"});
            socket.setSoTimeout(8000);
            socket.setTcpNoDelay(true);
            return socket;
        }
        static final class Unregistered extends IOException {
            private static final long serialVersionUID=1L;
        }
        static final class WaitingExpired extends IOException {
            private static final long serialVersionUID=1L;
        }
        static void acceptJoin(int answer) throws IOException {
            if(answer=='-') throw new Unregistered();
            if(answer!='+') throw new IOException();
        }
        void checkCertificate() throws CertificateException {
            if(!valid()) throw new CertificateException();
            leaf.checkValidity();
            if(expires!=Long.MAX_VALUE || !authorized.isEmpty()){
                List<String> usage=leaf.getExtendedKeyUsage();
                if(usage==null || !usage.contains("1.3.6.1.5.5.7.3.1")) throw new CertificateException();
            }
            // 自签叶作为锚时也显式核对 SAN，不接受 CN 猜测或其它域名。
            boolean matched=false;
            Collection<List<?>> names=leaf.getSubjectAlternativeNames();
            if(names!=null) for(List<?> name:names){
                int type=host.matches("[0-9.]+") ? 7:2;
                if(name.size()>=2 && Integer.valueOf(type).equals(name.get(0)) && host.equalsIgnoreCase(String.valueOf(name.get(1)))) matched=true;
            }
            if(!matched) throw new CertificateException();
        }
        void join(SSLSocket outer,String route,Runnable waiting) throws IOException,GeneralSecurityException {
            decode(route,32);
            if(!valid()) throw new CertificateException();
            outer.connect(new InetSocketAddress(host,port),5000);
            outer.startHandshake();
            checkCertificate();
            if(!leaf.equals(outer.getSession().getPeerCertificates()[0])) throw new CertificateException();
            OutputStream output=outer.getOutputStream();
            output.write(("VR1 P "+route+"\n").getBytes(StandardCharsets.US_ASCII));
            output.flush();
            // 已核验站点，尚未收到会合确认。这里只限等待另一端，不能截短用户核对数字的时间。
            waiting.run();
            outer.setSoTimeout(12000);
            try { acceptJoin(outer.getInputStream().read()); }
            catch(java.net.SocketTimeoutException timeout){throw new WaitingExpired();}
            outer.setSoTimeout(7000);
        }
    }
    static SSLSocket socket(Peer peer) throws GeneralSecurityException,IOException {
        return socket(peer,null);
    }
    static SSLSocket socket(Peer peer,SSLSocket outer) throws GeneralSecurityException,IOException {
        if(peer.relayOnly() && outer==null) throw new IOException("跨网配对仅限预置站点");
        SSLContext tls=SSLContext.getInstance("TLS");
        tls.init(null,new TrustManager[]{new Pinned(peer)},null);
        SSLSocket socket=(SSLSocket)(outer==null ? tls.getSocketFactory().createSocket() :
                tls.getSocketFactory().createSocket(outer,peer.relayOnly()?outer.getInetAddress().getHostAddress():
                        peer.address.getHostAddress(),peer.relayOnly()?outer.getPort():peer.port,true));
        socket.setEnabledProtocols(new String[]{"TLSv1.3"});
        socket.setSoTimeout(7000);
        socket.setTcpNoDelay(true);
        return socket;
    }
    static byte[] proof(Peer peer,KeyPair mobile,byte[] nonce) throws GeneralSecurityException {
        // 只签本次配对协议的随机挑战，私钥留在手机。
        Signature sign=Signature.getInstance("SHA256withECDSA");
        sign.initSign(mobile.getPrivate());
        sign.update("sbk1-client".getBytes(StandardCharsets.US_ASCII));
        sign.update(peer.pin);
        sign.update(nonce);
        byte[] point=ByteBuffer.allocate(65).put((byte)4).array();
        java.security.spec.ECPoint w=((ECPublicKey)mobile.getPublic()).getW();
        int offset=1;
        for(byte[] coord:new byte[][]{w.getAffineX().toByteArray(),w.getAffineY().toByteArray()}){
            int n=Math.min(coord.length,32);
            System.arraycopy(coord,coord.length-n,point,offset+32-n,n);
            offset+=32;
        }
        String op=peer.token.isEmpty()?"auth":"pair";
        String tail=peer.token.isEmpty()?"":" "+peer.token;
        return packet(op+" "+encode(point)+" "+encode(sign.sign())+tail,null);
    }
    static byte[] packet(String line,byte[] body){
        byte[] head=(line+"\n").getBytes(StandardCharsets.US_ASCII);
        int size=head.length+(body==null?0:body.length);
        if(head.length>512 || size>MAX) throw new IllegalArgumentException();
        ByteBuffer out=ByteBuffer.allocate(size+4).putInt(size).put(head);
        if(body!=null) out.put(body);
        return out.array();
    }
    final String[] fields;
    final byte[] body;
    Wire(DataInputStream input) throws IOException {
        int size=input.readInt();
        if(size<2 || size>MAX) throw new IOException();
        byte[] data=new byte[size];
        input.readFully(data);
        int end=0;
        while(end<size && data[end]!='\n'){
            if(end>=511 || data[end]<32 || data[end]>126) throw new IOException();
            end++;
        }
        if(end==0 || end==size) throw new IOException();
        fields=new String(data,0,end,StandardCharsets.US_ASCII).split(" ",-1);
        body=Arrays.copyOfRange(data,end+1,size);
    }
    boolean matches(String op,int n){ return fields.length==n && fields[0].equals(op); }
    String text() throws IOException {
        return StandardCharsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(body)).toString();
    }
}
