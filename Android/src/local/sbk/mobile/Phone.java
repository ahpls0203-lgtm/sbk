package local.sbk.mobile;

import java.util.ArrayList;
import java.util.UUID;

// 仅在主线程推进。一次听写使用一个会话号，每次投递另有独立回执号。
final class Phone implements Link.Events {
    enum Mode { IDLE, RECORDING, DRAINING, POLISHING, EDITING, PREVIEW, SENDING }
    enum End { ORIGINAL, EDIT, POLISH }
    enum Cue { START, LOCAL, VERIFIED, COPIED, CHECK, FAILED, NETWORK, CANCEL, HELD }
    enum Review {
        NONE("",false), CHECK("先核对 Mac",true), BACKUP("已留 Mac 剪贴板，先核对",true),
        REFUSED("Mac 未写入",false), UNSENT("未发送 · 手机草稿",false), HELD("仅在手机 · 未写入",false);
        final String title;
        final boolean uncertain;
        Review(String title,boolean uncertain){this.title=title;this.uncertain=uncertain;}
    }
    interface UI {
        void update();
        void level(float value);
        void notice(String text);
        default void feedback(Cue cue){}
        default void stopGesture(){}
        void requirePairing();
        default boolean imageAllowed(){ return false; }
        default boolean speechAllowed(){ return true; }
    }
    final Link link;
    private final Capture capture;
    private UI ui;
    private boolean heard;
    private long startedAt;
    private final java.util.function.LongSupplier clock;
    boolean earlyTap(){
        return mode==Mode.RECORDING && !heard && clock.getAsLong()-startedAt<280;
    }
    private String editorTicket;
    // 只有当前连接返回的本轮终稿可跨网确认。草稿只保留文字和核对状态，不带投递资格。
    private boolean remoteDraft;
    boolean needsLocal(){return editing() && link.voiceOnly() && !remoteDraft;}
    void present(UI surface){ ui=surface; ui.update(); }
    boolean receiving(){return mode==Mode.RECORDING && heard;}
    // 悬浮键只接受明确的开录和原文结束。未收到首帧或仍在收尾时，可取消，不能补发。
    void sideTap(){
        if(!ready() || !ui.speechAllowed() || earlyTap()) return;
        if(mode==Mode.IDLE) record();
        else if(receiving()) end(End.ORIGINAL);
        else if(mode==Mode.RECORDING || mode==Mode.DRAINING) cancel();
        else if(mode==Mode.SENDING) ui.notice("等待 Mac 回执，请勿重发");
        else if(editing()) ui.notice("请回到言漾核对手机草稿");
    }
    Link.Status status=Link.Status.UNPAIRED;
    Mode mode=Mode.IDLE;
    String text="", original="", recovery="";
    Review review=Review.NONE;
    // 在内存中按稿保留。只有主动取出的那一稿进入编辑，下一句的成功回执不能清掉旧稿。
    static final int DRAFT_LIMIT=10;
    static final class Draft {
        private final String text,raw;
        final Review review;
        final long savedAt=System.currentTimeMillis();
        String label(){return review==Review.NONE ? (raw==null?"编辑稿":"润色预览") : review.title;}
        Draft(String text,String raw,Review review){ this.text=text; this.raw=raw; this.review=review; }
    }
    // 仅由主线程持有文字。进程退出即清空，绝不保留 Activity、连接或跨网发送资格。
    static final class DraftStore {
        static final DraftStore process=new DraftStore();
        private final ArrayList<Draft> items=new ArrayList<>();
    }
    private final ArrayList<Draft> drafts;
    int draftCount(){ return drafts.size(); }
    Draft draftAt(int index){return drafts.get(index);}
    Review draftReview(int index){ return drafts.get(index).review; }
    String pending;
    private long sequence=-1;
    private End ending;
    private Link.Source sending;
    private boolean closed,imageJob,committed,uploaded;
    Phone(Link link,Capture capture,UI ui) {
        this(link,capture,ui,new DraftStore());
    }
    Phone(Link link,Capture capture,UI ui,DraftStore store) {
        this(link,capture,ui,store,()->System.nanoTime()/1_000_000L);
    }
    Phone(Link link,Capture capture,UI ui,DraftStore store,java.util.function.LongSupplier clock) {
        this.clock=clock;
        drafts=store.items;
        if(!drafts.isEmpty()) recovery=drafts.get(0).text;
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
    private void change(Mode next) {
        releasePointer();
        mode=next;
        if(next==Mode.IDLE) remoteDraft=false;
        if(editing()) lockEditor();
        ui.update();
    }
    private void lockEditor(){
        if(editorTicket!=null || !ready()) return;
        String id=id();
        if(link.beginEditing(id)) editorTicket=id;
    }
    private static String id() { return UUID.randomUUID().toString(); }
    private static boolean empty(String value) { return value==null || value.trim().isEmpty(); }

    void record() {
        if(mode!=Mode.IDLE || !available() || !ui.speechAllowed()) return;
        heard=false;
        startedAt=clock.getAsLong();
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
            public void fallback(){
                if(accepts(id) && mode==Mode.RECORDING) ui.notice("蓝牙耳麦不可用，已切回手机麦克风");
            }
            public void failed(){ Phone.this.failed(id,"MIC"); }
        })) failed(id,"MIC");
    }
    void end(End choice) {
        if(mode!=Mode.RECORDING) return;
        if(!ui.speechAllowed() || capture.silenced()){ failed(pending,"MIC"); return; }
        capture.stop();
        ending=choice==End.POLISH && link.onlyFinal()?End.EDIT:choice;
        String id=pending;
        change(Mode.DRAINING);
        if(!ready() || !link.finish(id,ending.name())) failed(id);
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
        remoteDraft=link.voiceOnly();
        pending=null;
        if(ending==End.EDIT || ending==End.POLISH && link.onlyFinal()) change(Mode.EDITING);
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
    boolean keepDraft(){return editing() && (needsLocal() || !ready()) && !empty(text);}
    void dismissEditor(){
        if(!editing()) return;
        if(canRestoreRaw() && !keepDraft()) raw(); else cancel();
    }
    boolean canRestoreRaw(){return mode==Mode.PREVIEW && !original.equals(text);}
    void raw() {
        if(mode!=Mode.PREVIEW) return;
        text=original;
        change(Mode.EDITING);
    }
    void confirm() {
        if(!editing()) return;
        if(needsLocal()){ui.notice("回同网后发送");return;}
        if(!available()) return;
        if(empty(text)) { ui.notice("内容为空，未发送"); return; }
        transmit(mode==Mode.PREVIEW?Link.Source.REFINED:Link.Source.EDITED,text);
    }
    void clipboard(String content) {
        if(link.voiceOnly()){ ui.notice("跨网不传剪贴板"); return; }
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
            finishEditing();
            if(!accepts(job)) return;
            if(source!=Link.Source.CLIPBOARD && !review.uncertain) review=Review.UNSENT;
            interrupt(source==Link.Source.CLIPBOARD?"未发送剪贴内容":"未发送，已保留手机草稿");
            ui.feedback(ready()?Cue.FAILED:Cue.NETWORK);
        } else editorTicket=null;
    }
    @Override public void delivered(String id,Link.Result result) {
        delivered(id,result,"");
    }
    @Override public void delivered(String id,Link.Result result,String detail) {
        if(!accepts(id) || mode!=Mode.SENDING) return;
        pending=null;
        if((result==Link.Result.VERIFIED || result==Link.Result.MAC_CLIPBOARD) && !"".equals(detail)){
            result=Link.Result.UNKNOWN;
            detail="";
        }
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
        if(result==Link.Result.REFUSED && sending!=Link.Source.CLIPBOARD && keepOnPhone(detail)) return;
        if(result==Link.Result.VERIFIED || result==Link.Result.MAC_CLIPBOARD) {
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
                    sending!=Link.Source.CLIPBOARD?"Mac 未接收，已保留手机草稿":"Mac 未接收";
            ui.notice(message);
            ui.feedback(uncertain?Cue.CHECK:Cue.FAILED);
        }
    }
    private void saveDraft() {
        if(!(mode==Mode.SENDING && sending==Link.Source.CLIPBOARD) && !empty(text)){
            boolean preview=mode==Mode.PREVIEW || mode==Mode.SENDING && sending==Link.Source.REFINED;
            String raw=preview?original:null;
            // 相同正文可能属于不同原稿或不同回执。只合并完全相同的暂存，保留核对提醒。
            drafts.removeIf(old->old.review==review && old.text.equals(text) && java.util.Objects.equals(old.raw,raw));
            drafts.add(0,new Draft(text,raw,review));
            if(drafts.size()>DRAFT_LIMIT) drafts.remove(drafts.size()-1);
            recovery=text;
        }
    }
    private void restore() {
        saveDraft();
        review=Review.NONE;
        text=original="";
        change(Mode.IDLE);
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
    private boolean keepOnPhone(String detail){
        boolean protectedInput="PHONE_ONLY".equals(detail);
        if(empty(text) || (!protectedInput && !"PHONE_RISK".equals(detail))) return false;
        review=Review.HELD;
        pending=null;
        restore();
        ui.notice((protectedInput?"Mac 正在保护输入":"Mac 目标受保护或无法确认")+"，未写入 · 请在手机草稿中查看");
        ui.feedback(Cue.HELD);
        return true;
    }
    @Override public void failed(String id) { failed(id,""); }
    @Override public void failed(String id,String detail) {
        if(!accepts(id)) return;
        if(mode==Mode.POLISHING && keepOnPhone(detail)) return;
        String hint="";
        if("BUSY".equals(detail)) hint="Mac 正忙，请在空闲后重新开始";
        else if("ACCESS".equals(detail)) hint="请检查 Mac 的识别服务和授权";
        else if("LIMIT".equals(detail)) hint="请检查识别额度或请求频率";
        else if("MIC".equals(detail)) hint="手机收音异常，请检查麦克风权限和占用";
        else if("AUDIO".equals(detail)) hint="Mac 未收到有效音频，请检查手机收音";
        else if("NETWORK".equals(detail)) hint="识别连接中断，请检查网络";
        else if("SPEECH".equals(detail)) hint="识别未完成，请检查 Mac 听写状态";
        Cue cue=!ready()?Cue.NETWORK:mode==Mode.SENDING && !preparingImage()?Cue.CHECK:Cue.FAILED;
        if(!ready()) hint="与 Mac 的连接已中断";
        else if(cue==Cue.FAILED && "NETWORK".equals(detail)) cue=Cue.NETWORK;
        if(mode==Mode.SENDING && sending!=Link.Source.CLIPBOARD) review=Review.CHECK;
        if(preparingImage()) cancelImage("图片传输已中止，未留板");
        else interrupt(mode==Mode.POLISHING?"润色未完成，已保留手机原稿":
                  mode==Mode.SENDING?"未获回执，请先检查 Mac，未重发":
                  !hint.isEmpty()?hint+(empty(text)?"，未发送":"，片段保留在手机"):
                  empty(text)?"收音或转写中断，未发送":"已中断，未发送，片段保留在手机");
        ui.feedback(cue);
    }
    @Override public void routeChanged(){
        if(closed) return;
        if(!link.padAllowed()) padDenied();
        ui.update();
    }
    @Override public void status(Link.Status next) {
        if(closed) return;
        remoteDraft=false;
        status=next;
        if(next!=Link.Status.READY) {
            releasePointer();
            editorTicket=null;
            if(pending!=null) { failed(pending); return; }
        } else if(editing()) lockEditor();
        ui.update();
    }
    void recover(){ recover(0); }
    void recover(int index) {
        if(index>=0 && index<drafts.size()) recover(drafts.get(index));
    }
    boolean recover(Draft draft) {
        // 用打开列表时的对象定位，期间即使顺序变化，也不能打开另一稿或覆盖正在编辑的内容。
        if(closed || mode!=Mode.IDLE || !drafts.remove(draft)) return false;
        recovery=drafts.isEmpty()?"":drafts.get(0).text;
        remoteDraft=false;
        review=draft.review;
        text=draft.text;
        original=draft.raw==null?text:draft.raw;
        change(draft.raw==null?Mode.EDITING:Mode.PREVIEW);
        return true;
    }
    private void finishEditing(){
        if(editorTicket!=null && ready()) link.cancel(editorTicket);
        editorTicket=null;
    }
    void cancel() {
        if(preparingImage()){ cancelImage("已取消图片传输"); return; }
        finishEditing();
        if(mode==Mode.SENDING) { ui.notice("正在等待 Mac 回执"); return; }
        boolean speaking=mode==Mode.RECORDING || mode==Mode.DRAINING || mode==Mode.POLISHING;
        String stale=pending;
        pending=null;
        capture.stop();
        if(stale!=null) link.cancel(stale);
        restore();
        if(speaking) ui.feedback(Cue.CANCEL);
    }
    boolean canPoint(){
        return ready() && link.padAllowed() && (mode==Mode.IDLE || mode==Mode.RECORDING);
    }
    private boolean dragging;
    void releasePointer(){
        if(!dragging) return;
        dragging=false;
        link.pointer(Link.Action.RELEASE_ALL,0,0);
    }
    boolean pointer(Link.Action action,float dx,float dy) {
        if(!canPoint()) return false;
        if(mode!=Mode.IDLE && (action==Link.Action.BACKSPACE || action==Link.Action.COPY || action==Link.Action.PASTE)) return false;
        if(link.pointer(action,dx,dy)){
            if(action==Link.Action.DOWN) dragging=true;
            if(action==Link.Action.UP || action==Link.Action.RELEASE_ALL) dragging=false;
            return true;
        }
        releasePointer();
        return false;
    }
    @Override public void padDenied(){
        releasePointer();
        ui.stopGesture();
    }
    void background() {
        cancelImage("已取消图片传输");
        releasePointer();
        if(mode==Mode.RECORDING || mode==Mode.DRAINING || mode==Mode.POLISHING) interrupt("已停止，未发送");
    }
    void close() {
        if(closed) return;
        if(mode==Mode.SENDING && !imageJob && sending!=Link.Source.CLIPBOARD) review=Review.CHECK;
        if(mode!=Mode.IDLE && !imageJob) saveDraft();
        finishEditing();
        closed=true;
        capture.stop();
        releasePointer();
        if(pending!=null && mode!=Mode.SENDING) link.cancel(pending);
        pending=null;
        link.close();
    }
}
