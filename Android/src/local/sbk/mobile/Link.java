package local.sbk.mobile;

// 所有通知串行回到主线程。请求返回 true 仅表示接收排队，最终效果以同一 id 的回执为准。
public interface Link {
    enum Status { UNPAIRED, OFFLINE, CONNECTING, READY }
    enum Engine { UNKNOWN, LOCAL, CLOUD }
    enum Source { ORIGINAL, EDITED, REFINED, CLIPBOARD }
    enum Result { VERIFIED, MAC_CLIPBOARD, UNKNOWN, REFUSED, NEW_COPY }
    enum Action { MOVE, LEFT_CLICK, RIGHT_CLICK, DOWN, UP, SCROLL, BACKSPACE, COPY, PASTE, RELEASE_ALL }
    interface Events {
        void status(Status state);
        void transcript(String id, long sequence, String text, boolean complete);
        void refined(String id, String text);
        void delivered(String id, Result result);
        default void delivered(String id,Result result,String detail){ delivered(id,result); }
        void failed(String id);
        default void failed(String id,String reason){ failed(id); }
        default void imageReady(String id) {}
        default void padDenied() {}
        default void routeChanged() {}
    }
    void attach(Events events);
    Status status();
    default Engine engine(){return Engine.UNKNOWN;}
    default boolean connectionError(){ return false; }
    default boolean onlyFinal(){return deferredText();}
    default boolean deferredText(){return false;}
    default boolean padAllowed(){ return !voiceOnly(); }
    default boolean voiceOnly(){ return false; }
    boolean start(String id);
    // 唯一允许从音频线程调用的方法。16 kHz、单声道、有符号 PCM16 小端，队列满必须拒绝。
    boolean audio(String id, long sequence, byte[] frame);
    boolean finish(String id);
    default boolean finish(String id,String intent){ return finish(id); }
    void cancel(String id);
    default boolean beginEditing(String id){ return false; }
    boolean polish(String id, String original);
    boolean send(String id, Source source, String text);
    default boolean beginImage(String id){return false;}
    default boolean image(String id,byte[] png){return false;}
    default boolean commitImage(String id){return false;}
    boolean pointer(Action action, float dx, float dy);
    void close();

    final class Unpaired implements Link {
        public void attach(Events events) { events.status(Status.UNPAIRED); }
        public Status status() { return Status.UNPAIRED; }
        public boolean start(String id) { return false; }
        public boolean audio(String id, long sequence, byte[] frame) { return false; }
        public boolean finish(String id) { return false; }
        public void cancel(String id) {}
        public boolean polish(String id, String original) { return false; }
        public boolean send(String id, Source source, String text) { return false; }
        public boolean pointer(Action action, float dx, float dy) { return false; }
        public void close() {}
    }
}
