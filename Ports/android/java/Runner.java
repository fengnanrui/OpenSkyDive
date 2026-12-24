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
    }
    private final Handler ui=new Handler(Looper.getMainLooper());
    private final Context context;
    private final Plan.Config config;
    private final Host host;
    private final List<String> history=new ArrayList<>(),sent=new ArrayList<>();
    private final List<Screen> dispatches=new ArrayList<>();
    private Plan request;
    private int generation,calls;
    private Runnable approval;
    private boolean ended;
    Runner(Context ctx,Plan.Config config,Host host) {
        this.context=ctx;this.config=config;this.host=host;
    }
    void pause() {
        generation++;
        ui.removeCallbacksAndMessages(null);
        if(request!=null)request.cancel();
        request=null;approval=null;
    }
    void stop(){pause();ended=true;dispatches.clear();sent.clear();history.clear();}
    void start(){
        if(ended)return;
        pause(); observe(generation);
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
            if(++calls>11){finish("达到规划次数上限。");return;}
            host.render("正在读取 · 第 "+calls+" 步",false,false);
            Screen screen=host.observe();
            if(config.demo) {
                if(screen.items.get(2).name.equals("Preview: "+config.goal)) {finish("已核对预览 · "+config.goal);return;}
                String command=screen.items.get(0).value.equals(config.goal) ? "press Preview":"replace Draft="+config.goal;
                proceed(ticket,screen,Plan.local(command,screen));
            } else if(!config.cloud())proceed(ticket,screen,Plan.local(config.goal,screen));
            else {
                String payload=Plan.payload(context,config,screen,history);
                Plan worker=new Plan();request=worker;
                host.render("正在规划 · 第 "+calls+" 步",false,false);
                new Thread(()->{
                    try {
                        String raw=worker.ask(config,payload);
                        ui.post(()->{
                            if(ticket!=generation)return;
                            try {proceed(ticket,screen,Plan.decode(new JSONObject(raw),screen));}
                            catch(Exception e){fail(e);}
                        });
                    } catch(Exception e) {ui.post(()->{if(ticket==generation)fail(e);});}
                }).start();
            }
        }catch(Exception e){fail(e);}
    }
    private void proceed(int ticket,Screen screen,Plan.Step step) {
        if(ticket!=generation)return;
        if(step.item==null) {finish(("done".equals(step.op)?"模型答复 · ":"需要协助 · ")+step.summary);return;}
        if("read".equals(step.op)){finish("读取到 · "+step.item.name);return;}
        for(int i=0;i<sent.size();i++) if(sent.get(i).equals(step.describe()) && (step.review() || dispatches.get(i).same(screen))) {
            finish("已阻止重复操作。");return;
        }
        if(sent.size()>=10) {finish("达到操作次数上限。");return;}
        Runnable run=()->{
            host.render("执行 · "+step.describe(),false,false);
            ui.postDelayed(()->{
                if(ticket!=generation)return;
                try {
                    Screen fresh=host.observe();
                    if(!fresh.same(screen)){finish("窗口已变化，已取消旧操作。");return;}
                    sent.add(step.describe());
                    dispatches.add(screen);
                    host.apply(fresh,step);
                    ui.postDelayed(()->verify(ticket,screen,step),500);
                }catch(Exception e){fail(e);}
            },300);
        };
        if(!config.demo && step.review()) {
            approval=run;
            host.render("请核对 · "+screen.app+"\n#"+step.item.id+"  "+step.describe(),true,false);
        } else run.run();
    }
    private void verify(int ticket,Screen before,Plan.Step step) {
        if(ticket!=generation)return;
        try {
            Screen after=host.observe();
            boolean edit="replace".equals(step.op),verified=false;
            if(edit)for(Screen.Item item:after.items) if(Objects.equals(step.item.node,item.node) &&
                step.item.name.equals(item.name) && item.value.equals(step.text))verified=true;
            if((edit && !verified) || after.same(before)) {finish("未核对到变化，已停止。请检查目标，避免重试。");return;}
            String evidence=verified?"已回读核对输入":"窗口已变化，操作效果待核对";
            history.add(step.op+" "+step.item.name+" · "+evidence);
            if(config.demo || config.cloud())observe(ticket);else finish(evidence);
        }catch(Exception e){fail(e);}
    }
}
