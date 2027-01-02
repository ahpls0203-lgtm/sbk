package local.sbk.mobile;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.*;
import java.util.*;
import org.bouncycastle.math.ec.rfc8032.Ed25519;

// 与 Mac 共用 VRST1 的原始签名范围。公钥只能来自首次独立核准，不接受清单或扫码换根。
final class Stations {
    static final int MAX=100000;
    private final byte[] key,signed;
    final long serial;
    final int index;
    final Wire.RelaySite[] sites;
    Wire.RelaySite current(){return sites[index];}

    static byte[] publicKey(byte[] file) throws IOException {
        if(file.length!=51 || file[50]!=10) throw new IOException();
        String line=new String(file,StandardCharsets.US_ASCII);
        if(!line.startsWith("VRKEY1 ")) throw new IOException();
        byte[] key=Wire.decode(line.substring(7,50),32);
        if(!Ed25519.validatePublicKeyFull(key,0)) throw new IOException();
        return key;
    }
    static String fingerprint(byte[] key) throws GeneralSecurityException {
        StringBuilder out=new StringBuilder();
        for(byte b:MessageDigest.getInstance("SHA-256").digest(key)) out.append(String.format(Locale.ROOT,"%02x",b&255));
        return out.toString();
    }
    private static long positive(String value) throws IOException {
        try {
            long number=Long.parseLong(value);
            if(number>0 && Long.toString(number).equals(value)) return number;
        } catch(NumberFormatException ignored){ }
        throw new IOException();
    }
    private Stations(byte[] root,byte[] file,int selected) throws GeneralSecurityException,IOException {
        if(root.length!=32 || file.length>MAX || file.length<90 || file[file.length-1]!=10) throw new IOException();
        key=root.clone();
        signed=file.clone();
        int offset=signed.length-87;
        byte[] signature=Wire.decode(new String(signed,offset,86,StandardCharsets.US_ASCII),64);
        if(signed[offset-1]!=10 || !Ed25519.verify(signature,0,key,0,signed,0,offset)) throw new SignatureException();
        for(int i=0;i<offset;i++) if(signed[i]!=10 && (signed[i]<32 || signed[i]>126)) throw new IOException();
        String[] lines=new String(signed,0,offset-1,StandardCharsets.US_ASCII).split("\n",-1);
        String[] header=lines[0].split(" ",-1);
        if(lines.length<2 || lines.length>3 || header.length!=4 || !"VRST1".equals(header[0])) throw new IOException();
        serial=positive(header[1]);
        long end=positive(header[2]);
        Set<String> sources=new HashSet<>(), addresses=new HashSet<>(), pins=new HashSet<>();
        if(!header[3].equals("-")) for(String pin:header[3].split(",",-1)){
            Wire.decode(pin,32);
            if(!sources.add(pin) || sources.size()>8) throw new IOException();
        }
        sites=new Wire.RelaySite[lines.length-1];
        if(selected<0 || selected>=sites.length) throw new IOException();
        index=selected;
        byte[][] leaves=new byte[sites.length][];
        String[] hosts=new String[sites.length];
        for(int i=0;i<sites.length;i++){
            String[] pair=lines[i+1].split(" ",-1);
            if(pair.length!=2 || !Wire.validRoute(pair[0]) || !addresses.add(pair[0])) throw new IOException();
            hosts[i]=pair[0];
            try { leaves[i]=Base64.getUrlDecoder().decode(pair[1]); } catch(IllegalArgumentException bad){ throw new IOException(); }
            if(leaves[i].length<256 || leaves[i].length>32768 || !Wire.encode(leaves[i]).equals(pair[1]) ||
                    !pins.add(Wire.encode(MessageDigest.getInstance("SHA-256").digest(leaves[i])))) throw new IOException();
        }
        sources.addAll(pins);
        for(int i=0;i<sites.length;i++) sites[i]=new Wire.RelaySite(hosts[i],leaves[i],end,sources);
    }
    static Stations install(Stations previous,byte[] approved,byte[] file) throws GeneralSecurityException,IOException {
        if(previous!=null && approved!=null && !Arrays.equals(previous.key,approved)) throw new SignatureException();
        byte[] root=previous==null?approved:previous.key;
        if(root==null || root.length!=32 || !Ed25519.validatePublicKeyFull(root,0)) throw new SignatureException();
        Stations next=new Stations(root,file,0);
        if(previous!=null && next.serial<=previous.serial) throw new IOException("版本未递增");
        for(Wire.RelaySite site:next.sites) site.checkCertificate();
        return next;
    }
    Stations select(int selected) throws GeneralSecurityException,IOException {
        Stations next=new Stations(key,signed,selected);
        next.current().checkCertificate();
        return next;
    }

    // 一个原子文件保存公钥、最高版本、索引和原始清单。过期仍读回信任根与版本，不能回落内置站。
    static Stations load(File path) throws IOException,GeneralSecurityException {
        if(Files.notExists(path.toPath())) return null;
        long size=Files.size(path.toPath());
        if(size<=41 || size>MAX+41) throw new IOException();
        ByteBuffer record=ByteBuffer.wrap(Files.readAllBytes(path.toPath()));
        byte[] root=new byte[32], data=new byte[(int)size-41];
        record.get(root);
        long highest=record.getLong();
        int selected=record.get();
        record.get(data);
        Stations book=new Stations(root,data,selected);
        if(book.serial!=highest) throw new IOException();
        return book;
    }
    void save(File path) throws IOException {
        File tmp=File.createTempFile("stations",".new",path.getParentFile());
        try {
            try(FileOutputStream stream=new FileOutputStream(tmp)){
                stream.write(ByteBuffer.allocate(41).put(key).putLong(serial).put((byte)index).array());
                stream.write(signed);
                stream.getFD().sync();
            }
            Files.move(tmp.toPath(),path.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
        } finally { tmp.delete(); }
    }
}
