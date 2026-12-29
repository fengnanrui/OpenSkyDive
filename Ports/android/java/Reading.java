package app.openskydive.agent;

import android.app.*;
import android.content.*;
import android.net.Uri;
import android.os.*;
import android.view.*;
import android.webkit.*;
import android.widget.*;
import java.util.*;
import java.util.regex.Pattern;
import org.json.*;
import static app.openskydive.agent.Main.*;

// Separate from the accessibility service. No bridge or model-provided
// JavaScript is ever installed in this WebView.
final class Reading {
    private final Activity context;
    private Plan.Config config;
    private final Handler ui=new Handler(Looper.getMainLooper());
    private final Pattern route,restricted;
    private final String script,prompt;
    private final Dialog dialog;
    private final WebView web;
    private final EditText address;
    private final TextView status;
    private final Button open,run,pause,stop,visual,image;
    private Region region;
    private final String regionScript;
    private final CheckBox draft;
    private String query,include="",results,locate="";
    private final String finder,searchScript;
    private final List<String> notes=new ArrayList<>();
    private final Set<String> visited=new HashSet<>();
    private Plan worker;
    private SpeechSession speech;
    private String origin,expected;
    private long deadline;
    private int generation,changes;
    private boolean held,closed;

    private String asset(String name)throws Exception{return Plan.read(context.getAssets().open(name)).trim();}
    Reading(Activity ctx,Plan.Config config)throws Exception {
        this.config=config;context=ctx;
        regionScript=asset("region.js");script=asset("read.js");finder=asset("finder.txt");searchScript=asset("search.js");prompt=asset("reader.txt");
        route=Pattern.compile(asset("route.txt"));
        restricted=Pattern.compile(asset("restricted.txt"),Pattern.CASE_INSENSITIVE);
        dialog=new Dialog(ctx,android.R.style.Theme_Material_Light_NoActionBar);
        dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        LinearLayout panel=new LinearLayout(ctx);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setOnApplyWindowInsetsListener((v,insets)->{
            android.graphics.Insets i=insets.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.ime());
            v.setPadding(i.left+dp(ctx,12),i.top+dp(ctx,8),i.right+dp(ctx,12),i.bottom+dp(ctx,8));
            return insets;
        });
        LinearLayout top=row(ctx);
        address=new EditText(ctx);address.setHint("HTTPS 网址");address.setSingleLine(true);
        address.setInputType(android.text.InputType.TYPE_CLASS_TEXT|android.text.InputType.TYPE_TEXT_VARIATION_URI);
        address.setSaveEnabled(false);
        open=button(ctx,"打开",false);
        part(top,address,1);part(top,open,0);add(panel,top,0);
        web=new WebView(ctx);
        web.setSaveEnabled(false);
        web.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        WebSettings settings=web.getSettings();
        settings.setAllowFileAccess(false);settings.setAllowContentAccess(false);
        settings.setJavaScriptEnabled(true);settings.setDomStorageEnabled(true);settings.setGeolocationEnabled(false);
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        settings.setCacheMode(WebSettings.LOAD_NO_CACHE);
        CookieManager.getInstance().setAcceptThirdPartyCookies(web,false);
        web.setWebViewClient(new WebViewClient(){
            @Override public boolean shouldOverrideUrlLoading(WebView v,WebResourceRequest r){
                String next=r.getUrl().toString();
                if(region!=null)return true;
                if(!r.isForMainFrame())return !"https".equals(r.getUrl().getScheme()) || r.getUrl().getUserInfo()!=null;
                return !sameSite(next) || (expected!=null &&
                    (!expected.equals(next) || !"GET".equals(r.getMethod())));
            }
            @Override public void onPageStarted(WebView v,String url,android.graphics.Bitmap icon){
                if(closed)return;
                if(region!=null || !sameSite(url) || (expected!=null && !url.equals(expected))){
                    v.stopLoading();finish("已阻止跳转，停止分享。");
                }
            }
            @Override public void onPageFinished(WebView v,String url){
                if(!closed && expected==null && sameSite(url))address.setText(url);
            }
        });
        web.setDownloadListener((a,b,c,d,e)->finish("不支持下载。"));
        panel.addView(web,new LinearLayout.LayoutParams(-1,0,1));
        draft=new CheckBox(ctx);
        draft.setText("将结果填入系统联系人备注草稿（不保存）");
        draft.setTextSize(14);add(panel,draft,0);
        status=text(ctx,"先自行登录。首页会填写并搜索任务中的词。分享标题、路径、正文摘录和笔记至 "+
            Uri.parse(config.endpoint).getAuthority()+"，自动打开同站文档，最多 48 页。",14);
        status.setTextIsSelectable(true);
        ScrollView scroll=new ScrollView(ctx);scroll.addView(status);
        panel.addView(scroll,-1,dp(ctx,116));
        LinearLayout buttons=row(ctx);
        run=button(ctx,"共享并阅读",true);pause=button(ctx,"暂停",false);stop=button(ctx,"关闭",false);
        image=button(ctx,"读图",false);part(buttons,image,0);
        visual=button(ctx,"局部",false);part(buttons,visual,0);
        part(buttons,run,1);part(buttons,pause,0);part(buttons,stop,0);add(panel,buttons,6);
        pause.setEnabled(false);
        open.setOnClickListener(v->{
            if(closed || expected!=null)return;
            String page=address.getText().toString().trim();
            Uri u=Uri.parse(page);
            if(!page.matches("https://[a-zA-Z0-9.-]+(:[0-9]{1,5})?(/[^\\\\\\s]*)?") || u.getHost()==null ||
                u.getUserInfo()!=null || u.getQuery()!=null || u.getFragment()!=null){
                status.setText("请使用不带参数的 HTTPS 地址。");return;
            }
            origin="https://"+u.getEncodedAuthority();
            web.loadUrl(page);
        });
        View.OnClickListener readImage=v->{
            String current=web.getUrl();
            if(closed || expected!=null || region!=null || !sameSite(current) || web.getProgress()!=100 ||
                restricted.matcher(Uri.parse(current).getPath()).find() || Plan.sensitive(current)){
                status.setText("请先打开加载完成的非敏感网页。");return;
            }
            address.setEnabled(false);open.setEnabled(false);run.setEnabled(false);visual.setEnabled(false);
            draft.setEnabled(false);stop.setText("停止");status.setText("正在核对局部内容…");
            image.setEnabled(false);
            boolean transfer=draft.isChecked();
            region=new Region(dialog.getWindow(),web,config,regionScript,status::setText,result->{
                finish(result);
                if(transfer && result.startsWith("done · "))handoff(result.substring(7));
            });
            if(v==image)region.inspect();else region.start();
        };
        visual.setOnClickListener(readImage);image.setOnClickListener(readImage);
        run.setOnClickListener(v->begin());
        pause.setOnClickListener(v->hold());
        stop.setOnClickListener(v->{if(expected!=null || region!=null)finish("已停止");else close();});
        dialog.setContentView(panel);
        dialog.setOnDismissListener(d->close());
    }
    void show(){dialog.show();}
    private boolean sameSite(String url){return origin!=null && url!=null && url.startsWith(origin+"/");}
    static boolean article(Pattern route,Pattern restricted,String origin,String url,String name){
        return origin!=null && url!=null && url.length()<=384 && url.startsWith(origin+"/") && route.matcher(url).matches() &&
            !Plan.sensitive(url) && !Plan.sensitive(name) && !restricted.matcher(url.substring(origin.length())).find() &&
            !restricted.matcher(name).find();
    }
    private boolean allowed(String url,String name){return article(route,restricted,origin,url,name);}
    private void begin(){
        if(closed || expected!=null)return;
        String current=web.getUrl();
        if((!allowed(current,"") && !(origin+"/").equals(current)) || web.getProgress()!=100){status.setText("请先打开加载完成的站点首页或文章。");return;}
        expected=current;deadline=SystemClock.elapsedRealtime()+3600000;
        open.setEnabled(false);run.setEnabled(false);pause.setEnabled(true);stop.setText("停止");
        address.setEnabled(false);draft.setEnabled(false);visual.setEnabled(false);image.setEnabled(false);
        web.setKeepScreenOn(true);
        if(config.talk){
            speech=new SpeechSession(context,config,signal->{
                if(expected==null)return;
                if(signal.equals("stop"))finish("已停止");
                else if(signal.equals(held?"resume":"pause"))hold();
                else if(signal.startsWith("edit:") || signal.equals("interrupt")){
                    if(!held)hold();
                    if(signal.startsWith("edit:"))try{
                        Plan.Config correction=new Plan.Config(signal.substring(5),config.endpoint,config.key,config.model,false);
                        correction.talk=true;correction.conversation=config.conversation;config=correction;locate="";
                        status.setText("已暂停 · "+config.goal+"\n说继续后从当前页接着阅读，保留已读笔记。");
                    }catch(Exception e){status.setText("修改无效，阅读仍暂停。");}
                }
            },msg->Toast.makeText(context,msg,Toast.LENGTH_SHORT).show());
            speech.start();
        }
        observe(++generation,0,null);
    }
    private void invalidate(){
        generation++;ui.removeCallbacksAndMessages(null);
        if(worker!=null)worker.cancel();
        worker=null;
    }
    private void hold(){
        if(expected==null)return;
        invalidate();held=!held;
        pause.setText(held?"继续":"暂停");
        if(held){status.setText("已暂停 · "+notes.size()+" 页");if(speech!=null)speech.say("已暂停");}
        else {if(speech!=null)speech.reset();observe(generation,0,null);}
    }
    void close(){
        if(closed)return;
        closed=true;finish("");
        dialog.dismiss();web.stopLoading();web.destroy();config=null;
        WebStorage.getInstance().deleteAllData();
        CookieManager.getInstance().removeAllCookies(null);
    }
    private void finish(String message){
        if(region!=null){region.close();region=null;}
        invalidate();expected=null;held=false;
        if(speech!=null)speech.close();speech=null;
        if(closed)return;
        notes.clear();visited.clear();query=results=null;locate="";changes=0;include="";draft.setEnabled(true);
        web.setKeepScreenOn(false);
        status.setText(message);((ScrollView)status.getParent()).scrollTo(0,0);
        image.setEnabled(true);visual.setEnabled(true);address.setEnabled(true);open.setEnabled(true);pause.setEnabled(false);pause.setText("暂停");
        stop.setText("关闭");run.setEnabled(true);
    }
    private boolean current(int ticket){
        return !closed && ticket==generation && expected!=null && !held;
    }
    static boolean keyword(String goal,String value){
        return value!=null && value.matches("[\\p{L}\\p{N}][\\p{L}\\p{N} -]{0,63}") &&
            goal.contains(value) && !Plan.sensitive(value);
    }
    private void search(int ticket){
        status.setText("正在从任务提取搜索词…");
        final Plan.Config active=config;
        final Plan call=new Plan();worker=call;
        new Thread(()->{
            try{
                JSONObject proposal=new JSONObject(call.ask(active,Plan.messages(active,finder,active.goal)));
                String term=proposal.getString("query"),filter=proposal.getString("include");
                if(!keyword(active.goal,term) || (!filter.isEmpty() && !keyword(active.goal,filter)))throw new JSONException("invalid keyword");
                ui.post(()->{
                    if(!current(ticket))return;
                    if(!expected.equals(web.getUrl())){finish("首页发生变化，已停止。");return;}
                    web.evaluateJavascript(searchScript+"("+JSONObject.quote(term)+")",raw->{
                        if(!current(ticket))return;
                        if(!expected.equals(web.getUrl()) || raw==null || !raw.matches("\"(term|q|query)\"")){
                            finish("没有可用的空白搜索框，请检查当前页面。");return;
                        }
                        query=term;include=filter;locate=proposal.optString("focus","");
                        results=origin+"/search?"+raw.substring(1,raw.length()-1)+"="+Uri.encode(term);
                        status.setText("搜索 · "+term+" · 筛选 "+filter);
                        expected=results;web.loadUrl(results);
                        ui.postDelayed(()->observe(ticket,0,null),350);
                    });
                });
            }catch(Exception ex){ui.post(()->{if(current(ticket))finish("请检查网络，并在任务中明确搜索词和标题筛选条件。");});}
        }).start();
    }
    private void handoff(String answer){handoff(answer,"");}
    private void handoff(String answer,String focus){
        if(Plan.sensitive(answer.replace('\n',' ').replace('\r',' '))){
            status.append("\n包含疑似敏感内容，未转入草稿。");return;
        }
        Intent edit=new Intent(Intent.ACTION_INSERT).setType(android.provider.ContactsContract.Contacts.CONTENT_TYPE);
        edit.putExtra(android.provider.ContactsContract.Intents.Insert.NOTES,answer);
        // Only the system contact editor receives the draft. Never save it.
        android.content.pm.ResolveInfo handler=context.getPackageManager().resolveActivity(edit,android.content.pm.PackageManager.MATCH_SYSTEM_ONLY);
        if(handler==null || handler.activityInfo==null || "android".equals(handler.activityInfo.packageName)){
            status.append("\n没有唯一的系统联系人编辑器。");return;
        }
        try{
            context.startActivity(edit.setClassName(handler.activityInfo.packageName,handler.activityInfo.name));
            if(!focus.isEmpty() && Access.instance!=null)
                Access.instance.selectNote(handler.activityInfo.packageName,answer,focus);
        }
        catch(RuntimeException e){status.append("\n无法打开联系人。");}
    }
    private void observe(int ticket,int attempt,JSONObject prior){
        observe(ticket,attempt,prior,null);
    }
    // Loading a JavaScript shell can reach 100% before its article mounts.
    // Require two matching samples of the actual article and navigation.
    private void observe(int ticket,int attempt,JSONObject prior,String baseline){
        if(!current(ticket))return;
        if(attempt>=100 || SystemClock.elapsedRealtime()>=deadline){finish("未能按时核对文档，已停止。");return;}
        if(web.getProgress()!=100 || !expected.equals(web.getUrl())){
            ui.postDelayed(()->observe(ticket,attempt+1,prior),300);return;
        }
        if(expected.equals(origin+"/")){search(ticket);return;}
        web.evaluateJavascript(script,raw->{
            if(!current(ticket))return;
            try {
                if(!expected.equals(web.getUrl()))throw new JSONException("changed");
                if(raw==null || raw.equals("null") || raw.length()>250000)throw new JSONException("unavailable");
                JSONObject page=new JSONObject(raw);
                if(!expected.equals(page.getString("url")) || Plan.sensitive(page.getString("title")))throw new JSONException("changed");
                JSONArray blocks=page.getJSONArray("blocks"),links=page.getJSONArray("links"),safe=new JSONArray();
                StringBuilder body=new StringBuilder();
                for(int i=0;i<blocks.length() && body.length()<2800;i++){
                    String block=blocks.getString(i);
                    if(!Plan.sensitive(block))body.append(block).append('\n');
                }
                if(body.length()==0){ui.postDelayed(()->observe(ticket,attempt+1,prior),300);return;}
                for(int i=0;i<links.length();i++){
                    JSONObject link=links.getJSONObject(i);
                    String href=link.getString("href"),name=link.getString("name");
                    if(expected.equals(results) && !(name+" "+Uri.parse(href).getPath()).toLowerCase(Locale.ROOT).contains(include.toLowerCase(Locale.ROOT)))continue;
                    if(allowed(href,name) && !visited.contains(href) && !expected.equals(href))
                        safe.put(new JSONObject().put("id",safe.length()+1).put("name",name).put("path",href.substring(origin.length())));
                }
                JSONObject input=new JSONObject().put("goal",config.goal).put("notes",new JSONArray(notes))
                    .put("title",page.getString("title")).put("path",expected.substring(origin.length()))
                    .put("excerpt",body.substring(0,Math.min(2800,body.length()))).put("links",safe);
                if(query!=null)input.put("search",new JSONObject().put("query",query).put("include",include));
                if(expected.equals(results)){
                    if(safe.length()==0){finish("没有符合条件的文档。");return;}
                    input.put("excerpt","Filtered search results. Open a matching article.");
                    status.setText("筛选 · "+include+" · "+safe.length()+" 项");
                }
                if(prior!=null){
                    if(!prior.getString("snapshot").equals(input.toString())){
                        // Hydrated code and table widgets can replace text after
                        // two identical samples. Reject the stale plan before
                        // any action. Never replay a search, link or handoff.
                        if(++changes>2){finish("同一页反复变化，已停止。");return;}
                        status.setText("页面已重排，重新核对当前页…");
                        ui.postDelayed(()->observe(ticket,0,null),400);
                        return;
                    }
                    changes=0;
                    accept(ticket,input,prior.getJSONObject("decision"));return;
                }
                String snapshot=input.toString();
                if(!snapshot.equals(baseline)){
                    ui.postDelayed(()->observe(ticket,attempt+1,null,snapshot),300);
                    return;
                }
                plan(ticket,input);
            }catch(Exception ex){finish("无法核对正文或链接，已停止。");}
        });
    }
    private void plan(int ticket,JSONObject input)throws Exception {
        String payload=Plan.messages(config,prompt,input.toString());
        String progress="阅读中 · "+(notes.size()+1)+" · "+input.getString("path");
        status.setText(progress+(notes.isEmpty()?"":"\n"+notes.get(notes.size()-1)));
        if(speech!=null)speech.say("正在阅读第"+(notes.size()+1)+"页");
        Plan call=new Plan();worker=call;
        Plan.Config active=config;
        new Thread(()->{
            try{
                JSONObject reply=new JSONObject(call.ask(active,payload));
                JSONObject result=new JSONObject().put("snapshot",input.toString()).put("decision",reply);
                ui.post(()->observe(ticket,0,result));
            }catch(Exception e){
                ui.post(()->{if(current(ticket))finish(e.getClass()==Exception.class?e.getMessage():"阅读中断，请检查网络和模型。");});
            }
        }).start();
    }
    private void accept(int ticket,JSONObject page,JSONObject decision)throws Exception {
        String op=decision.getString("operation"),note=decision.getString("summary").trim();
        if(note.isEmpty() || note.length()>2400)throw new JSONException("note");
        if(op.equals("done") || op.equals("blocked")){
            if(op.equals("done") && expected.equals(results))throw new JSONException("result not inspected");
            boolean transfer=op.equals("done") && draft.isChecked();
            String report=op+" · "+(notes.size()+1)+" · "+page.getString("path")+"\n"+note+"\n\n"+String.join("\n",notes);
            String focus=locate;
            if(transfer && !focus.isEmpty()){
                if(query==null || Access.instance==null || !keyword(config.goal,focus) || !note.contains(focus) ||
                    !Region.permitted(config.goal,focus,restricted) || !allowed(expected,"") || !expected.equals(web.getUrl())){
                    finish("无法验证定位词、文章或无障碍权限。未填写。");return;
                }
                web.evaluateJavascript(searchScript+"("+JSONObject.quote(focus)+","+JSONObject.quote(expected)+")",raw->{
                    if(!current(ticket))return;
                    if(!expected.equals(web.getUrl()) || raw==null || !raw.matches("\"(term|q|query)\"")){
                        finish("无法核对文章搜索框，未继续。");return;
                    }
                    finish(report+"\n已填写，未提交 · "+focus);handoff(note,focus);
                });
                return;
            }
            finish(report);
            if(transfer)handoff(note);return;
        }
        if(!op.equals("visit") || !(decision.get("target") instanceof Integer) || note.length()>300)
            throw new JSONException("operation");
        if(notes.size()>=47){finish("达到 48 页上限。");return;}
        JSONObject link=page.getJSONArray("links").getJSONObject(decision.getInt("target")-1);
        String next=origin+link.getString("path");
        if(!allowed(next,link.getString("name")) || visited.contains(next))throw new JSONException("link");
        notes.add(page.getString("path")+" · "+note);
        visited.add(expected);expected=next;
        status.setText("打开 · "+link.getString("path"));
        web.loadUrl(next);
        ui.postDelayed(()->observe(ticket,0,null),350);
    }
}
