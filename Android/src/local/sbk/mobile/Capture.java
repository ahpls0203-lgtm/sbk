package local.sbk.mobile;

public interface Capture {
    interface Listener {
        void level(float amplitude);
        void failed();
    }
    boolean start(String id, Link link, Listener listener);
    default boolean silenced(){ return false; }
    void stop();
}
