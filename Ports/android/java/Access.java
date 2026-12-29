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
        if(panel==null || ended || held)return;
        if(event.getEventType()!=AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED){
            if((runner==null || switching) && candidate==null && !getPackageName().contentEquals(Screen.str(event.getPackageName()))){
                AccessibilityNodeInfo root=getRootInActiveWindow();
                if(root!=null)showCandidate(Screen.str(root.getPackageName()));
            }
            return;
        }
        String app=Screen.str(event.getPackageName());
        if(app.equals(getPackageName()))return;
        if(runner==null || switching)showCandidate(app);
        else if(!selected.equals(app) || event.getWindowId()!=window) {
            // WebView accessibility panes and transient announcements can
            // carry a synthetic window ID. Only the pinned active root
            // authorizes continued work, including a fresh check on dispatch.
            AccessibilityNodeInfo root=getRootInActiveWindow();
            if(root!=null && root.getWindowId()==window && selected.contentEquals(Screen.str(root.getPackageName())))return;
            runner.stop();
            render("前台窗口已切换，任务停止。",false,true);
        }
    }
    // Never search the address book. Match just the new note, locally and
    // byte-for-byte, before selecting a literal supplied by the user.
    void selectNote(String app,String answer,String focus){
        int start=answer.indexOf(focus);
        if(start<0 || focus.isEmpty())return;
        android.os.Handler ui=new android.os.Handler(getMainLooper());
        ui.postDelayed(new Runnable(){
            int retries=25;
            @Override public void run(){
                if(instance!=Access.this || panel!=null)return;
                AccessibilityNodeInfo root=getRootInActiveWindow();
                if(root!=null && app.contentEquals(Screen.str(root.getPackageName()))){
                    for(AccessibilityNodeInfo item:root.findAccessibilityNodeInfosByText(focus)){
                        if(!item.isEditable() || item.isPassword() || !item.isVisibleToUser() ||
                            !app.contentEquals(Screen.str(item.getPackageName())) || item.getText()==null || !answer.contentEquals(item.getText()))continue;
                        android.os.Bundle b=new android.os.Bundle();
                        b.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT,start);
                        b.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT,start+focus.length());
                        if(item.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION,b) && item.refresh() &&
                            item.getTextSelectionStart()==start && item.getTextSelectionEnd()==start+focus.length()){
                            Toast.makeText(Access.this,"已核对备注选区 · "+focus,Toast.LENGTH_SHORT).show();return;
                        }
                    }
                }else if(root!=null && !getPackageName().contentEquals(Screen.str(root.getPackageName())))return;
                if(--retries>0)ui.postDelayed(this,200);
                else Toast.makeText(Access.this,"未能核对备注选区",Toast.LENGTH_SHORT).show();
            }
        },300);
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
    // Some activities reuse a running task without issuing a window event.
    // Poll only the foreground package while the chooser is visible. No
    // controls or images are collected before the user starts the task.
    private final Runnable refreshCandidate=new Runnable(){
        @Override public void run(){
            if(panel==null || ended || (runner!=null && !switching))return;
            AccessibilityNodeInfo root=getRootInActiveWindow();
            String app=root==null?"":Screen.str(root.getPackageName());
            if(!java.util.Objects.equals(candidate,allowed(app)?app:null))showCandidate(app);
            panel.postDelayed(this,700);
        }
    };
    void arm(Plan.Config config) throws Exception {
        close();ended=false;held=false;switching=false;imageScope=config.vision;
        notice=config.cloud() ? "将任务、控件名称及操作记录发往 "+new URL(config.endpoint).getHost():"仅在本机处理";
        panel=new LinearLayout(this);panel.setOrientation(LinearLayout.VERTICAL);
        panel.setBackground(rounded(this,0xfffbfcf8,20));int pad=dp(this,14);panel.setPadding(pad,pad,pad,pad);
        LinearLayout top=row(this);add(panel,top,0);
        part(top,text(this,"OpenSkyDive",15),1);
        Button move=button(this,"上下移",false);part(top,move,0);
        move.setOnClickListener(v->movePanel());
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
            panel.post(refreshCandidate);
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
            panel.removeCallbacks(refreshCandidate);
            if(switching){
                switching=false;pause.setText("暂停");confirm.setText("允许这一步");
                runner.handoff();return;
            }
            runner=new Runner(this,config,this);
            if(config.talk){
                speech=new SpeechSession(this,config,words->{
                    if(runner==null || ended)return;
                    if(words.equals("stop"))close();
                    else if(words.startsWith("edit:") || words.equals("interrupt")){
                        if(!held)pause.performClick();
                        if(words.startsWith("edit:"))try{
                            runner.revise(words.substring(5));
                            status.setText("已暂停 · "+words.substring(5)+"\n说继续后重新读取窗口。");
                            speech.say("已收到新指令");
                        }catch(Exception error){status.setText("未接受新指令，任务保持暂停。");}
                    }
                    else if((!held && words.equals("pause")) || (held && words.equals("resume")))pause.performClick();
                },msg->{if(panel!=null)Toast.makeText(this,msg,Toast.LENGTH_LONG).show();});
                speech.start();
            }
            confirm.setText("允许这一步");runner.start();
        });
        pause.setOnClickListener(v->{
            if(runner==null || ended)return;
            held=!held;pause.setText(held?"继续":"暂停");
            if(held){runner.pause();render("已暂停，继续将重新读取原窗口。",false,false);}
            else {if(speech!=null)speech.reset();runner.start();}
        });
        WindowManager.LayoutParams lp=new WindowManager.LayoutParams(
            Math.min(getResources().getDisplayMetrics().widthPixels-dp(this,20),dp(this,430)),
            WindowManager.LayoutParams.WRAP_CONTENT,WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE|WindowManager.LayoutParams.FLAG_SECURE,PixelFormat.TRANSLUCENT);
        layout=lp;lp.gravity=Gravity.BOTTOM|Gravity.CENTER_HORIZONTAL;lp.y=dp(this,20);
        try{manager.addView(panel,lp);panel.post(refreshCandidate);}catch(RuntimeException e){panel=null;throw e;}
    }
    private void movePanel(){
        layout.gravity=((layout.gravity&Gravity.VERTICAL_GRAVITY_MASK)==Gravity.TOP?Gravity.BOTTOM:Gravity.TOP)|Gravity.CENTER_HORIZONTAL;
        manager.updateViewLayout(panel,layout);
    }
    private Rect panelBounds(){
        int[] at=new int[2];panel.getLocationOnScreen(at);
        return new Rect(at[0],at[1],at[0]+panel.getWidth(),at[1]+panel.getHeight());
    }
    @Override public void uncover(Screen view,Plan.Step step){
        // Move before the dispatch delay. Re-read both the page and the
        // actual overlay bounds after layout, before any touch is delivered.
        if(panel!=null && "press".equals(step.op) && !view.origin.isEmpty() &&
            panelBounds().contains(step.item.bounds.centerX(),step.item.bounds.centerY()))movePanel();
    }
    @Override public Screen observe() throws Exception {
        Screen view=Screen.capture(getRootInActiveWindow(),selected,window,imageScope);
        view.classifyTimer(getPackageManager());
        return view;
    }
    @Override public void refreshWebTree(){
        if(Build.VERSION.SDK_INT<33)return;
        AccessibilityNodeInfo root=getRootInActiveWindow();
        if(root!=null && root.getWindowId()==window && selected.equals(Screen.str(root.getPackageName())))
            clearCachedSubtree(root);
    }
    @Override public void apply(Screen fresh,Plan.Step step) throws Exception {
        android.graphics.Point point=fresh.webTap(step);
        if(point==null){fresh.dispatch(step);return;}
        if(panelBounds().contains(point.x,point.y))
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
        frame.dispatch(this,path,panelBounds());
    }
    @Override public void render(String message,boolean review,boolean finished) {
        if(panel==null)return;
        ended=finished;status.setText(message);
        ((ScrollView)status.getParent()).scrollTo(0,0);
        confirm.setVisibility(review?View.VISIBLE:View.GONE);
        pause.setVisibility(finished?View.GONE:View.VISIBLE);
        next.setVisibility(held && !finished?View.VISIBLE:View.GONE);
        if(speech!=null && message.startsWith("正在规划") && !held)speech.say(message);
        if(speech!=null && (review||finished||held))speech.say(review?"请核对这一步":held?"已暂停":message);
        if(finished){
            if(speech!=null)speech.stopListening();
            confirm.setOnClickListener(null);runner=null;
        }
    }
    private void close() {
        if(runner!=null)runner.stop();runner=null;
        if(speech!=null){speech.close();speech=null;}
        if(panel!=null){panel.removeCallbacks(refreshCandidate);manager.removeView(panel);}
        image=null;layout=null;
        panel=null;confirm=null;pause=null;next=null;status=null;candidate=null;selected=null;
    }
}
