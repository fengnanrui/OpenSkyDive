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
        boolean extended,vision,talk,conversation;
        Config(String request,String address,String secret,String name,boolean practice) throws Exception {
            goal=request.trim(); demo=practice;
            endpoint=address.trim(); key=demo ? "" : secret.trim(); model=name.trim();
            if(goal.isEmpty() || goal.length()>(demo?200:2000) || sensitive(goal))
                throw new Exception("请使用不含敏感内容的单行指令，练习限 200 字，任务限 2000 字。");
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
        int[] path;
        Screen.Item item;
        boolean review(){return "gesture".equals(op) || ("press".equals(op) && !item.navigation && !item.timerDigit) || "replace".equals(op);}
        String describe(){
            if(path!=null)return (path.length==2?"点击":"拖动")+" · "+Arrays.toString(path);
            return op+"  “"+item.name+"”"+("replace".equals(op)?" → “"+text+"”":"");
        }
    }
    static Step decode(JSONObject object,Screen screen) throws Exception {
        return decode(object,screen,false);
    }
    static Step decode(JSONObject object,Screen screen,boolean visual) throws Exception {
        for(Iterator<String> it=object.keys();it.hasNext();)
            if(!Arrays.asList("operation","target","text","summary","path").contains(it.next())) throw new JSONException("未知字段");
        Step step=new Step();
        if(!(object.get("operation") instanceof String) || !(object.get("summary") instanceof String)) throw new JSONException("格式错误");
        step.op=object.getString("operation");
        step.summary=object.getString("summary").trim();
        if(step.summary.isEmpty() || step.summary.length()>600) throw new JSONException("结果过长或为空");
        if("done".equals(step.op)||"blocked".equals(step.op)) return step;
        if(!(object.get("target") instanceof Integer)) throw new JSONException("目标格式错误");
        if(visual && "gesture".equals(step.op) && object.getInt("target")==0) {
            JSONArray points=object.getJSONArray("path");
            if(points.length()<2 || points.length()>128 || points.length()%2!=0)throw new JSONException("无效手势");
            step.path=new int[points.length()];
            for(int i=0;i<points.length();i++){
                if(!(points.get(i) instanceof Integer) || points.getInt(i)<0 || points.getInt(i)>1000)throw new JSONException("坐标超限");
                step.path[i]=points.getInt(i);
            }
            step.item=new Screen.Item(0,"Window","Image","",null,"gesture");
            return step;
        }
        if(object.has("path"))throw new JSONException("未启用手势");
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
            if("read".equals(op) && target!=null) {
                if(item.name.equals(m.group(2).trim()))target=item;
                continue;
            }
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
        return payload(context,c,screen,history,null);
    }
    static String payload(Context context,Config c,Screen screen,List<String> history,String image) throws Exception {
        JSONArray items=new JSONArray();
        for(Screen.Item item:screen.items) items.put(new JSONObject().put("id",item.id).put("role",item.role)
            .put("name",item.name).put("actions",new JSONArray(item.ops)).put("empty",item.edit && item.value.isEmpty()));
        if(image!=null && c.vision)items.put(new JSONObject().put("id",0).put("name","Window").put("role","Image").put("actions",new JSONArray().put("gesture")));
        JSONArray recent=new JSONArray();
        int start=Math.max(0,history.size()-12);
        if(start>0)recent.put(start+" earlier attempts omitted. Verify current state.");
        for(int i=start;i<history.size();i++)recent.put(history.get(i));
        String data=new JSONObject().put("goal",c.goal).put("history",recent).put("controls",items).toString();
        Object content=data;
        if(image!=null)content=new JSONArray().put(new JSONObject().put("type","text").put("text",data))
            .put(new JSONObject().put("type","image_url").put("image_url",new JSONObject().put("url","data:image/jpeg;base64,"+image)));
        String prompt=read(context.getAssets().open("instructions.txt"));
        if(image!=null && !c.vision)prompt+="\nRead-only image. Return done with visible evidence or blocked. No actions are permitted.";
        return messages(c,prompt,content);
    }
    static String messages(Config c,String prompt,Object content)throws Exception{
        JSONObject request=new JSONObject().put("model",c.model).put("messages",new JSONArray()
            .put(new JSONObject().put("role","system").put("content",prompt))
            .put(new JSONObject().put("role","user").put("content",content)));
        if(c.cloud() && "api.openai.com".equalsIgnoreCase(new URL(c.endpoint).getHost()))request.put("store",false);
        return request.toString();
    }
    static String response(String body)throws JSONException{
        JSONArray choices=new JSONObject(body).getJSONArray("choices");
        if(choices.length()!=1)throw new JSONException("只接受一个决策");
        JSONObject choice=choices.getJSONObject(0);
        if(choice.has("finish_reason") && !"stop".equals(choice.optString("finish_reason")))
            throw new JSONException("结果不完整");
        Object content=choice.getJSONObject("message").get("content");
        if(!(content instanceof String))throw new JSONException("没有文字决策");
        return (String)content;
    }
    private volatile HttpsURLConnection active;
    private volatile boolean stopped;
    void cancel(){
        stopped=true;
        HttpsURLConnection request=active;
        if(request!=null) new Thread(request::disconnect).start();
    }
    String ask(Config c,String body) throws Exception {
        return response(post(c,c.endpoint,"application/json",body.getBytes(StandardCharsets.UTF_8),Plan::read));
    }
    interface Decode<T>{T read(InputStream in)throws IOException;}
    <T> T post(Config c,String url,String type,byte[] bytes,Decode<T> decode)throws Exception{
        HttpsURLConnection conn=(HttpsURLConnection)new URL(url).openConnection();
        active=conn;
        try {
            if(stopped) throw new InterruptedException();
            conn.setConnectTimeout(15000);conn.setReadTimeout(75000);conn.setUseCaches(false);
            conn.setInstanceFollowRedirects(false);conn.setRequestMethod("POST");conn.setDoOutput(true);
            conn.setRequestProperty("Content-Type",type);
            conn.setRequestProperty("Authorization","Bearer "+c.key);
            conn.setFixedLengthStreamingMode(bytes.length);
            try(OutputStream out=conn.getOutputStream()){if(stopped) throw new InterruptedException();out.write(bytes);}
            int status=conn.getResponseCode();
            if(status!=200)throw new Exception("模型接口返回 HTTP "+status+
                (status==401 || status==403?"，请检查访问密钥与模型权限。":status==429?"，请核对额度或稍后再试。":"，请检查地址和模型。"));
            try(InputStream in=conn.getInputStream()){return decode.read(in);}
        } finally {active=null;conn.disconnect();}
    }
}
