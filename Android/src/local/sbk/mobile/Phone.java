package local.sbk.mobile;

import java.util.UUID;

// 仅在主线程推进。一次听写使用一个会话号，每次投递另有独立回执号。
final class Phone implements Link.Events {
    enum Mode { IDLE, RECORDING, DRAINING, POLISHING, EDITING, PREVIEW, SENDING, PAD }
    enum End { ORIGINAL, EDIT, POLISH }
    enum Cue { START, LOCAL, VERIFIED, COPIED, CHECK, FAILED, NETWORK, CANCEL }
    enum Review {
        NONE("",false), CHECK("先核对 Mac",true), BACKUP("已留 Mac 剪贴板，先核对",true),
        REFUSED("Mac 未写入",false), UNSENT("未发送 · 手机草稿",false);
        final String title;
        final boolean uncertain;
        Review(String title,boolean uncertain){this.title=title;this.uncertain=uncertain;}
    }
    interface UI {
        void update();
        void level(float value);
        void notice(String text);
        default void feedback(Cue cue){}
        void requirePairing();
        default boolean imageAllowed(){ return false; }
        default boolean speechAllowed(){ return true; }
    }
    final Link link;
    private final Capture capture;
    private UI ui;
    private boolean heard;
    void present(UI surface){ ui=surface; ui.update(); }
    boolean receiving(){return mode==Mode.RECORDING && heard;}
    // 悬浮键只接受明确的开录和原文结束。未收到首帧或仍在收尾时，可取消，不能补发。
    void sideTap(){
        if(!ready() || !ui.speechAllowed()) return;
        if(mode==Mode.IDLE) record();
        else if(receiving()) end(End.ORIGINAL);
        else if(mode==Mode.RECORDING || mode==Mode.DRAINING) cancel();
        else if(mode==Mode.SENDING) ui.notice("等待 Mac 回执，请勿重发");
        else if(editing()) ui.notice("请回到言漾 VoxRipple 核对手机草稿");
    }
    Link.Status status=Link.Status.UNPAIRED;
    Mode mode=Mode.IDLE;
    String text="", original="", recovery="";
    Review review=Review.NONE;
    private Review savedReview=Review.NONE;
    String pending;
    private long sequence=-1;
    private End ending;
    private Link.Source sending;
    private boolean closed,imageJob,committed,uploaded;
    Phone(Link link,Capture capture,UI ui) {
        this.link=link;
        this.capture=capture;
        this.ui=ui;
    }
    void attach() { status=link.status(); link.attach(this); ui.update(); }
    boolean ready() { return !closed && status==Link.Status.READY && link.status()==status; }
    boolean editing() { return mode==Mode.EDITING || mode==Mode.PREVIEW; }
    boolean busy() { return mode==Mode.DRAINING || mode==Mode.POLISHING || mode==Mode.SENDING; }
    boolean available() {
        if(ready()) return true;
        ui.requirePairing();
        return false;
    }
    private boolean accepts(String id) { return !closed && pending!=null && pending.equals(id); }
    private void change(Mode next) { mode=next; ui.update(); }
    private static String id() { return UUID.randomUUID().toString(); }
    private static boolean empty(String value) { return value==null || value.trim().isEmpty(); }

    void record() {
        if(mode!=Mode.IDLE || !available() || !ui.speechAllowed()) return;
        heard=false;
        final String id=id();
        pending=id;
        sequence=-1;
        review=Review.NONE;
        original=text="";
        change(Mode.RECORDING);
        if(!link.start(id)) { failed(id); return; }
        if(!accepts(id) || mode!=Mode.RECORDING || !ready()) { failed(id); return; }
        if(!capture.start(id,link,new Capture.Listener(){
            public void level(float value) {
                if(!accepts(id) || mode!=Mode.RECORDING) return;
                if(!ui.speechAllowed()){ Phone.this.failed(id); return; }
                ui.level(value);
                if(!heard && ready()){ heard=true; ui.feedback(link.engine()==Link.Engine.LOCAL?Cue.LOCAL:Cue.START); }
            }
            public void failed(){ Phone.this.failed(id); }
        })) failed(id);
    }
    void end(End choice) {
        if(mode!=Mode.RECORDING) return;
        if(!ui.speechAllowed() || capture.silenced()){ failed(pending); return; }
        capture.stop();
        ending=choice;
        String id=pending;
        change(Mode.DRAINING);
        if(!ready() || !link.finish(id,choice.name())) failed(id);
    }
    @Override public void transcript(String id,long next,String value,boolean complete) {
        if(!accepts(id) || (mode!=Mode.RECORDING && mode!=Mode.DRAINING) || value==null || next<=sequence) return;
        sequence=next;
        if(!complete) {
            if(!text.equals(value)) { text=value; ui.update(); }
            return;
        }
        if(!empty(value)) text=value;
        if(mode!=Mode.DRAINING || empty(value) || !ready() || !ui.speechAllowed()) { failed(id); return; }
        original=text;
        pending=null;
        if(ending==End.EDIT) change(Mode.EDITING);
        else if(ending==End.POLISH) {
            pending=id();
            String job=pending;
            change(Mode.POLISHING);
            if(!link.polish(job,original)) failed(job);
        } else transmit(Link.Source.ORIGINAL,text);
    }
    @Override public void refined(String id,String value) {
        if(!accepts(id) || mode!=Mode.POLISHING) return;
        if(!ready() || empty(value)) { failed(id); return; }
        pending=null;
        text=value;
        change(Mode.PREVIEW);
    }
    void edit(String value) { if(editing()) text=value; }
    void raw() {
        if(mode!=Mode.PREVIEW) return;
        text=original;
        change(Mode.EDITING);
    }
    void confirm() {
        if(!editing() || !available()) return;
        if(empty(text)) { ui.notice("内容为空，未发送"); return; }
        transmit(mode==Mode.PREVIEW?Link.Source.REFINED:Link.Source.EDITED,text);
    }
    void clipboard(String content) {
        if(link.voiceOnly()){ ui.notice("远程仅支持听写"); return; }
        if(mode!=Mode.IDLE || !available()) return;
        if(empty(content)) { ui.notice("剪贴板没有可发送的文字"); return; }
        transmit(Link.Source.CLIPBOARD,content);
    }
    boolean preparingImage(){return mode==Mode.SENDING && imageJob && !committed && pending!=null;}
    String beginImage(){
        if(link.voiceOnly() || mode!=Mode.IDLE || !ready() || !ui.imageAllowed()) return null;
        imageJob=true; committed=uploaded=false;
        pending=id();
        sending=Link.Source.CLIPBOARD;
        change(Mode.SENDING);
        if(!link.beginImage(pending)){ cancelImage("图片未传输"); return null; }
        return pending;
    }
    void image(String id,byte[] png){
        if(!accepts(id) || !preparingImage() || uploaded) return;
        if(!ready() || !ui.imageAllowed()){cancelImage("已取消图片传输"); return;}
        uploaded=true;
        if(!link.image(id,png)) cancelImage("图片未传输");
    }
    @Override public void imageReady(String id){
        if(!accepts(id) || !preparingImage() || !uploaded) return;
        if(!ready() || !ui.imageAllowed()){cancelImage("已取消图片传输"); return;}
        committed=true;
        if(!link.commitImage(id)) failed(id);
    }
    void cancelImage(String reason){
        if(preparingImage()) interrupt(reason);
    }
    private void transmit(Link.Source source,String value) {
        imageJob=false;
        String job=id();
        pending=job;
        sending=source;
        change(Mode.SENDING);
        if(!ready() || !link.send(job,source,value)){
            if(!accepts(job)) return;
            if(source!=Link.Source.CLIPBOARD && !review.uncertain) review=Review.UNSENT;
            interrupt(source==Link.Source.CLIPBOARD?"未发送剪贴内容":"未发送，已保留手机草稿");
            ui.feedback(ready()?Cue.FAILED:Cue.NETWORK);
        }
    }
    @Override public void delivered(String id,Link.Result result) {
        delivered(id,result,"");
    }
    @Override public void delivered(String id,Link.Result result,String detail) {
        if(!accepts(id) || mode!=Mode.SENDING) return;
        pending=null;
        if(imageJob){
            change(Mode.IDLE);
            if(committed && result==Link.Result.MAC_CLIPBOARD) ui.notice("图片已留在 Mac 剪贴板，请按 ⌘V");
            else if(result==Link.Result.NEW_COPY) ui.notice("已保留 Mac 新复制的内容，图片未写入");
            else if(result==Link.Result.REFUSED) ui.notice("Mac 未接收，请检查图片和输入位置");
            else ui.notice("图片留板未确认，请先检查 Mac");
            ui.feedback(committed && result==Link.Result.MAC_CLIPBOARD ? Cue.COPIED :
                    result==Link.Result.UNKNOWN ? Cue.CHECK : Cue.FAILED);
            return;
        }
        // 成功回执只含回执号和 VERIFIED。附带留板或其他矛盾信息时保稿待核对。
        if(result==Link.Result.VERIFIED && !"".equals(detail)){
            result=Link.Result.UNKNOWN;
            detail="";
        }
        if(result==Link.Result.VERIFIED || result==Link.Result.MAC_CLIPBOARD) {
            if(sending!=Link.Source.CLIPBOARD){recovery="";savedReview=Review.NONE;}
            review=Review.NONE;
            original=text="";
            change(Mode.IDLE);
            ui.notice(result==Link.Result.VERIFIED ? "Mac 已核验写入" : "已留在 Mac 剪贴板，请在 Mac 按 ⌘V");
            ui.feedback(result==Link.Result.VERIFIED ? Cue.VERIFIED : Cue.COPIED);
        } else {
            // 仅解释同一回执的固定标记。旧版空回执和未知字段都不能当成已复制。
            boolean uncertain=result==Link.Result.UNKNOWN;
            if(sending!=Link.Source.CLIPBOARD) review=uncertain?
                    ("MAC_CLIPBOARD".equals(detail)?Review.BACKUP:Review.CHECK):Review.REFUSED;
            restore();
            String message;
            if(uncertain && "MAC_CLIPBOARD".equals(detail))
                message="已复制，请先检查 Mac，缺稿再在 Mac 按 ⌘V";
            else if("MAC_DRAFT".equals(detail))
                message=uncertain?"先核对 Mac，草稿可从 Mac 菜单复制":"未写入，草稿可从 Mac 菜单复制";
            else if("NEW_COPY".equals(detail) || result==Link.Result.NEW_COPY)
                message=uncertain?"先核对 Mac，已保留新复制内容":"未写入，已保留 Mac 新复制内容";
            else message=uncertain?"结果未核验，请先检查 Mac，未重发":
                    editing()?"Mac 未接收，已保留手机草稿":"Mac 未接收";
            ui.notice(message);
            ui.feedback(uncertain?Cue.CHECK:Cue.FAILED);
        }
    }
    private void restore() {
        if(mode==Mode.SENDING && sending==Link.Source.CLIPBOARD) { change(Mode.IDLE); return; }
        if(empty(original)) original=text;
        change(empty(text)?Mode.IDLE:Mode.EDITING);
    }
    private void interrupt(String reason) {
        if(mode!=Mode.SENDING && !empty(text)) review=Review.UNSENT;
        String stale=pending;
        pending=null;
        capture.stop();
        if(stale!=null && (mode!=Mode.SENDING || imageJob && !committed)) link.cancel(stale);
        restore();
        ui.notice(reason);
    }
    @Override public void failed(String id) {
        if(!accepts(id)) return;
        Cue cue=!ready()?Cue.NETWORK:mode==Mode.SENDING && !preparingImage()?Cue.CHECK:Cue.FAILED;
        if(mode==Mode.SENDING && sending!=Link.Source.CLIPBOARD) review=Review.CHECK;
        if(preparingImage()) cancelImage("图片传输已中止，未留板");
        else interrupt(mode==Mode.POLISHING?"润色未完成，已保留手机原稿":
                  mode==Mode.SENDING?"未获回执，请先检查 Mac，未重发":
                  empty(text)?"收音或转写中断，未发送":"已中断，未发送，片段保留在手机");
        ui.feedback(cue);
    }
    @Override public void status(Link.Status next) {
        if(closed) return;
        status=next;
        if(next!=Link.Status.READY) {
            if(mode==Mode.PAD) leavePad();
            if(pending!=null) { failed(pending); return; }
        }
        ui.update();
    }
    void recover() {
        if(mode!=Mode.IDLE || empty(recovery)) return;
        review=savedReview;
        original=text=recovery;
        change(Mode.EDITING);
    }
    void cancel() {
        if(preparingImage()){ cancelImage("已取消图片传输"); return; }
        if(mode==Mode.PAD) { leavePad(); return; }
        if(mode==Mode.SENDING) { ui.notice("正在等待 Mac 回执"); return; }
        boolean speaking=mode==Mode.RECORDING || mode==Mode.DRAINING || mode==Mode.POLISHING;
        String stale=pending;
        pending=null;
        capture.stop();
        if(stale!=null) link.cancel(stale);
        if(!empty(text)){ recovery=text; savedReview=review; }
        else if(editing()){ recovery=""; savedReview=Review.NONE; }
        review=Review.NONE;
        text=original="";
        change(Mode.IDLE);
        if(speaking) ui.feedback(Cue.CANCEL);
    }
    void pad() {
        if(link.voiceOnly()){ ui.notice("远程仅支持听写"); return; }
        if(mode==Mode.IDLE) change(Mode.PAD);
    }
    void leavePad() {
        if(mode!=Mode.PAD) return;
        link.pointer(Link.Action.RELEASE_ALL,0,0);
        change(Mode.IDLE);
    }
    boolean pointer(Link.Action action,float dx,float dy) {
        if(mode!=Mode.PAD) return false;
        if(ready() && link.pointer(action,dx,dy)) return true;
        leavePad();
        if(!ready()) ui.requirePairing(); else ui.notice("触控板指令未送达");
        return false;
    }
    @Override public void padDenied() {
        if(mode==Mode.PAD) leavePad();
        ui.notice("Mac 未执行，请检查辅助功能权限和当前输入位置");
    }
    void background() {
        cancelImage("已取消图片传输");
        if(mode==Mode.PAD) leavePad();
        if(mode==Mode.RECORDING || mode==Mode.DRAINING || mode==Mode.POLISHING) interrupt("已停止，未发送");
    }
    void close() {
        if(closed) return;
        closed=true;
        capture.stop();
        if(mode==Mode.PAD) link.pointer(Link.Action.RELEASE_ALL,0,0);
        if(pending!=null && mode!=Mode.SENDING) link.cancel(pending);
        pending=null;
        link.close();
    }
}
