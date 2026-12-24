package app.openskydive.agent;

import android.content.Context;
import org.json.*;
import java.net.URL;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.regex.*;
import javax.net.ssl.HttpsURLConnection;

final class Plan {
    static final class Config {
        final String goal, endpoint, key, model;
        final boolean demo;
        Config(String request,String address,String secret,String name,boolean practice) throws Exception {
            goal=request.trim(); demo=practice;
            endpoint=address.trim(); key=demo ? "" : secret.trim(); model=name.trim();
            if(goal.isEmpty() || goal.length()>200 || sensitive(goal))
                throw new Exception("请输入不含敏感内容的单行任务，最多 200 字。");
            if(cloud()) {
                URL url=new URL(endpoint);
                if(!"https".equals(url.getProtocol()) || url.getHost().isEmpty() || url.getUserInfo()!=null ||
                    url.getQuery()!=null || url.getRef()!=null || !url.getPath().endsWith("/chat/completions") || model.isEmpty())
                    throw new Exception("请检查 HTTPS Chat Completions 地址和模型。");
            }
        }
        boolean cloud(){return !key.isEmpty();}
    }
    private static final Pattern secrets=Pattern.compile(
        "password|passcode|secret|private key|api[ _-]?key|access token|one.time|verification code|security code|sk-[a-z0-9_-]{12}|[\\w.+-]+@[\\w.-]+\\.\\w+|\\d{6,}|密码|口令|验证码|密钥|银行卡|信用卡|seed phrase|[\\p{Cc}\\p{Cf}]",Pattern.CASE_INSENSITIVE);
    static boolean sensitive(String text){return secrets.matcher(text).find();}
    static final class Step {
        String op,text="",summary;
        Screen.Item item;
        boolean review(){return "press".equals(op) || "replace".equals(op);}
        String describe(){return op+"  “"+item.name+"”"+("replace".equals(op)?" → “"+text+"”":"");}
    }
    static Step decode(JSONObject object,Screen screen) throws Exception {
        for(Iterator<String> it=object.keys();it.hasNext();)
            if(!Arrays.asList("operation","target","text","summary").contains(it.next())) throw new JSONException("未知字段");
        Step step=new Step();
        if(!(object.get("operation") instanceof String) || !(object.get("summary") instanceof String)) throw new JSONException("格式错误");
        step.op=object.getString("operation");
        step.summary=object.getString("summary").trim();
        if(step.summary.isEmpty() || step.summary.length()>600) throw new JSONException("结果过长或为空");
        if("done".equals(step.op)||"blocked".equals(step.op)) return step;
        if(!(object.get("target") instanceof Integer)) throw new JSONException("目标格式错误");
        for(Screen.Item item:screen.items)
            if(item.id==object.getInt("target") && item.ops.contains(step.op)) step.item=item;
        if(step.item==null) throw new JSONException("目标不可用");
        if(!object.isNull("text")) {
            if(!(object.get("text") instanceof String))throw new JSONException("文字格式错误");
            step.text=object.getString("text");
        }
        if("replace".equals(step.op)) {
            if(step.text.trim().isEmpty() || step.text.length()>200 || sensitive(step.text)) throw new JSONException("输入被拒绝");
        } else if(!step.text.isEmpty()) throw new JSONException("额外文字");
        return step;
    }
    static Step local(String goal,Screen screen) throws Exception {
        String[] en={"read","press","replace","scrollDown","scrollUp"},zh={"读取","点击","填写","下滚","上滚"};
        Matcher m=Pattern.compile("^(\\S+)\\s+([^=]+?)(?:=(.+))?$").matcher(goal);
        if(!m.matches()) throw new JSONException("请使用本机指令");
        String op="";
        for(int i=0;i<en.length;i++) if(en[i].equalsIgnoreCase(m.group(1)) || zh[i].equals(m.group(1))) op=en[i];
        Screen.Item target=null;
        for(Screen.Item item:screen.items) if(item.name.equalsIgnoreCase(m.group(2).trim()) && item.ops.contains(op)) {
            if(target!=null)throw new JSONException("有重名控件");
            target=item;
        }
        if(target==null) throw new JSONException("找不到唯一可用控件");
        return decode(new JSONObject().put("operation",op).put("target",target.id).put("text",m.group(3)).put("summary","本机"),screen);
    }
    static String read(InputStream stream) throws IOException {
        try(InputStream input=stream;ByteArrayOutputStream bytes=new ByteArrayOutputStream()) {
            byte[] part=new byte[4096];
            int n;
            while((n=input.read(part))!=-1) {
                if(bytes.size()+n>131072)throw new IOException("response too large");
                bytes.write(part,0,n);
            }
            return bytes.toString("UTF-8");
        }
    }
    static String payload(Context context,Config c,Screen screen,List<String> history) throws Exception {
        JSONArray items=new JSONArray();
        for(Screen.Item item:screen.items) items.put(new JSONObject().put("id",item.id).put("role",item.role)
            .put("name",item.name).put("actions",new JSONArray(item.ops)).put("empty",item.edit && item.value.isEmpty()));
        String data=new JSONObject().put("goal",c.goal).put("history",new JSONArray(history)).put("controls",items).toString();
        String prompt=read(context.getAssets().open("instructions.txt"));
        return new JSONObject().put("model",c.model).put("messages",new JSONArray()
            .put(new JSONObject().put("role","system").put("content",prompt))
            .put(new JSONObject().put("role","user").put("content",data))).toString();
    }
    private volatile HttpsURLConnection active;
    private volatile boolean stopped;
    void cancel(){
        stopped=true;
        HttpsURLConnection request=active;
        if(request!=null) new Thread(request::disconnect).start();
    }
    String ask(Config c,String body) throws Exception {
        HttpsURLConnection conn=(HttpsURLConnection)new URL(c.endpoint).openConnection();
        active=conn;
        try {
            if(stopped) throw new InterruptedException();
            conn.setConnectTimeout(12000);conn.setReadTimeout(45000);conn.setUseCaches(false);
            conn.setInstanceFollowRedirects(false);conn.setRequestMethod("POST");conn.setDoOutput(true);
            conn.setRequestProperty("Content-Type","application/json");
            conn.setRequestProperty("Authorization","Bearer "+c.key);
            byte[] bytes=body.getBytes(StandardCharsets.UTF_8);
            conn.setFixedLengthStreamingMode(bytes.length);
            try(OutputStream out=conn.getOutputStream()){if(stopped) throw new InterruptedException();out.write(bytes);}
            if(conn.getResponseCode()!=200) throw new IOException("HTTP "+conn.getResponseCode());
            return new JSONObject(read(conn.getInputStream())).getJSONArray("choices").getJSONObject(0)
                .getJSONObject("message").getString("content");
        } finally {active=null;conn.disconnect();}
    }
}
