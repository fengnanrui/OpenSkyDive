package app.openskydive.agent;

import android.app.*;
import android.os.*;
import android.view.accessibility.*;
import org.json.JSONObject;
import java.util.*;

public final class Checks extends Instrumentation implements Runner.Host {
    private final String pkg="app.openskydive.checks";
    private UiAutomation automation;
    private int window;
    private Runner runner;
    private volatile String status="";
    private volatile boolean review,ended;
    private final StringBuilder report=new StringBuilder();
    private int count;
    private String audioInput;
    @Override public void onCreate(Bundle args) {
        super.onCreate(args);
        if(args!=null)audioInput=args.getString("pcm");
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
    private void duplexTests()throws Exception{
        android.content.res.AssetManager files=getContext().getAssets();
        if(!Arrays.asList(files.list("")).contains("talk.zip"))return;
        ArrayList<String> commands=new ArrayList<>();
        try(OfflineTalk talk=new OfflineTalk(files.open("talk.zip"),commands::add)){
            String[] cases={"working","other","p","r","s"};
            String[] expected={"","","pause","resume","stop"};
            for(int i=0;i<cases.length;i++){
                talk.say("正在处理");
                check(talk.playing(),"native AudioTrack running before "+cases[i]);
                commands.clear();
                try(java.io.InputStream in=files.open(cases[i]+".pcm")){
                    byte[] part=new byte[640];
                    while(in.read(part)==640){
                        for(int n=0;n<640;n+=2){
                            int sample=((part[n]&255)|(part[n+1]<<8))*3/4;
                            part[n]=(byte)sample;part[n+1]=(byte)(sample>>8);
                        }
                        talk.input(part);
                        Thread.sleep(20);
                    }
                }
                for(int k=0;k<13;k++)talk.input(new byte[640]);
                check(expected[i].isEmpty()?commands.isEmpty():commands.equals(Collections.singletonList(expected[i])) && !talk.playing(),
                    "local acoustic recognition "+cases[i]+" -> "+commands);
            }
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
            check("stop".equals(SpeechSession.command("请停止！",false)) && "pause".equals(SpeechSession.command("Please pause.",false)),"stop or pause on partial speech");
            check(SpeechSession.command("继续",false).isEmpty() && "resume".equals(SpeechSession.command("继续执行。",true)),"resume only on final speech");
            check(SpeechSession.command("确认",true).isEmpty() && SpeechSession.command("已暂停",false).isEmpty(),"no spoken approval or pause echo");
            check(Screen.setupDigit("com.android.deskclock:id/timer_setup_digit_4","4","android.widget.Button") &&
                !Screen.setupDigit("com.android.deskclock:id/timer_setup_digit_4","5","android.widget.Button") &&
                !Screen.setupDigit("com.android.deskclock:id/timer_setup_delete","4","android.widget.Button"),"timer draft excludes ambiguous and delete keys");
            check("stop".equals(SpeechSession.command("请停止 。",true)) &&
                "pause".equals(SpeechSession.command("Please pause !",true)) &&
                SpeechSession.command("暂停 。然后读完",true).isEmpty(),"space before trailing speech punctuation");
            check("resume".equals(SpeechSession.command("繼續。",true)) && "resume".equals(SpeechSession.command("继续 。",true)) &&
                SpeechSession.command("继续 。",false).isEmpty(),"resume requires final input despite punctuation");
            Plan.Config other=new Plan.Config("test","https://example.org/v1/chat/completions","sample","sample",false);
            reject(()->new Conversation(other,v->{},v->{}),"never send custom provider keys to voice API");
            Plan.Config official=new Plan.Config("test","https://api.openai.com/v1/chat/completions","sample","sample",false);
            List<String> messages=new ArrayList<>();
            try(Conversation chat=new Conversation(official,messages::add,messages::add)){
                byte[] loud=new byte[640];Arrays.fill(loud,(byte)32);
                for(int i=0;i<6;i++){chat.input(loud);chat.input(new byte[640]);}
                waitForIdleSync();
                check(messages.isEmpty(),"isolated impacts do not interrupt speech");
                for(int i=0;i<8;i++)chat.input(loud);
                runOnMainSync(chat::reset);
                for(int i=0;i<34;i++)chat.input(new byte[640]);
                runOnMainSync(chat::stopListening);
                for(int i=0;i<8;i++)chat.input(loud);
                waitForIdleSync();
                check(Collections.frequency(messages,"interrupt")==1 && messages.stream().noneMatch(v->v.contains("转写")),
                    "resume drops unfinished speech and closed input cannot interrupt");
            }
            VoiceTurn echo=new VoiceTurn();echo.begin();echo.speak("准备继续执行",100);
            check(echo.hear("继续 。",true,110).isEmpty(),"ignore punctuated resume in active feedback");
            echo.ended(120);
            check(echo.hear("继续 。",true,130).isEmpty(),"ignore punctuated resume in feedback tail");
            VoiceTurn turn=new VoiceTurn();turn.begin();turn.speak("准备继续执行",100);
            check(turn.hear("继续",true,130).isEmpty(),"own voice cannot resume");
            turn.ended(160);turn.speak("已收到指令",170);
            check(turn.hear("继续",true,210).isEmpty(),"ignore previous playback tail");
            check(turn.hear("请先暂停",false,220).equals("pause") && turn.hear("继续",true,240).isEmpty(),"partial pause consumes the turn");
            check(turn.hear("停止",false,250).equals("stop"),"stop overrides partial result");
            turn.begin();
            check(turn.hear("改成",false,1100).equals("interrupt") && turn.hear("改成找下一章",true,1200).equals("edit:找下一章"),"interrupt and keep a final correction");
            turn.begin();
            check(turn.hear("改成确认",true,1300).equals("pause"),"correction cannot approve");
            turn.begin();
            check(turn.hear("改成",false,1500).equals("interrupt") && turn.hear("继续",true,1700).equals("pause"),"revised correction cannot accidentally resume");
            java.util.regex.Pattern route=java.util.regex.Pattern.compile(Plan.read(getTargetContext().getAssets().open("route.txt")).trim());
            java.util.regex.Pattern denied=java.util.regex.Pattern.compile(Plan.read(getTargetContext().getAssets().open("restricted.txt")).trim(),java.util.regex.Pattern.CASE_INSENSITIVE);
            String host="https://docs.example.org";
            check(Reading.article(route,denied,host,host+"/guide/start","Next") &&
                !Reading.article(route,denied,host,host+".other.org/guide/start","Next") &&
                !Reading.article(route,denied,host,host+"/guide/delete","Next") &&
                !Reading.article(route,denied,host,host+"/page/edit#x","Next"),"constrain article reads");
            java.util.regex.Pattern unsafe=java.util.regex.Pattern.compile(Plan.read(getTargetContext().getAssets().open("unsafe-pick.txt")).trim(),java.util.regex.Pattern.CASE_INSENSITIVE);
            check(Region.permitted("选中“蓝色分组”","蓝色分组",unsafe) && !Region.permitted("点击“Submit”","Submit",unsafe)
                    && !Region.permitted("选中蓝色","蓝色",unsafe) && !Region.permitted("点击“确认”","确认",unsafe),"select explicit benign labels only");
            duplexTests();
            if(audioInput!=null){
                turn.begin();turn.speak("正在规划",1500);
                check(!turn.interruptPlayback(new byte[4096]),"silence keeps playback");
                byte[] audio=android.util.Base64.decode(audioInput,android.util.Base64.DEFAULT);
                boolean quiet=false;
                for(int i=0;i+640<=audio.length;i+=640)
                    if(turn.interruptPlayback(Arrays.copyOfRange(audio,i,i+640))){quiet=true;break;}
                check(quiet,"local synthetic PCM interrupted the speaking state");
            }
            String reply="{\"choices\":[{\"finish_reason\":\"stop\",\"message\":{\"content\":\"answer\"}}]}";
            check(Plan.response(reply).equals("answer"),"complete response accepted");
            reject(()->Plan.response(reply.replace("stop","length")),"truncated answer rejected");
            reject(()->Plan.response(reply.replace("]}",",{}]}")),"multiple choices rejected");
            Plan.Config direct=new Plan.Config("read","https://api.openai.com/v1/chat/completions","dummy","example",false);
            JSONObject request=new JSONObject(Plan.payload(getTargetContext(),direct,initial,new ArrayList<>()));
            check(!request.getBoolean("store") && !request.toString().contains("dummy"),"no credential or storage in direct payload");
            JSONObject readOnly=new JSONObject(Plan.payload(getTargetContext(),direct,initial,new ArrayList<>(),"fixture"));
            String imagePrompt=readOnly.getJSONArray("messages").getJSONObject(0).getString("content");
            String imageItems=readOnly.getJSONArray("messages").getJSONObject(1).getJSONArray("content").getJSONObject(0).getString("text");
            check(imagePrompt.contains("Read-only image") && !imageItems.contains("gesture"),"one-shot preview grants no gesture control");
            Screen page=new Screen(pkg,window);
            page.origin="example.org";page.document="https://example.org/";
            page.items.add(new Screen.Item(1,"Report","android.webkit.WebView","",null,"scrollDown"));
            check(page.webTitleOnly(),"no planning from a document title alone");
            page.items.add(new Screen.Item(2,"Summary","android.widget.TextView","",null));
            check(!page.webTitleOnly(),"visible document text available");
            Screen tabs=new Screen(pkg,window);
            tabs.items.add(new Screen.Item(1,"Timer","Tab","",null,"press"));
            tabs.items.get(0).navigation=true;
            Plan.Step choose=Plan.local("press Timer",tabs);
            Screen fresh=new Screen(pkg,window);
            fresh.items.add(new Screen.Item(1,"Timer","Tab","",null,"press"));
            fresh.items.get(0).navigation=true;
            fresh.items.add(new Screen.Item(2,"Now","Label","",null));
            check(!fresh.same(tabs) && fresh.allowsUnchangedTab(tabs,choose),"unrelated clock tick does not invalidate native tab");
            fresh.protectedContent=true;
            check(!fresh.allowsUnchangedTab(tabs,choose),"protected content blocks tab exception");
            fresh.protectedContent=false;
            fresh.items.get(0).bounds.set(4,4,12,12);
            check(!fresh.allowsUnchangedTab(tabs,choose),"moved tab cancels action");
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
            check(Reading.keyword("search blue sky","blue sky") && !Reading.keyword("search blue","irrelevant")
                && !Reading.keyword("search xyz&delete","xyz&delete"),"search terms bound to literal text");
            reject(()->Region.bounds(new org.json.JSONArray("[-0.5,0,1,1]"),300,300),"off-page region refused");
            new WebSurfaces(this).run();
            check(true,"isolated iframe tap and native canvas drawing with independent document receipts");
            out.putString("stream",report.toString()+"PASSED "+count+"\n");finish(Activity.RESULT_OK,out);
        }catch(Throwable e) {
            out.putString("stream",report.toString()+android.util.Log.getStackTraceString(e));finish(Activity.RESULT_CANCELED,out);
        }
    }
}
