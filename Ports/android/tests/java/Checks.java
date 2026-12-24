package app.openskydive.agent;

import android.app.*;
import android.os.*;
import android.view.accessibility.*;
import org.json.JSONObject;
import java.util.*;
import java.io.*;
import java.nio.file.Files;

public final class Checks extends Instrumentation implements Runner.Host {
    private final String pkg="app.openskydive.checks";
    private UiAutomation automation;
    private int window;
    private Runner runner;
    private volatile String status="";
    private volatile boolean review,ended;
    private final StringBuilder report=new StringBuilder();
    private int count;
    private boolean modelFixture;
    @Override public void onCreate(Bundle args) {
        super.onCreate(args);
        modelFixture=args!=null && "yes".equals(args.getString("fixture"));
        start();
    }
    private void check(boolean pass,String name) throws Exception {
        if(!pass)throw new Exception(name+" / "+status);
        count++;report.append("PASS ").append(name).append("\n");
    }
    private interface Throwing {void run()throws Exception;}
    private void reject(Throwing t,String name)throws Exception {
        try { t.run(); }catch(Exception e){check(true,name);return;}
        check(false,name);
    }
    @Override public Screen observe()throws Exception {
        return Screen.capture(automation.getRootInActiveWindow(),pkg,window);
    }
    @Override public void apply(Screen fresh,Plan.Step step)throws Exception {fresh.dispatch(step);}
    @Override public void render(String message,boolean approve,boolean done){status=message;review=approve;ended=done;}
    private void startGoal(String text)throws Exception {
        runner=new Runner(getTargetContext(),new Plan.Config(text,"","","",false),this);
        runOnMainSync(runner::start);
    }
    private void liveModel() throws Exception {
        File folder=getTargetContext().getExternalFilesDir(null);
        List<String> history=new ArrayList<>();
        Plan.Config task=new Plan.Config("Fill Draft with Juniper, preview it, then report the confirmed preview.","","","fixture",false);
        for(int i=0;i<3;i++) {
            Screen before=observe();
            Screen subset=new Screen(pkg,window);
            for(Screen.Item item:before.items)if(Arrays.asList("Draft","Preview","Waiting","Preview: Juniper").contains(item.name)) subset.items.add(item);
            String payload=Plan.payload(getTargetContext(),task,subset,history);
            File query=new File(folder,"request"+i+".json"),reply=new File(folder,"reply"+i+".json");
            File part=new File(folder,"request.partial");
            Files.write(part.toPath(),payload.getBytes("UTF-8"));
            Files.move(part.toPath(),query.toPath());
            for(int n=0;!reply.exists() && n<600;n++)Thread.sleep(200);
            JSONObject response=new JSONObject(Plan.read(new FileInputStream(reply)));
            String raw=response.getJSONArray("choices").getJSONObject(0).getJSONObject("message").getString("content");
            Plan.Step step=Plan.decode(new JSONObject(raw),subset);
            if(i==2) {
                check(step.op.equals("done") && step.summary.contains("Juniper") && before.items.stream().anyMatch(n->n.name.equals("Preview: Juniper")),"model and UI agree on result");
                return;
            }
            check(i==0 ? step.op.equals("replace") && step.item.name.equals("Draft") && step.text.equals("Juniper")
                : step.op.equals("press") && step.item.name.equals("Preview"),"model target matches fixture");
            Screen fresh=observe();check(fresh.same(before),"fresh window");
            fresh.dispatch(step);Thread.sleep(600);
            Screen after=observe();
            check(i==0 ? after.items.stream().anyMatch(n->n.name.equals("Draft") && n.value.equals("Juniper"))
                  : after.items.stream().anyMatch(n->n.name.equals("Preview: Juniper")),"model action readback");
            history.add(step.op+" "+step.item.name+" verified");
        }
    }
    @Override public void onStart() {
        Bundle out=new Bundle();
        try {
            automation=getUiAutomation();
            AccessibilityNodeInfo active=null;
            for(int i=0;i<40;i++) {
                active=automation.getRootInActiveWindow();
                if(active!=null && pkg.contentEquals(active.getPackageName())) break;
                Thread.sleep(100);
            }
            final AccessibilityNodeInfo root=active;
            check(root!=null && pkg.contentEquals(root.getPackageName()),"separate application in foreground "+(root==null?"no root":root.getPackageName()));
            window=root.getWindowId();
            if(modelFixture) {
                liveModel();
                out.putString("stream",report.toString()+"PASSED "+count+"\n");finish(Activity.RESULT_OK,out);return;
            }
            Screen initial=observe();
            for(Screen.Item item:initial.items)report.append(item.name+" "+item.ops+"\n");
            check(initial.items.stream().noneMatch(i->i.name.equals("Protected")),"password omitted");
            reject(()->Screen.capture(root,"different",window),"foreign package rejected");
            reject(()->Screen.capture(root,pkg,window+1),"foreign window rejected");
            reject(()->Plan.local("填写 Draft=密码",initial),"secret refused");
            reject(()->Plan.decode(new JSONObject("{\"operation\":\"press\",\"target\":484,\"summary\":\"go\"}"),initial),"unknown target refused");
            reject(()->new Plan.Config("test","http://example.org/v1/chat/completions","sample","sample",false),"plaintext refused");
            Screen labels=new Screen(pkg,window);
            labels.items.add(new Screen.Item(1,"Timer","Button","",null,"press"));
            labels.items.add(new Screen.Item(2,"TIMER","Label","",null,"press"));
            check(Plan.local("read TIMER",labels).item.id==2,"prefer exact case for identical read-only labels");
            reject(()->Plan.local("press Timer",labels),"duplicate press requires a unique target");
            List<String> moved=Runner.recentResults(Arrays.asList("A","B","C","D"));
            moved.add("E");
            check(Runner.recentResults(moved).equals(Arrays.asList("Prior window: C","Prior window: D","Prior window: E")),"handoff carries only three individual receipts");
            JSONObject stroke=new JSONObject("{\"operation\":\"gesture\",\"target\":0,\"path\":[10,20,30,40],\"summary\":\"line\"}");
            reject(()->Plan.decode(stroke,initial),"no gestures without image scope");
            check(Plan.decode(stroke,initial,true).review(),"visual action requires approval");
            stroke.getJSONArray("path").put(3,1001);
            reject(()->Plan.decode(stroke,initial,true),"off-window gesture refused");
            check(new Plan.Config(String.join("",Collections.nCopies(20,"long request ")),"","","",false).goal.length()>200,"long live request accepted");
            startGoal("填写 Draft=Willow");
            check(review && !ended,"review before external write");
            runOnMainSync(()->{runner.approve();runner.pause();});
            Thread.sleep(850);
            check(observe().same(initial),"pause cancels queued action");
            runOnMainSync(runner::start);
            check(review,"resume requests fresh review");
            runOnMainSync(runner::approve);
            Thread.sleep(1300);
            Screen filled=observe();
            check(ended && status.contains("已回读") && filled.items.stream().anyMatch(i->i.value.equals("Willow")),"real edit readback");
            String payload=Plan.payload(getTargetContext(),new Plan.Config("test","","","",false),filled,new ArrayList<>());
            check(!payload.contains("Willow") && payload.contains("Draft"),"edit value stays local");
            startGoal("点击 Preview");
            check(review,"review before external press");
            Plan.Step change=Plan.local("填写 Draft=Cedar",filled);
            filled.dispatch(change);Thread.sleep(350);
            runOnMainSync(runner::approve);
            Thread.sleep(900);
            check(ended && status.contains("变化") && observe().items.stream().anyMatch(i->i.name.equals("Waiting")),"stale approval rejected");
            startGoal("点击 Preview");
            runOnMainSync(runner::approve);
            Thread.sleep(1200);
            check(ended && observe().items.stream().anyMatch(i->i.name.equals("Preview: Cedar")),"real press and changed label");
            startGoal("读取 Preview: Cedar");
            check(ended && !review && status.contains("Preview: Cedar"),"read without confirmation");
            startGoal("填写 Draft=Never");
            runOnMainSync(()->{runner.approve();runner.stop();});
            Thread.sleep(700);
            check(observe().items.stream().noneMatch(i->i.value.equals("Never")),"stop invalidates queued approval");
            out.putString("stream",report.toString()+"PASSED "+count+"\n");finish(Activity.RESULT_OK,out);
        }catch(Throwable e) {
            out.putString("stream",report.toString()+android.util.Log.getStackTraceString(e));finish(Activity.RESULT_CANCELED,out);
        }
    }
}
