package app.openskydive.agent;

import android.accessibilityservice.AccessibilityService;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.content.Intent;
import android.os.Build;
import android.view.*;
import android.view.accessibility.*;
import android.widget.*;
import java.net.URL;
import static app.openskydive.agent.Main.*;

public final class Access extends AccessibilityService implements Runner.Host {
    static Access instance;
    private WindowManager manager;
    private LinearLayout panel;
    private TextView status;
    private Button confirm,pause,next;
    private boolean switching,imageScope;
    private ImageView image;
    private SpeechSession speech;
    private WindowManager.LayoutParams layout;
    private Runner runner;
    private String selected,candidate;
    private int window;
    private boolean held,ended;
    private String notice;
    @Override protected void onServiceConnected(){instance=this;manager=getSystemService(WindowManager.class);}
    @Override public void onInterrupt(){close();}
    @Override public void onDestroy(){close();if(instance==this)instance=null;super.onDestroy();}
    @Override public void onAccessibilityEvent(AccessibilityEvent event) {
        // Content, selection and scroll events invalidate the framework node
        // cache. Only window state changes may alter the selected scope.
        if(event.getEventType()!=AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED)return;
        if(panel==null || ended || held)return;
        String app=Screen.str(event.getPackageName());
        if(app.equals(getPackageName()))return;
        if(runner==null || switching)showCandidate(app);
        else if(!selected.equals(app) || event.getWindowId()!=window) {
            runner.stop();
            render("前台窗口已切换，任务停止。",false,true);
        }
    }
    private boolean allowed(String app) {
        return !app.isEmpty() && !app.equals(getPackageName()) && !app.equals("android") &&
            !app.matches("(?i).*(settings|systemui|permissioncontroller|packageinstaller|keyguard|launcher|keyboard|inputmethod|password|authenticator|bitwarden|keepass|1password|wallet|bank|termux|installer|payment|securitycenter).*");
    }
    private void showCandidate(String app) {
        candidate=allowed(app)?app:null;
        status.setText(candidate==null?"切换到目标应用后开始":candidate+"\n"+notice+
            (switching?"\n继续原任务，同时沿用以下记录\n"+runner.transferSummary():""));
        confirm.setEnabled(candidate!=null);
    }
    void arm(Plan.Config config) throws Exception {
        close();ended=false;held=false;switching=false;imageScope=config.vision;
        notice=config.cloud() ? "将任务、控件名称及操作记录发往 "+new URL(config.endpoint).getHost():"仅在本机处理";
        panel=new LinearLayout(this);panel.setOrientation(LinearLayout.VERTICAL);
        panel.setBackground(rounded(this,0xfffbfcf8,20));int pad=dp(this,14);panel.setPadding(pad,pad,pad,pad);
        LinearLayout top=row(this);add(panel,top,0);
        part(top,text(this,"OpenSkyDive",15),1);
        Button move=button(this,"上下移",false);part(top,move,0);
        move.setOnClickListener(v->{
            layout.gravity=((layout.gravity&Gravity.VERTICAL_GRAVITY_MASK)==Gravity.TOP?Gravity.BOTTOM:Gravity.TOP)|Gravity.CENTER_HORIZONTAL;
            manager.updateViewLayout(panel,layout);
        });
        image=new ImageView(this);image.setVisibility(View.GONE);image.setAdjustViewBounds(true);
        image.setMaxHeight(getResources().getDisplayMetrics().heightPixels/3);
        add(panel,image,5);
        status=text(this,"",14);status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        ScrollView details=new ScrollView(this);details.addView(status);
        panel.addView(details,-1,dp(this,91));
        LinearLayout buttons=row(this);add(panel,buttons,6);
        confirm=button(this,config.cloud()?"共享并开始":"开始",true);
        pause=button(this,"暂停",false);pause.setVisibility(View.GONE);
        Button stop=button(this,"停止",false);
        next=button(this,"换窗口",false);next.setVisibility(View.GONE);
        part(buttons,confirm,1);part(buttons,next,1);part(buttons,pause,1);part(buttons,stop,1);
        next.setOnClickListener(v->{
            if(!held || runner==null)return;
            if(speech!=null){speech.close();speech=null;}
            switching=true;held=false;
            next.setVisibility(View.GONE);pause.setVisibility(View.GONE);
            confirm.setVisibility(View.VISIBLE);confirm.setText("在新窗口继续");
            showCandidate("");
        });
        stop.setOnClickListener(v->close());
        showCandidate("");
        confirm.setOnClickListener(v->{
            if(runner!=null && !switching){runner.approve();return;}
            AccessibilityNodeInfo root=getRootInActiveWindow();
            if(root==null || candidate==null || !candidate.equals(Screen.str(root.getPackageName()))) {
                showCandidate(root==null?"":Screen.str(root.getPackageName()));return;
            }
            selected=candidate;window=root.getWindowId();
            if(switching){
                switching=false;pause.setText("暂停");confirm.setText("允许这一步");
                runner.handoff();return;
            }
            runner=new Runner(this,config,this);
            if(config.talk){
                speech=new SpeechSession(this,words->{
                    if(runner==null || ended)return;
                    if(words.equals("停止")||words.equals("stop"))close();
                    else if((!held && (words.equals("暂停")||words.equals("pause"))) ||
                            (held && (words.equals("继续")||words.equals("resume"))))pause.performClick();
                },msg->{if(panel!=null)status.setText(msg);});
                speech.start();
            }
            confirm.setText("允许这一步");runner.start();
        });
        pause.setOnClickListener(v->{
            if(runner==null || ended)return;
            held=!held;pause.setText(held?"继续":"暂停");
            if(held){runner.pause();render("已暂停，继续将重新读取原窗口。",false,false);}
            else runner.start();
        });
        WindowManager.LayoutParams lp=new WindowManager.LayoutParams(
            Math.min(getResources().getDisplayMetrics().widthPixels-dp(this,20),dp(this,430)),
            WindowManager.LayoutParams.WRAP_CONTENT,WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE|WindowManager.LayoutParams.FLAG_SECURE,PixelFormat.TRANSLUCENT);
        layout=lp;lp.gravity=Gravity.BOTTOM|Gravity.CENTER_HORIZONTAL;lp.y=dp(this,20);
        try{manager.addView(panel,lp);}catch(RuntimeException e){panel=null;throw e;}
    }
    @Override public Screen observe() throws Exception {return Screen.capture(getRootInActiveWindow(),selected,window,imageScope);}
    @Override public void apply(Screen fresh,Plan.Step step) throws Exception {
        android.graphics.Point point=fresh.webTap(step);
        if(point==null){fresh.dispatch(step);return;}
        int[] at=new int[2];panel.getLocationOnScreen(at);
        if(new Rect(at[0],at[1],at[0]+panel.getWidth(),at[1]+panel.getHeight()).contains(point.x,point.y))
            throw new Exception("浮条遮挡了目标，请移开浮条。");
        android.graphics.Path path=new android.graphics.Path();path.moveTo(point.x,point.y);
        android.accessibilityservice.GestureDescription gesture=new android.accessibilityservice.GestureDescription.Builder()
            .addStroke(new android.accessibilityservice.GestureDescription.StrokeDescription(path,0,75)).build();
        if(!dispatchGesture(gesture,null,null))throw new Exception("系统拒绝了网页点击。");
    }
    @Override public void capture(Screen view,java.util.function.Consumer<Frame> cb) {
        Frame.capture(this,view,cb);
    }
    @Override public void preview(Frame frame,int[] path) {
        if(image==null)return;
        image.setImageBitmap(frame==null?null:frame.annotated(path));
        image.setVisibility(frame==null?View.GONE:View.VISIBLE);
    }
    @Override public void gesture(Frame frame,int[] path)throws Exception {
        int[] at=new int[2];panel.getLocationOnScreen(at);
        frame.dispatch(this,path,new Rect(at[0],at[1],at[0]+panel.getWidth(),at[1]+panel.getHeight()));
    }
    @Override public void render(String message,boolean review,boolean finished) {
        if(panel==null)return;
        ended=finished;status.setText(message);
        ((ScrollView)status.getParent()).scrollTo(0,0);
        confirm.setVisibility(review?View.VISIBLE:View.GONE);
        pause.setVisibility(finished?View.GONE:View.VISIBLE);
        next.setVisibility(held && !finished?View.VISIBLE:View.GONE);
        if(speech!=null && (review||finished))speech.say(review?"请核对这一步":message);
        if(finished){
            if(speech!=null)speech.stopListening();
            confirm.setOnClickListener(null);runner=null;
        }
    }
    private void close() {
        if(runner!=null)runner.stop();runner=null;
        if(speech!=null){speech.close();speech=null;}
        if(panel!=null)manager.removeView(panel);
        image=null;layout=null;
        panel=null;confirm=null;pause=null;next=null;status=null;candidate=null;selected=null;
    }
}
