package app.openskydive.agent;

import android.content.Context;
import android.os.*;
import java.util.*;
import org.json.*;

final class Runner {
    interface Host {
        Screen observe() throws Exception;
        void apply(Screen fresh,Plan.Step step) throws Exception;
        void render(String message,boolean review,boolean ended);
        default void capture(Screen view,java.util.function.Consumer<Frame> cb) {cb.accept(null);}
        default void preview(Frame frame,int[] path) {}
        default void uncover(Screen view, Plan.Step step) {}
        default void refreshWebTree() {}
        default void gesture(Frame frame,int[] path)throws Exception{throw new Exception("当前设备不支持手势。");}
    }
    private final Handler ui=new Handler(Looper.getMainLooper());
    private final Context context;
    private Plan.Config config;
    private final Host host;
    private final List<String> history=new ArrayList<>(),sent=new ArrayList<>();
    private final List<Screen> dispatches=new ArrayList<>();
    private Plan request;
    private int generation,calls,drift;
    private final long deadline=SystemClock.elapsedRealtime()+3600000;
    private Frame frame;
    private String pinnedOrigin;
    private int limit(){return config.extended?100:20;}
    private Screen screen() throws Exception {
        if(SystemClock.elapsedRealtime()>=deadline) throw new Exception("到达一小时上限，任务已停止。");
        Screen current=host.observe();
        if(!current.document.isEmpty() && current.origin.isEmpty())throw new Exception("当前网站来源无法核对，请重新选择 HTTPS 网站。");
        if(pinnedOrigin==null)pinnedOrigin=current.origin;
        if(!pinnedOrigin.equals(current.origin))throw new Exception("已切换站点，停止分享。");
        return current;
    }
    private Runnable approval;
    private boolean ended;
    Runner(Context ctx,Plan.Config config,Host host) {
        this.context=ctx;this.config=config;this.host=host;
    }
    void pause() {
        generation++;
        ui.removeCallbacksAndMessages(null);
        if(request!=null)request.cancel();
        request=null;approval=null;frame=null;host.preview(null,null);
    }
    void stop(){pause();ended=true;dispatches.clear();sent.clear();history.clear();}
    static List<String> recentResults(List<String> source){
        List<String> results=new ArrayList<>();
        for(String item:source.subList(Math.max(0,source.size()-3),source.size()))
            results.add(item.startsWith("Prior window: ")?item:"Prior window: "+item);
        return results;
    }
    String transferSummary(){return String.join("\n",recentResults(history));}
    void revise(String goal)throws Exception{
        Plan.Config updated=new Plan.Config(goal,config.endpoint,config.key,config.model,false);
        updated.extended=config.extended;updated.vision=config.vision;updated.talk=config.talk;
        pause();history.clear();config=updated;
    }
    void handoff(){
        pause();
        pinnedOrigin=null;
        List<String> summary=recentResults(history);
        history.clear();
        history.addAll(summary);
        start();
    }
    void start(){
        if(ended)return;
        pause();
        int ticket=generation;
        ui.postDelayed(()->{if(generation==ticket)finish("已到一小时上限。");},Math.max(0,deadline-SystemClock.elapsedRealtime()));
        observe(ticket);
    }
    void approve(){
        Runnable allowed=approval;approval=null;
        if(allowed!=null)allowed.run();
    }
    private void finish(String message){stop();host.render(message,false,true);}
    private void fail(Exception e) {
        if(e instanceof JSONException)finish("目标或操作不可用，请检查控件名和指令。");
        else if(e.getClass()==Exception.class)finish(e.getMessage());
        else finish("执行中断，请检查窗口、网络或模型配置。");
    }
    private void observe(int ticket) {
        if(ticket!=generation)return;
        try {
            if(++calls>limit()+2){finish("达到规划次数上限。");return;}
            host.render("正在读取 · 第 "+calls+" 步",false,false);
            Screen screen=screen();
            if(config.demo) {
                if(screen.items.get(2).name.equals("Preview: "+config.goal)) {finish("已核对预览 · "+config.goal);return;}
                String command=screen.items.get(0).value.equals(config.goal) ? "press Preview":"replace Draft="+config.goal;
                proceed(ticket,screen,Plan.local(command,screen));
            } else if(!config.cloud())proceed(ticket,screen,Plan.local(config.goal,screen));
            else {
                if(!config.vision && screen.webTitleOnly()){
                    host.render("等待网页内容…",false,false);
                    ui.postDelayed(()->settleWeb(ticket,screen,0),650);
                    return;
                }
                if(!config.vision){request(ticket,screen);return;}
                preview(ticket,screen);
            }
        }catch(Exception e){fail(e);}
    }
    private void preview(int ticket,Screen screen) {
        host.render("正在获取本机预览…",false,false);
        host.capture(screen,image->{
            if(ticket!=generation)return;
            if(image==null && (!config.vision || screen.items.isEmpty() || screen.webTitleOnly())){
                finish("当前窗口无法安全截图，未发送图像。");return;
            }
            frame=image;host.preview(image,null);
            host.render(image==null?"无法安全截图。改为只分享本轮过滤后的控件名称和任务记录？不发送图像。":
                "核对本次图像与控件名称后分享给所选模型。",true,false);
            approval=()->{
                try{
                    if(!screen.same(screen()))throw new Exception("页面已变，取消分享。");
                    host.preview(null,null);request(ticket,screen);
                }catch(Exception e){fail(e);}
            };
        });
    }
    // One local preview on a text-only run requires a separate gesture
    // from the user. It grants neither ongoing capture nor pointer control.
    private void offerPreview(int ticket,Screen current){
        if(Build.VERSION.SDK_INT<34 || current.protectedContent || !config.cloud() || config.vision){
            finish("无法读取网页正文，请检查页面。");return;
        }
        host.render("网页正文不可读。允许在本机预览一次窗口截图？发送前会再次询问。",true,false);
        approval=()->{
            try{
                if(ticket!=generation || !current.same(screen()))throw new Exception("窗口已变化，取消预览。");
                preview(ticket,current);
            }catch(Exception e){fail(e);}
        };
    }
    private void request(int ticket,Screen screen)throws Exception{
        String payload=Plan.payload(context,config,screen,history,frame==null?null:frame.jpeg);
        Plan worker=new Plan();request=worker;
        host.render("正在规划 · 第 "+calls+" 步",false,false);
        new Thread(()->{
            try{
                String raw=worker.ask(config,payload);
                ui.post(()->{
                    if(ticket!=generation)return;
                    try {
                        boolean oneShot=frame!=null && !config.vision;
                        Plan.Step step=Plan.decode(new JSONObject(raw),screen,config.vision && frame!=null);
                        if(oneShot && step.item!=null){finish("单次读图只用于回答，未执行操作。");return;}
                        proceed(ticket,screen,step);
                    }
                    catch(Exception e){fail(e);}
                });
            }catch(Exception e){ui.post(()->{if(ticket==generation)fail(e);});}
        }).start();
    }
    private void proceed(int ticket,Screen screen,Plan.Step step) {
        if(ticket!=generation)return;
        if(step.item==null) {finish(("done".equals(step.op)?"模型答复 · ":"需要协助 · ")+step.summary);return;}
        if("read".equals(step.op)){finish("读取到 · "+step.item.name);return;}
        for(int i=0;i<sent.size();i++) if(sent.get(i).equals(step.describe()) && (step.review() || dispatches.get(i).same(screen))) {
            finish("已阻止重复操作。");return;
        }
        if(sent.size()>=limit()) {finish("达到操作次数上限。");return;}
        Runnable run=()->{
            host.preview(null,null);host.render("执行 · "+step.describe(),false,false);
            host.uncover(screen,step);
            ui.postDelayed(()->{
                if(ticket!=generation)return;
                try {
                    Screen fresh=screen();
                    if(!fresh.same(screen) && !fresh.allowsUnchangedTab(screen,step)){
                        // This approval cannot be reused. A transient banner
                        // may have disappeared while the model was thinking.
                        // Only re-plan before dispatch, with a new review.
                        if(config.cloud() && !config.demo && !config.vision && drift++<2 &&
                            fresh.app.equals(screen.app) && fresh.window==screen.window &&
                            fresh.document.equals(screen.document) && !fresh.protectedContent){
                            host.render("窗口有变化，已取消旧操作，正在重新读取…",false,false);
                            ui.postDelayed(()->observe(ticket),750);
                            return;
                        }
                        finish("窗口已变化，已取消旧操作。");return;
                    }
                    drift=0;
                    sent.add(step.describe());
                    dispatches.add(screen);
                    if(step.path!=null) {
                        host.capture(fresh,image->{
                            if(ticket!=generation)return;
                            try {
                                if(image==null || frame==null || !frame.jpeg.equals(image.jpeg) || !fresh.same(screen()))
                                    throw new Exception("窗口图像已变化，手势取消。");
                                host.gesture(image,step.path);
                                ui.postDelayed(()->verify(ticket,screen,step,0),1700);
                            }catch(Exception e){fail(e);}
                        });
                    } else {
                        host.apply(fresh,step);
                        // Avoid asking WebView for a virtual subtree in the
                        // middle of its document swap.
                        boolean webPress=!fresh.origin.isEmpty() && "press".equals(step.op);
                        ui.postDelayed(()->verify(ticket,screen,step,0),webPress?2200:500);
                    }
                }catch(Exception e){fail(e);}
            },300);
        };
        if(!config.demo && step.review()) {
            approval=run;if(step.path!=null)host.preview(frame,step.path);
            host.render("请核对 · "+screen.app+"\n#"+step.item.id+"  "+step.describe(),true,false);
        } else run.run();
    }
    private void verify(int ticket,Screen before,Plan.Step step,int attempt) {
        if(ticket!=generation)return;
        try {
            if(!before.origin.isEmpty() && "press".equals(step.op))host.refreshWebTree();
            Screen after=screen();
            if(before.origin.isEmpty() && step.path==null && attempt<6 && before.same(after)){
                host.render("正在核对窗口变化…",false,false);
                ui.postDelayed(()->verify(ticket,before,step,attempt+1),350);
                return;
            }
            if(!before.origin.isEmpty() && "press".equals(step.op) && attempt<45 && before.same(after)) {
                host.render("等待网页响应 · "+(attempt+1)+" 秒 · 不重复点击",false,false);
                ui.postDelayed(()->verify(ticket,before,step,attempt+1),1000);
                return;
            }
            if(step.path!=null && after.same(before)) {
                host.capture(after,current->{
                    if(ticket!=generation)return;
                    if(current==null || frame==null || frame.jpeg.equals(current.jpeg)){
                        finish("未能核对画面变化，已停止。");return;
                    }
                    frame=null;history.add("gesture · 画面变化，操作效果待核对");
                    ui.postDelayed(()->observe(ticket),850);
                });
                return;
            }
            frame=null;
            boolean edit="replace".equals(step.op),verified=false;
            if(edit)for(Screen.Item item:after.items) if(Objects.equals(step.item.node,item.node) &&
                step.item.name.equals(item.name) && item.value.equals(step.text))verified=true;
            if((edit && !verified) || after.same(before)) {finish("未核对到变化，已停止。请检查目标，避免重试。");return;}
            String evidence=verified?"已回读核对输入":"窗口已变化，操作效果待核对";
            if(step.item.timerDigit){
                String time=after.timerReading();
                if(time.isEmpty() || time.equals(before.timerReading())){finish("未核对到计时器读数变化。");return;}
                evidence="当前计时器草稿 · "+time;
            }
            history.add(step.op+" "+step.item.name+" · "+evidence);
            if(!config.demo && !config.cloud())finish(evidence);
            else if(!before.origin.isEmpty() && "press".equals(step.op)){
                host.render("等待网页内容…",false,false);
                ui.postDelayed(()->settleWeb(ticket,after,0),650);
            }
            else if(!before.origin.isEmpty())ui.postDelayed(()->observe(ticket),900);
            else observe(ticket);
        }catch(Exception e){fail(e);}
    }
    // A WebView can publish the destination URL and title while its
    // accessibility subtree still belongs to a loading document. Re-read
    // without repeating the press or sending a skeleton to the planner.
    private void settleWeb(int ticket,Screen last,int attempt){
        if(ticket!=generation)return;
        try {
            host.refreshWebTree();
            Screen current=screen();
            boolean empty=current.webTitleOnly() && !config.vision;
            if(attempt<7 && (empty || !current.same(last))){
                ui.postDelayed(()->settleWeb(ticket,current,attempt+1),600);
                return;
            }
            if(empty){offerPreview(ticket,current);return;}
            observe(ticket);
        }catch(Exception e){fail(e);}
    }
}
