package app.openskydive.agent;

import android.Manifest;
import android.app.Activity;
import android.content.*;
import android.content.pm.PackageManager;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.os.*;
import android.provider.Settings;
import android.speech.*;
import android.text.InputType;
import android.view.*;
import android.widget.*;
import java.util.*;

public final class Main extends Activity {
    static final int INK=0xff163731, GREEN=0xff0c6154, PALE=0xffe3f2ec;
    private LinearLayout column,options,demo;
    private EditText goal,endpoint,model,key,draft;
    private TextView state,result;
    private Button mic,practice,live,pause,stop,preview;
    private Runner runner;
    private Reading reader;
    private boolean held;
    private CheckBox extended,vision,talk,conversation;
    private String restoredAddress;
    private SpeechRecognizer voice;
    private Conversation dialogue;
    static int dp(Context ctx,int value){return Math.round(ctx.getResources().getDisplayMetrics().density*value);}
    static GradientDrawable rounded(Context c,int color,int r) {
        GradientDrawable bg=new GradientDrawable();bg.setColor(color);bg.setCornerRadius(dp(c,r));return bg;
    }
    static TextView text(Context c,String s,int size) {
        TextView t=new TextView(c);t.setText(s);t.setTextSize(size);t.setTextColor(INK);t.setLineSpacing(0,1.12f);return t;
    }
    static Button button(Context c,String s,boolean primary) {
        Button b=new Button(c);b.setText(s);b.setTextSize(15);b.setAllCaps(false);
        b.setTextColor(primary?Color.WHITE:GREEN);b.setBackground(rounded(c,primary?GREEN:PALE,15));
        b.setMinWidth(0);b.setMinimumWidth(0);b.setMinHeight(dp(c,46));b.setPadding(dp(c,12),0,dp(c,12),0);
        return b;
    }
    static LinearLayout row(Context c) {LinearLayout row=new LinearLayout(c);row.setGravity(Gravity.CENTER_VERTICAL);return row;}
    static void add(LinearLayout parent,View child,int top) {
        LinearLayout.LayoutParams params=new LinearLayout.LayoutParams(-1,-2);
        params.topMargin=dp(parent.getContext(),top);parent.addView(child,params);
    }
    static void part(LinearLayout row,View v,float weight) {
        LinearLayout.LayoutParams p=new LinearLayout.LayoutParams(weight>0?0:-2,-2,weight);
        if(row.getChildCount()>0)p.leftMargin=dp(row.getContext(),8);row.addView(v,p);
    }
    private EditText field(String label,String value) {
        EditText e=new EditText(this);e.setSingleLine(true);e.setTextSize(16);e.setHint(label);e.setText(value);
        e.setTextColor(INK);e.setHintTextColor(0xff60776e);e.setBackground(rounded(this,0xffeff4f0,14));
        e.setPadding(dp(this,14),dp(this,14),dp(this,14),dp(this,14));e.setSaveEnabled(false);return e;
    }
    private CheckBox option(String label){
        CheckBox b=new CheckBox(this);b.setText(label);b.setTextColor(INK);b.setSaveEnabled(false);
        add(options,b,4);return b;
    }
    private LinearLayout column(){LinearLayout l=new LinearLayout(this);l.setOrientation(LinearLayout.VERTICAL);return l;}
    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        ScrollView scroll=new ScrollView(this);scroll.setBackgroundColor(0xfffbfcf8);
        scroll.setOnApplyWindowInsetsListener((v,insets)->{
            Insets i=insets.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.ime());
            v.setPadding(i.left,i.top,i.right,i.bottom);return insets;
        });
        column=column();int margin=dp(this,20);column.setPadding(margin,margin,margin,margin);
        scroll.addView(column);setContentView(scroll);
        TextView brand=text(this,"OpenSkyDive",28);brand.setTypeface(Typeface.DEFAULT_BOLD);
        add(column,brand,10);
        add(column,text(this,"在当前应用中，用一句话发起任务。",15),5);
        LinearLayout input=row(this);add(column,input,24);
        goal=field("想完成什么？","");part(input,goal,1);
        mic=button(this,"语音",true);part(input,mic,0);mic.setOnClickListener(v->listen());
        LinearLayout actions=row(this);add(column,actions,12);
        practice=button(this,"本机练习",false);live=button(this,"选择应用",true);
        part(actions,practice,1);part(actions,live,1);
        practice.setOnClickListener(v->begin(true));live.setOnClickListener(v->begin(false));
        state=text(this,"试试输入「山间旅行」并选择本机练习，自动填写、预览和核对。练习无需联网或授权。",15);
        state.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        add(column,state,22);
        demo=column();add(column,demo,6);demo.setVisibility(View.GONE);
        draft=field("Draft","");draft.setEnabled(false);
        preview=button(this,"Preview",false);preview.setOnClickListener(v->result.setText("Preview: "+draft.getText()));
        result=text(this,"Waiting",15);add(demo,draft,6);add(demo,preview,8);add(demo,result,8);
        LinearLayout transport=row(this);add(demo,transport,8);
        pause=button(this,"暂停",false);stop=button(this,"停止",false);
        part(transport,pause,1);part(transport,stop,1);
        pause.setOnClickListener(v->{if(runner!=null) {
            held=!held;pause.setText(held?"继续":"暂停");
            if(held){runner.pause();state.setText("已暂停");}else runner.start();
        }});
        stop.setOnClickListener(v->{cancel();state.setText("已停止");});
        Button read=button(this,"跨页阅读",false);add(column,read,12);
        read.setOnClickListener(v->{
            cancel();
            try{
                Plan.Config cfg=new Plan.Config(goal.getText().toString(),endpoint.getText().toString(),
                    key.getText().toString(),model.getText().toString(),false);
                if(!cfg.cloud()){state.setText("请先配置阅读模型。");options.setVisibility(View.VISIBLE);return;}
                setSpeech(cfg);
                if(reader!=null)reader.close();
                reader=new Reading(this,cfg);reader.show();
            }catch(Exception e){state.setText(e.getClass()==Exception.class?e.getMessage():"请先填写任务并检查模型配置。");}
        });
        Button setup=button(this,"模型与权限",false);add(column,setup,26);
        options=column();add(column,options,8);options.setVisibility(View.GONE);
        setup.setOnClickListener(v->options.setVisibility(options.getVisibility()==View.VISIBLE?View.GONE:View.VISIBLE));
        add(options,text(this,"本机指令可用「读取 标题」「点击 名称」「填写 名称=内容」「下滚 Scroll」。填写密钥后，自由描述将交给所选模型。",14),6);
        endpoint=field("HTTPS Chat Completions 地址","https://api.openai.com/v1/chat/completions");
        model=field("模型","gpt-4.1-mini");key=field("API 密钥 · 可选择加密保存","");
        key.setInputType(InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_PASSWORD);
        key.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);
        add(options,endpoint,10);add(options,model,8);add(options,key,8);
        LinearLayout credentials=row(this);add(options,credentials,8);
        Button store=button(this,"加密保存",false),remove=button(this,"清除配置",false);
        part(credentials,store,1);part(credentials,remove,1);
        store.setOnClickListener(v->{
            try{
                Plan.Config cfg=new Plan.Config("保存",endpoint.getText().toString(),key.getText().toString(),model.getText().toString(),false);
                Profile.save(this,cfg);restoredAddress=cfg.endpoint;
                state.setText("模型配置已加密保存到本机。");
            }catch(Exception error){state.setText("保存失败，请检查地址、密钥和模型。");}
        });
        remove.setOnClickListener(v->{
            try{Profile.clear(this);restoredAddress=null;key.setText("");state.setText("已清除本机保存的配置。");}
            catch(Exception e){state.setText("移除失败，请重试。");}
        });
        try{
            String[] profile=Profile.load(this);
            if(profile!=null){endpoint.setText(profile[0]);model.setText(profile[1]);key.setText(profile[2]);restoredAddress=profile[0];}
        }catch(Exception e){state.setText("未能恢复本机配置。请重新保存。");}
        endpoint.addTextChangedListener(new android.text.TextWatcher(){
            public void beforeTextChanged(CharSequence t,int s,int c,int a){}
            public void onTextChanged(CharSequence t,int s,int b,int n){}
            public void afterTextChanged(android.text.Editable t){if(!t.toString().equals(restoredAddress))key.setText("");}
        });
        extended=option("长任务 · 最多 100 步，最长一小时");
        vision=option("窗口读图与手势 · 每张图像发送前预览");
        vision.setEnabled(Build.VERSION.SDK_INT>=34);
        talk=option("对讲 · 暂停、继续、停止或说「改成…」");
        conversation=option("自由对话 · OpenAI 转写、对话和 AI 语音");
        add(options,text(this,"仅本次选择。任务中持续收音，语音片段、任务、对话和播报内容发往 OpenAI，按量收费。说话即暂停，可追问或修改，说「继续」恢复。",14),5);
        conversation.setOnCheckedChangeListener((v,on)->{
            endVoice();
            if(on){
                talk.setChecked(false);
                if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED)
                    requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},8);
            }
        });
        Button voicePack=button(this,"导入离线对讲包",false);
        Button clearPack=button(this,"移除语音包",false);
        LinearLayout voices=row(this);part(voices,voicePack,1);part(voices,clearPack,0);add(options,voices,6);
        add(options,text(this,"无系统语音服务时，可导入本地语音包，支持播报时说暂停、继续或停止。移除后恢复系统识别。",14),5);
        refreshTalk();
        voicePack.setOnClickListener(v->{
            try{startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("application/zip"),17);}
            catch(ActivityNotFoundException e){state.setText("没有可用的文件选择器。");}
        });
        clearPack.setOnClickListener(v->{
            OfflineTalk.file(this).delete();refreshTalk();
            state.setText(OfflineTalk.file(this).exists()?"移除失败":"已移除本地对讲包。");
        });
        talk.setOnCheckedChangeListener((v,enabled)->{
            if(enabled)conversation.setChecked(false);
            if(enabled && checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED)
                requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},8);
        });
        goal.setImeOptions(android.view.inputmethod.EditorInfo.IME_ACTION_GO);
        goal.setOnEditorActionListener((v,action,event)->{
            if(action!=android.view.inputmethod.EditorInfo.IME_ACTION_GO)return false;
            begin(false);return true;
        });
        add(options,text(this,"操作其他应用需要开启无障碍服务。仅在你选定前台应用后读取窗口。云端会收到任务、控件名称和操作记录，请勿在私人或敏感页面使用。可随时停止或关闭服务。",14),12);
        Button settings=button(this,"前往无障碍设置",false);add(options,settings,10);
        settings.setOnClickListener(v->startActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)));
    }
    private boolean launchApp(String goal) throws Exception {
        java.util.regex.Matcher match=java.util.regex.Pattern.compile("(?i)^(?:打开|启动|open\\s+|launch\\s+)\\s*(.{1,90})$").matcher(goal);
        if(!match.matches())return false;
        String name=match.group(1).trim();
        Intent lookup=new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER);
        ComponentName found=null;
        PackageManager pm=getPackageManager();
        for(android.content.pm.ResolveInfo entry:pm.queryIntentActivities(lookup,0)){
            if(!entry.activityInfo.exported || !name.equalsIgnoreCase(entry.loadLabel(pm).toString()))continue;
            if(found!=null)throw new Exception("发现重名应用，请手动选择。");
            found=new ComponentName(entry.activityInfo.packageName,entry.activityInfo.name);
        }
        if(found==null)return false;
        state.setText("已请求打开 "+name);
        startActivity(Intent.makeMainActivity(found));
        return true;
    }
    private void begin(boolean local) {
        cancel();
        try {
            String task=goal.getText().toString();
            if(!local && launchApp(task.trim()))return;
            if(local && task.trim().isEmpty())task="山间旅行";
            Plan.Config config=new Plan.Config(task,endpoint.getText().toString(),key.getText().toString(),model.getText().toString(),local);
            if(!local) {
                demo.setVisibility(View.GONE);
                if(Access.instance==null) {
                    options.setVisibility(View.VISIBLE);state.setText("操作其他应用需要你在下方了解并开启无障碍服务。");return;
                }
                config.extended=extended.isChecked();
                config.vision=vision.isChecked() && config.cloud();
                setSpeech(config);
                Access.instance.arm(config);state.setText("切换到目标应用，再在浮条确认本次范围。");return;
            }
            demo.setVisibility(View.VISIBLE);options.setVisibility(View.GONE);
            draft.setText("");result.setText("Waiting");preview.setEnabled(false);setRunning(true);
            runner=new Runner(this,config,new Runner.Host(){
                public Screen observe(){
                    Screen screen=new Screen(getPackageName(),0);
                    screen.items.add(new Screen.Item(1,"Draft","EditText",draft.getText().toString(),null,"replace"));
                    screen.items.add(new Screen.Item(2,"Preview","Button","",null,"press"));
                    screen.items.add(new Screen.Item(3,result.getText().toString(),"TextView","",null));
                    return screen;
                }
                public void apply(Screen fresh,Plan.Step step){
                    if(step.op.equals("replace"))draft.setText(step.text);else preview.performClick();
                }
                public void render(String message,boolean review,boolean ended){
                    state.setText(message);if(ended)cancel();
                }
            });runner.start();
        }catch(Exception e){state.setText(e.getClass()==Exception.class?e.getMessage():"请检查模型地址或无障碍服务。");}
    }
    private void setRunning(boolean active) {
        pause.setVisibility(active?View.VISIBLE:View.GONE);stop.setVisibility(active?View.VISIBLE:View.GONE);
        goal.setEnabled(!active);mic.setEnabled(!active);practice.setEnabled(!active);live.setEnabled(!active);
    }
    private void cancel(){
        if(runner!=null)runner.stop();runner=null;
        held=false;pause.setText("暂停");setRunning(false);
        endVoice();
    }
    private void endVoice(){
        if(dialogue!=null){dialogue.close();dialogue=null;goal.setEnabled(true);}
        SpeechRecognizer old=voice;voice=null;
        if(old!=null){old.cancel();old.destroy();}
        mic.setText("语音");
    }
    private void listen() {
        if(voice!=null || dialogue!=null){endVoice();state.setText("已结束语音");return;}
        if(conversation.isChecked()){
            if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED){
                requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},7);return;
            }
            try{
                String task=goal.getText().toString().trim();
                Plan.Config c=new Plan.Config(task.isEmpty()?"No active task. Treat a new request as a task revision.":task,
                    endpoint.getText().toString(),key.getText().toString(),model.getText().toString(),false);
                setSpeech(c);
                dialogue=new Conversation(c,signal->{
                    if(signal.equals("stop")){endVoice();state.setText("已结束语音");}
                    else if(signal.startsWith("edit:"))goal.setText(signal.substring(5));
                    else if(signal.equals("resume") && goal.length()>0)begin(false);
                    else if(signal.equals("pause"))state.setText("已暂停，可继续对话。");
                },state::setText);
                mic.setText("停止");goal.setEnabled(false);
                state.setText("OpenAI 自由对话 · 可以提问、说任务或修改，说「继续」后选择应用。");
                dialogue.start(()->runOnUiThread(()->{
                    if(dialogue!=null){endVoice();state.setText("录音已中断");}
                }));
            }catch(Exception e){endVoice();state.setText("请检查 OpenAI 配置和录音权限。");}
            return;
        }
        if(!SpeechRecognizer.isOnDeviceRecognitionAvailable(this)){
            state.setText("这台设备没有本机识别服务，请使用文字输入。");return;
        }
        if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED){
            requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},7);return;
        }
        try {
            SpeechRecognizer current=SpeechRecognizer.createOnDeviceSpeechRecognizer(this);voice=current;
            mic.setText("停止");state.setText("正在听 · 仅在本机识别");
            current.setRecognitionListener(new RecognitionListener() {
                public void onResults(Bundle data){
                    if(voice!=current)return;
                    ArrayList<String> words=data.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION);
                    endVoice();
                    if(words!=null && !words.isEmpty()) {goal.setText(words.get(0));begin(false);}
                    else state.setText("没听清，请再试一次。");
                }
                public void onError(int n){if(voice==current){endVoice();state.setText("本机识别未完成 ("+n+")，可改用文字。");}}
                public void onReadyForSpeech(Bundle b){} public void onBeginningOfSpeech(){}
                public void onRmsChanged(float f){} public void onBufferReceived(byte[] b){}
                public void onEndOfSpeech(){} public void onPartialResults(Bundle b){} public void onEvent(int n,Bundle b){}
            });
            Intent intent=new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
            intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL,RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
            intent.putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE,true);
            current.startListening(intent);
        }catch(RuntimeException e){endVoice();state.setText("本机识别服务暂不可用。");}
    }
    @Override public void onRequestPermissionsResult(int code,String[] permissions,int[] results){
        super.onRequestPermissionsResult(code,permissions,results);
        if(code==8){if(results.length==0 || results[0]!=PackageManager.PERMISSION_GRANTED){talk.setChecked(false);conversation.setChecked(false);}return;}
        if(code==7 && results.length>0 && results[0]==PackageManager.PERMISSION_GRANTED) listen();
        else state.setText("麦克风未授权，仍可打字。");
    }
    private void setSpeech(Plan.Config cfg)throws Exception{
        cfg.conversation=conversation.isChecked();
        if(cfg.conversation && !Conversation.supported(cfg))
            throw new Exception("自由对话仅可使用 OpenAI 官方地址和密钥。");
        cfg.talk=(talk.isChecked() || cfg.conversation) && checkSelfPermission(Manifest.permission.RECORD_AUDIO)==PackageManager.PERMISSION_GRANTED;
    }
    private void refreshTalk(){
        boolean imported=OfflineTalk.file(this).isFile();
        talk.setChecked(false);
        talk.setEnabled(imported || SpeechRecognizer.isOnDeviceRecognitionAvailable(this));
        talk.setText(imported?"离线对讲 · 暂停、继续、停止":"对讲 · 暂停、继续、停止或说「改成…」");
    }
    @Override protected void onActivityResult(int request,int resultCode,Intent data){
        super.onActivityResult(request,resultCode,data);
        if(request!=17 || resultCode!=RESULT_OK || data==null || data.getData()==null ||
           !"content".equals(data.getData().getScheme()))return;
        android.net.Uri uri=data.getData();
        new Thread(()->{
            try(java.io.InputStream in=getContentResolver().openInputStream(uri)){
                OfflineTalk.install(this,in);
                runOnUiThread(()->{refreshTalk();state.setText("已导入。勾选离线对讲后，仅在任务中收音。");});
            }catch(Exception ex){runOnUiThread(()->state.setText("语音包无效，原配置未改变。"));}
        }).start();
    }
    @Override protected void onStop(){super.onStop();if(reader!=null){reader.close();reader=null;}if(runner!=null)state.setText("离开练习，已停止。");cancel();}
}
