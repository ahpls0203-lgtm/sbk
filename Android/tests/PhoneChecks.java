package local.sbk.mobile;

import java.util.*;

final class PhoneChecks implements Phone.UI, Capture, Link {
    long now=100;
    boolean finalOnly;
    public boolean onlyFinal(){ return finalOnly; }
    final Phone phone=new Phone(this,this,this,new Phone.DraftStore(),()->now);
    final List<Action> actions=new ArrayList<>();
    final List<Phone.Cue> feedback=new ArrayList<>();
    Engine service=Engine.LOCAL;
    Listener stream;
    public Engine engine(){return service;}
    public void feedback(Phone.Cue cue){feedback.add(cue);}
    Status state=Status.UNPAIRED;
    int starts, deliveries, polishes, pairing, finishes;
    boolean active,visible,remote,padGranted;
    public boolean padAllowed(){ return !remote || padGranted; }
    public boolean voiceOnly(){ return remote; }
    int images,commits;
    public boolean imageAllowed(){return visible;}
    public boolean beginImage(String id){return true;}
    public boolean image(String id,byte[] png){images++;return true;}
    public boolean commitImage(String id){commits++;return true;}
    String notice="",body="";
    Source via;
    public void attach(Events events){ events.status(state); }
    public Status status(){ return state; }
    public boolean start(String id){ return true; }
    public boolean audio(String id,long seq,byte[] frame){ return active; }
    public boolean finish(String id){ check(!active,"收尾前停采"); finishes++; return true; }
    public void cancel(String id){}
    public boolean polish(String id,String text){ polishes++; return true; }
    public boolean send(String id,Source source,String text){ deliveries++;via=source;body=text;return true; }
    public boolean pointer(Action action,float dx,float dy){ actions.add(action); return state==Status.READY; }
    public void close(){}
    public void update(){}
    public void level(float v){}
    public void notice(String text){ notice=text; }
    public void requirePairing(){ pairing++; }
    public boolean start(String id,Link link,Listener listener){ starts++; active=true; stream=listener; return true; }
    public void stop(){ active=false; }
    private void status(Status next){ state=next; phone.status(next); }
    static void check(boolean value,String why){ if(!value)throw new AssertionError(why); }

    boolean granted=true,muted;
    @Override public boolean speechAllowed(){return granted;}
    @Override public boolean silenced(){return muted;}
    private void recover(String expected){
        check(phone.mode==Phone.Mode.IDLE && phone.recovery.equals(expected) && phone.text.isEmpty(),
                "故障保稿回待机，不弹编辑");
        phone.recover();
        check(phone.editing() && phone.text.equals(expected),"主动恢复同稿");
    }
    void floating(){
        phone.attach();
        status(Status.READY);
        phone.present(this);
        check(!active && starts==0,"切换界面不自动开麦");
        phone.sideTap();
        String id=phone.pending;
        Listener stale=stream;
        now+=279;phone.sideTap();
        check(active && phone.mode==Phone.Mode.RECORDING && phone.pending.equals(id),"首帧前防误触");
        now++;phone.sideTap();
        stale.level(.7f);
        phone.transcript(id,1,"迟到",true);
        check(!active && finishes==0 && deliveries==0 && phone.mode==Phone.Mode.IDLE,"首帧前可取消");
        phone.sideTap(); stream.level(.6f); phone.sideTap();
        id=phone.pending;
        phone.sideTap();phone.transcript(id,1,"迟到",true);
        check(!active && deliveries==0 && phone.mode==Phone.Mode.IDLE,"收尾可撤销");
        phone.sideTap(); stream.level(.7f);phone.sideTap();
        phone.transcript(phone.pending,1,"原文",true);
        phone.sideTap();phone.sideTap();
        check(!active && deliveries==1 && starts==3 && via==Source.ORIGINAL &&
              body.equals("原文") && phone.mode==Phone.Mode.SENDING,"仅发送一次，等待回执不重开");
        phone.delivered(phone.pending,Result.VERIFIED);
        phone.sideTap();stream.level(.5f);phone.sideTap();
        granted=false;
        phone.transcript(phone.pending,1,"撤权",true);phone.sideTap();
        recover("撤权");
        check(!active && deliveries==1 && starts==4 && phone.editing(),"撤权留稿不提交");
        phone.cancel();
        granted=true;
        phone.sideTap();stream.level(.5f);muted=true;phone.sideTap();
        check(!active && deliveries==1 && finishes==3,"系统抢麦不作原文结束");
        muted=false;
        phone.sideTap();stream.level(.3f);id=phone.pending;
        status(Status.OFFLINE);status(Status.READY);phone.transcript(id,2,"旧句",true);
        check(!active && starts==6 && deliveries==1,"断链停采，恢复不重录不重发");
        phone.sideTap();stream.level(.6f);id=phone.pending;
        phone.transcript(id,1,"上半句",false);
        phone.background();status(Status.OFFLINE);
        phone.sideTap();remote=true;status(Status.CONNECTING);phone.sideTap();
        status(Status.READY);phone.transcript(id,2,"迟到终稿",true);
        check(!active && starts==7 && deliveries==1 && phone.recovery.equals("上半句"),
              "锁屏留稿，等待连接的点按不可在跨网就绪后补录");
        phone.sideTap();stream.level(.5f);phone.sideTap();
        phone.transcript(phone.pending,1,"新句",true);id=phone.pending;
        status(Status.OFFLINE);status(Status.READY);phone.delivered(id,Result.VERIFIED);
        check(!active && starts==8 && deliveries==2 && phone.draftReview(0)==Phone.Review.CHECK &&
              phone.recovery.equals("新句"),"回执前换网只留核对稿，不补送不追认旧回执");
    }
    void receiptCues(){
        phone.attach();
        status(Status.READY);
        phone.record();
        Listener previous=stream;
        phone.cancel();
        previous.level(.5f);
        check(feedback.equals(Collections.singletonList(Phone.Cue.CANCEL)),"取消后不补开录声");
        for(String detail:new String[]{"MAC_CLIPBOARD","MAC_DRAFT",null}){
            phone.record();
            phone.end(Phone.End.ORIGINAL);
            previous.level(.5f);
            stream.level(.5f);
            phone.transcript(phone.pending,1,"短句",true);
            String ticket=phone.pending;
            phone.delivered(ticket,Result.VERIFIED,detail);
            phone.delivered(ticket,Result.VERIFIED);
            recover("短句");
            check(phone.editing() && phone.review==Phone.Review.CHECK &&
                  feedback.get(feedback.size()-1)==Phone.Cue.CHECK,"矛盾成功回执不响成功音，保稿待核对");
            phone.cancel();
        }
        check(feedback.size()==4 && !feedback.contains(Phone.Cue.VERIFIED),"快速停录无迟到音");
        phone.clipboard("文字");
        String ticket=phone.pending;
        phone.delivered(ticket,Result.VERIFIED);
        phone.delivered(ticket,Result.VERIFIED);
        check(Collections.frequency(feedback,Phone.Cue.VERIFIED)==1,"同票仅一次确认音");
        phone.close();
    }

    void remoteDrafts(){
        phone.attach();remote=true;status(Status.READY);
        phone.record();phone.end(Phone.End.EDIT);phone.transcript(phone.pending,1,"原句",true);
        phone.edit("旧稿");status(Status.OFFLINE);status(Status.READY);phone.confirm();
        check(phone.needsLocal() && phone.text.equals("旧稿") && phone.pending==null && deliveries==0,
                "编辑重连不借旧连接发送");
        phone.cancel();
        phone.record();phone.end(Phone.End.EDIT);phone.transcript(phone.pending,1,"同线甲稿",true);phone.cancel();
        phone.record();phone.end(Phone.End.EDIT);phone.transcript(phone.pending,1,"另一句",true);
        phone.cancel();phone.recover(1);phone.confirm();
        check(phone.text.equals("同线甲稿") && phone.needsLocal() && deliveries==0,"同一会合连接上甲稿不能借乙稿投递");
        phone.cancel();phone.recover(2);phone.edit("继续编辑");phone.confirm();
        check(phone.needsLocal() && deliveries==0 && phone.pending==null,"旧稿不借新一轮远程原稿");
        status(Status.UNPAIRED);status(Status.CONNECTING);status(Status.READY);phone.confirm();
        check(phone.needsLocal() && phone.text.equals("继续编辑") && deliveries==0,"换设备不沿用资格");
        status(Status.OFFLINE);remote=false;status(Status.READY);
        check(!phone.needsLocal() && deliveries==0,"同网不补发");
        status(Status.OFFLINE);remote=true;status(Status.READY);phone.confirm();
        check(deliveries==0 && phone.needsLocal(),"在编辑态切回跨网仍不可发");
        phone.cancel();status(Status.OFFLINE);remote=false;status(Status.READY);
        phone.recover();phone.confirm();
        check(deliveries==1 && via==Source.EDITED && body.equals("继续编辑"),"同网主动恢复并确认可送");
        phone.delivered(phone.pending,Result.VERIFIED);
        status(Status.OFFLINE);remote=true;status(Status.READY);
        phone.record();phone.end(Phone.End.EDIT);phone.transcript(phone.pending,1,"编辑",true);
        phone.confirm();check(deliveries==2 && via==Source.EDITED,"跨网本轮编辑可送");
        phone.delivered(phone.pending,Result.VERIFIED);
        phone.record();phone.end(Phone.End.POLISH);phone.transcript(phone.pending,1,"预览",true);
        phone.refined(phone.pending,"预览。");phone.confirm();
        check(deliveries==3 && via==Source.REFINED && body.equals("预览。"),"跨网本轮润色可送");
        phone.delivered(phone.pending,Result.VERIFIED);
        phone.record();phone.end(Phone.End.POLISH);phone.transcript(phone.pending,1,"原句",true);
        phone.refined(phone.pending,"预览。");phone.edit("修订稿");status(Status.OFFLINE);
        check(phone.keepDraft(),"断网预览可暂存");
        phone.dismissEditor();phone.recover();status(Status.READY);phone.confirm();
        check(deliveries==3 && phone.keepDraft() && phone.text.equals("修订稿"),"预览恢复不跨网投递");
        status(Status.OFFLINE);remote=false;status(Status.READY);phone.dismissEditor();
        check(phone.mode==Phone.Mode.EDITING && phone.text.equals("原句"),"同网恢复预览仍可取原文");
        phone.close();
    }
    void history(){
        phone.attach();status(Status.READY);
        Phone.Draft evicted=null;
        for(int i=0;i<13;i++){
            phone.record();
            phone.transcript(phone.pending,1,"片段"+Math.min(i,11),false);
            phone.failed(phone.pending);
            if(i==0) evicted=phone.draftAt(0);
        }
        check(phone.draftCount()==10 && !phone.recover(evicted),"最旧淘汰且过期行不可恢复");
        Phone.Draft latest=phone.draftAt(0);
        check(phone.recover(phone.draftAt(9)) && phone.text.equals("片段2"),"去重后恰留十条");
        phone.edit("当前编辑");
        check(!phone.recover(latest) && phone.text.equals("当前编辑"),"不可覆盖当前编辑");
        phone.cancel();
        check(phone.recover(latest) && phone.text.equals("片段11") && deliveries==0,"按原行恢复不投递");
    }
    void run(){
        phone.attach();
        phone.record(); phone.clipboard("不可送");
        check(pairing==2 && starts==0 && deliveries==0,"未配对禁收音和投递");
        status(Status.READY);
        phone.record();
        check(feedback.isEmpty(),"尚未收到音频不播开录声");
        stream.level(0);stream.level(.5f);
        check(feedback.equals(Collections.singletonList(Phone.Cue.LOCAL)),"本机首块只响一次");
        String first=phone.pending;
        phone.transcript(first,1,"原稿",false);
        check(phone.pointer(Action.MOVE,1,1) && phone.pointer(Action.DOWN,0,0) &&
              !phone.pointer(Action.PASTE,0,0),"听写中只允许指针");
        phone.end(Phone.End.ORIGINAL);
        check(actions.get(actions.size()-1)==Action.RELEASE_ALL &&
              !phone.pointer(Action.LEFT_CLICK,0,0),"停录松开，收尾锁定");
        check(!active && deliveries==0,"等待尾句");
        phone.transcript(first,2,"原稿结尾",true);
        phone.transcript(first,3,"迟到",true);
        check(deliveries==1 && via==Source.ORIGINAL && body.equals("原稿结尾") &&
              phone.mode==Phone.Mode.SENDING && notice.isEmpty(),"排队不是完成");
        phone.delivered(first,Result.VERIFIED);
        check(phone.mode==Phone.Mode.SENDING,"错号回执");
        phone.delivered(phone.pending,Result.UNKNOWN);
        check(!notice.contains("已复制") && feedback.get(1)==Phone.Cue.CHECK,"旧版未知回执不宣称已复制");
        recover("原稿结尾");
        check(phone.editing() && phone.text.equals("原稿结尾") && deliveries==1,"未知不重发");
        check(phone.review==Phone.Review.CHECK,"未知稿件保留核对提示");
        phone.cancel();phone.recover();
        check(phone.text.equals("原稿结尾") && phone.review.uncertain,"未完成原稿恢复");
        phone.cancel();
        phone.record();
        String second=phone.pending;
        phone.end(Phone.End.EDIT);
        phone.transcript(second,2,"原文",true);
        check(phone.review==Phone.Review.NONE,"新稿清除核对提示");
        check(!phone.pointer(Action.LEFT_CLICK,0,0),"编辑禁触控");
        phone.edit("人工编辑");
        phone.transcript(second,3,"迟到",true);
        check(phone.text.equals("人工编辑") && deliveries==1,"编辑不被迟到结果覆盖");
        phone.confirm(); phone.confirm();
        check(via==Source.EDITED && deliveries==2,"只确认一次");
        phone.delivered(phone.pending,Result.MAC_CLIPBOARD);
        check(notice.contains("剪贴板") && !notice.contains("已核验"),"Mac 板独立回执");
        phone.record(); phone.end(Phone.End.POLISH);
        phone.transcript(phone.pending,1,"嗯，核对",true);
        String job=phone.pending;
        phone.refined(job,"核对。"); phone.edit("核对完毕。"); phone.refined(job,"迟到");
        check(phone.mode==Phone.Mode.PREVIEW && phone.text.equals("核对完毕。") &&
              polishes==1 && deliveries==2,"预览可编辑且未确认不发");
        phone.confirm();
        check(via==Source.REFINED && deliveries==3 && body.equals("核对完毕。"),"预览后的人工稿");
        phone.delivered(phone.pending,Result.VERIFIED);
        phone.clipboard("https://example.org");
        check(deliveries==4 && via==Source.CLIPBOARD && polishes==1 && body.equals("https://example.org"),"剪贴直送");
        phone.delivered(phone.pending,Result.VERIFIED);
        phone.record();phone.end(Phone.End.POLISH);phone.transcript(phone.pending,2,"这次原文",true);
        phone.failed(phone.pending);
        check(phone.draftCount()==2 && phone.draftReview(1)==Phone.Review.CHECK,"成功与仅复制不能清掉旧待核稿");
        recover("这次原文");
        check(phone.editing() && phone.text.equals("这次原文") && deliveries==4,"润色失败保稿");
        phone.cancel();phone.record();
        phone.transcript(phone.pending,1,"中断前",false);
        status(Status.OFFLINE);status(Status.READY);
        recover("中断前");
        check(!active && phone.text.equals("中断前") && deliveries==4,"断线释放保稿重连不重投");
        phone.cancel();
        phone.pointer(Action.DOWN,0,0);phone.pointer(Action.MOVE,10,2);
        status(Status.OFFLINE);
        check(actions.get(actions.size()-1)==Action.RELEASE_ALL && phone.mode==Phone.Mode.IDLE,"触控板断线释放");
        status(Status.READY);phone.record();phone.background();
        check(!active && deliveries==4 && finishes==4,"切后台不录音不擅送");
        check(phone.beginImage()==null,"失焦拒绝单图");
        visible=true;
        remote=true;
        check(!phone.pointer(Action.MOVE,1,1),"远程禁触控");phone.clipboard("远程不提交");
        check(phone.mode==Phone.Mode.IDLE && phone.beginImage()==null && deliveries==4,"跨网只开放听写");
        padGranted=true;
        check(phone.canPoint() && phone.pointer(Action.DOWN,0,0),"跨网本次授权允许拖动");
        padGranted=false;
        phone.routeChanged();
        check(!phone.canPoint() && actions.get(actions.size()-1)==Action.RELEASE_ALL,"撤权停控并释放");
        remote=false;
        String photo=phone.beginImage();
        phone.background();phone.image(photo,new byte[]{1});
        check(images==0 && phone.mode==Phone.Mode.IDLE,"离开前台后拒绝迟到读取");
        photo=phone.beginImage();
        phone.image(photo,new byte[]{1});visible=false;phone.imageReady(photo);
        check(images==1 && commits==0 && phone.mode==Phone.Mode.IDLE,"失焦时不得确认留板");
        visible=true;
        photo=phone.beginImage();phone.image(photo,new byte[]{1});
        status(Status.OFFLINE);status(Status.READY);phone.imageReady(photo);
        check(commits==0 && phone.mode==Phone.Mode.IDLE,"恢复连接不重投单图");
        photo=phone.beginImage();phone.image(photo,new byte[]{1});
        phone.imageReady(photo);phone.imageReady(photo);phone.delivered(photo,Result.NEW_COPY);
        check(commits==1 && notice.contains("新复制") && deliveries==4 && polishes==2,"仅确认一次，不走文字投递或模型");
        photo=phone.beginImage();phone.delivered(photo,Result.MAC_CLIPBOARD);
        check(!notice.contains("已留在"),"未确认时不认可提前成功回执");
        photo=phone.beginImage();phone.image(photo,new byte[]{1});phone.imageReady(photo);
        phone.delivered(photo,Result.MAC_CLIPBOARD);
        check(commits==2 && notice.contains("请按 ⌘V"),"单图只允许手动粘贴");
        service=Engine.CLOUD;
        int sent=deliveries;
        for(String mark:new String[]{"MAC_CLIPBOARD","NEW_COPY","MAC_DRAFT","未知标签"}){
            phone.record();
            stream.level(.2f);
            check(feedback.get(feedback.size()-1)==Phone.Cue.START,"千问开录声");
            phone.end(Phone.End.ORIGINAL);
            phone.transcript(phone.pending,1,"新稿",true);
            String ticket=phone.pending;
            phone.delivered(ticket,Result.UNKNOWN,mark);
            phone.delivered(ticket,Result.VERIFIED);
            recover("新稿");
            check(phone.review.uncertain && (phone.review==Phone.Review.BACKUP)==mark.equals("MAC_CLIPBOARD"),
                    "未确认的同稿持续提示，只有确实留板才标已复制");
            check(phone.editing() && deliveries==++sent && notice.contains("⌘V")==mark.equals("MAC_CLIPBOARD")
                    && notice.contains("新复制")==mark.equals("NEW_COPY") && notice.contains("Mac 菜单")==mark.equals("MAC_DRAFT")
                    && !notice.contains("未知标签"),"备板与暂存归属准确，不重投、不回显");
            phone.cancel();
        }
        phone.record();phone.end(Phone.End.ORIGINAL);phone.transcript(phone.pending,1,"确认阶段断线",true);
        status(Status.OFFLINE);status(Status.READY);
        recover("确认阶段断线");
        check(phone.review==Phone.Review.CHECK && phone.editing() && deliveries==sent+1,"发送中断，重连保留核对提示");
        phone.edit("手动调整");
        check(phone.review.uncertain && deliveries==sent+1,"同稿编辑不清提示也不自动发送");
        phone.confirm();phone.delivered(phone.pending,Result.REFUSED,"MAC_DRAFT");
        recover("手动调整");
        check(phone.review==Phone.Review.REFUSED && deliveries==sent+2,"手动确认后拒写与未核对分开");
        int others=phone.draftCount();
        phone.edit("");phone.cancel();
        check(phone.draftCount()==others && phone.recovery.equals("新稿"),"仅清当前稿");
        phone.recover(others-1);
        check(phone.text.equals("原稿结尾") && phone.review.uncertain,"后续投递成功不覆盖旧待核稿");
        phone.edit("");phone.cancel();
        check(phone.mode==Phone.Mode.IDLE && phone.review==Phone.Review.NONE,"清稿不恢复旧警示");
        phone.record();phone.transcript(phone.pending,1,"未发",false);phone.failed(phone.pending);
        recover("未发");
        check(phone.review==Phone.Review.UNSENT && deliveries==sent+2,"未发送稿单独标注");
        check(Collections.frequency(feedback,Phone.Cue.VERIFIED)==2,"只有明确核验的编辑稿和剪贴文字响成功音");
        phone.close();
        Motion flow=new Motion(), baseline=new Motion(), speech=new Motion();
        for(Motion replay:new Motion[]{flow,baseline,speech}) replay.audio(.6f,1000);
        flow.update("甲",1000);baseline.update("甲",1000);
        float firstPhase=flow.frame(1100), spoken=speech.frame(1100);
        check(firstPhase==baseline.frame(1100) && firstPhase>spoken && speech.energy>0,"声音驱动整圈，首字加速");
        for(int i=2000;i<=6100;i+=100){
            flow.audio(.5f,i);baseline.audio(.5f,i);speech.audio(.5f,i);
            flow.update(i%300==0?"":i%300==100?"甲":"甲。",i);
            check(flow.frame(i)==baseline.frame(i) && flow.energy==baseline.energy,"同声重放，重复标点和心跳不额外推动");
            float next=speech.frame(i);
            check(next!=spoken && speech.energy>0,"整段无中间稿仍随发声流动");
            spoken=next;
        }
        float high=Motion.surface(0,flow.center,flow.echo,flow.tip,false);
        check(high<.61f && high==Motion.surface(0,speech.center,speech.echo,speech.tip,false),"水峰只跟声音，不随返字加速");
        for(boolean vertical:new boolean[]{false,true}){
            for(float x:new float[]{-.54f,.54f,-.89f,.89f}){
                float arriving=Math.abs(x)<.7f?Motion.surface(x,0,1,0,vertical):Motion.surface(x,0,0,1,vertical);
                check(arriving<Motion.surface(x,1,0,0,vertical),"肩部与端部依次传导");
            }
            check(Motion.surface(0,1,0,0,vertical)<Motion.surface(0,0,1,0,vertical),"中心与鼓起同步");
        }
        float phase=flow.frame(6200);
        check(flow.waiting(6100) && speech.waiting(6100) && phase==baseline.frame(6200),"持续有声无新增字等待");
        speech.frame(6300);
        check(speech.energy>0 && speech.frame(6500)==speech.frame(6600) && speech.energy==0,"停顿收光后不空转");
        check(flow.frame(8000)==phase && flow.breathe(8000)!=flow.breathe(9000),"静音原位呼吸");
        flow.update("甲乙",8100);
        float late=flow.frame(8150);
        check(late!=phase && flow.energy>0,"停顿后迟到字点亮");
        baseline.frame(8000);baseline.frame(8150);
        check(flow.center==baseline.center && flow.echo==baseline.echo && flow.tip==baseline.tip,
                "静音和迟到字不推动水峰");
        flow.update("甲",8550);flow.update("甲乙！",8680);
        check(flow.frame(8700)==late && flow.energy==0,"回退和补标点不续转");
        flow.update("甲乙丙",8900);
        flow.audio(.7f,8950);
        check(flow.frame(8950,true)==late && flow.energy==0 && Motion.offset(35)>8 &&
              Motion.offset(105)<-5 && Motion.offset(350)==0,"减动静止与短震归位");
        System.out.println("PASS 未配对保护、终稿与回执、迟到事件、手工编辑、润色预览、剪贴直送、断线与后台释放、声波流光");
    }
    void phoneOnly(){
        phone.attach();remote=true;status(Status.READY);
        for(String marker:new String[]{"PHONE_ONLY","PHONE_RISK"}){
            phone.record();stream.level(.2f);stream.level(.3f);
            phone.end(Phone.End.ORIGINAL);
            phone.transcript(phone.pending,1,marker,true);
            String id=phone.pending;
            phone.delivered(id,Result.REFUSED,marker);
            phone.delivered(id,Result.VERIFIED);
            check(phone.pending==null && feedback.get(feedback.size()-1)==Phone.Cue.HELD &&
                    notice.contains("手机草稿"),"保稿回执独立，迟到成功无效");
            int sent=deliveries;
            status(Status.OFFLINE);status(Status.READY);recover(marker);phone.confirm();
            check(phone.needsLocal() && phone.review==Phone.Review.HELD && deliveries==sent,"重连不补投");
            phone.cancel();
        }
        check(Collections.frequency(feedback,Phone.Cue.LOCAL)==2,"每笔只报一次开录");
        phone.record();phone.end(Phone.End.POLISH);phone.transcript(phone.pending,1,"整理前原稿",true);
        phone.failed(phone.pending,"PHONE_ONLY");recover("整理前原稿");
        check(phone.review==Phone.Review.HELD && phone.needsLocal(),"仅留手机时保留整理前原稿");
        phone.cancel();
        phone.record();phone.end(Phone.End.ORIGINAL);phone.transcript(phone.pending,1,"待核",true);
        phone.delivered(phone.pending,Result.UNKNOWN,"PHONE_ONLY");recover("待核");
        check(phone.review.uncertain && feedback.get(feedback.size()-1)==Phone.Cue.CHECK,"矛盾的保稿标记不能否定已发出的请求");
        phone.close();
    }
    void rebuild(){
        state=Status.READY;finalOnly=true;
        Phone.DraftStore store=new Phone.DraftStore();
        Phone old=new Phone(this,this,this,store);
        old.attach();
        for(int i=0;i<11;i++){
            old.record();old.end(Phone.End.POLISH);
            old.transcript(old.pending,1,"单稿"+i,true);
            check(old.mode==Phone.Mode.EDITING && !old.canRestoreRaw() && polishes==0,"仅成稿不预览润色");
            old.edit("编辑"+i);
            if(i<10) old.cancel();
        }
        old.close();
        Phone next=new Phone(this,this,this,store);
        next.attach();
        check(next.draftCount()==10 && next.recovery.equals("编辑10") && deliveries==0,"重建保留十稿，不自动发送");
        next.recover(9);
        check(next.text.equals("编辑1"),"仅淘汰最旧一条");
        next.close();
    }
    public static void main(String[] args){ new PhoneChecks().rebuild(); new PhoneChecks().phoneOnly(); new PhoneChecks().history(); new PhoneChecks().floating(); new PhoneChecks().receiptCues(); new PhoneChecks().remoteDrafts(); new PhoneChecks().run(); }
}
