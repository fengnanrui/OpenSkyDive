package app.openskydive.agent;

import android.os.*;
import java.io.*;
import java.nio.*;
import java.util.*;
import java.util.function.Consumer;
import org.json.*;
import static java.nio.charset.StandardCharsets.UTF_8;

// Optional OpenAI voice session. Only a literal final utterance can resume;
// model replies have no action, navigation or approval channel.
final class Conversation implements AutoCloseable {
    private static final String API="https://api.openai.com/v1/";
    private final Handler ui=new Handler(Looper.getMainLooper());
    private final VoiceAudio audio=new VoiceAudio();
    private final Plan.Config config;
    private final Consumer<String> signal,status;
    private final VoiceTurn echo=new VoiceTurn();
    private final ArrayDeque<String> history=new ArrayDeque<>();
    private String goal;
    private Plan request;
    private boolean closed,busy,listening=true;
    private int generation;
    private long onset;
    private final ByteArrayOutputStream utterance=new ByteArrayOutputStream();
    private int sound,quiet;
    // Keep the leading consonant even if the first frames were quiet.
    private final ArrayDeque<byte[]> lead=new ArrayDeque<>();
    private boolean speaking,overflow;
    static boolean supported(Plan.Config c){return c.cloud() && (API+"chat/completions").equals(c.endpoint);}
    Conversation(Plan.Config c,Consumer<String> signal,Consumer<String> status){
        if(!supported(c))throw new IllegalArgumentException();
        config=c;goal=c.goal;this.signal=signal;this.status=status;
    }
    void start(Runnable failed){audio.start(this::input,failed);}
    boolean playing(){return audio.playing();}
    // 20 ms frames. Pause the runner before transcription. Reject a clipped
    // utterance in full rather than executing a prefix or a trailing "resume".
    void input(byte[] frame){
        long power=0;
        for(int i=0;i<frame.length;i+=2){
            int v=(frame[i]&255)|(frame[i+1]<<8);power+=(long)v*v;
        }
        if(!speaking){
            if(lead.size()==10)lead.removeFirst();
            lead.addLast(frame.clone());
        }
        if(power/VoiceAudio.FRAME>300*300){
            sound++;quiet=0;
            if(!speaking && sound>=4){
                speaking=true;
                lead.removeLast();
                for(byte[] prior:lead)utterance.write(prior,0,prior.length);
                lead.clear();
                ui.post(()->{
                    if(!listening)return;
                    onset=SystemClock.elapsedRealtime();cancel();busy=true;echo.begin();
                    signal.accept("interrupt");status.accept("正在听 · 任务已暂停");
                });
            }
        }else{
            if(!speaking){sound=0;return;}
            quiet++;
        }
        if(!speaking)return;
        if(utterance.size()>=VoiceAudio.RATE*2*30)overflow=true;
        if(!overflow)utterance.write(frame,0,frame.length);
        if(quiet>=32){
            byte[] pcm=overflow || sound<7?null:utterance.toByteArray();
            ui.post(()->{if(listening && busy)transcribe(pcm);});
            sound=quiet=0;speaking=overflow=false;utterance.reset();
        }
    }
    void reset(){cancel();busy=false;}
    private void cancel(){
        generation++;
        if(request!=null)request.cancel();
        request=null;audio.silence();echo.ended(SystemClock.elapsedRealtime());
    }
    private void transcribe(byte[] pcm){
        if(pcm==null){busy=false;status.accept("语句太短或超过 30 秒，仍暂停。");return;}
        status.accept("正在转写 · 任务已暂停");
        final int ticket=generation;
        Plan call=new Plan();request=call;
        new Thread(()->{
            try{
                String boundary="voice"+UUID.randomUUID();
                ByteArrayOutputStream data=new ByteArrayOutputStream();
                data.write(("--"+boundary+"\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\ngpt-4o-mini-transcribe\r\n--"+
                    boundary+"\r\nContent-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\nContent-Type: audio/wav\r\n\r\n").getBytes(UTF_8));
                data.write(ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
                    .put("RIFF".getBytes(UTF_8)).putInt(36+pcm.length).put("WAVEfmt ".getBytes(UTF_8))
                    .putInt(16).putShort((short)1).putShort((short)1).putInt(16000).putInt(32000)
                    .putShort((short)2).putShort((short)16).put("data".getBytes(UTF_8)).putInt(pcm.length).array());
                data.write(pcm);data.write(("\r\n--"+boundary+"--\r\n").getBytes(UTF_8));
                String result=call.post(config,API+"audio/transcriptions","multipart/form-data; boundary="+boundary,data.toByteArray(),Plan::read);
                String words=new JSONObject(result).getString("text").trim();
                ui.post(()->{if(ticket==generation)heard(words);});
            }catch(Exception e){failed(ticket,"转写");}
        },"Transcribe").start();
    }
    private void failed(int ticket,String phase){
        ui.post(()->{if(ticket==generation){busy=false;status.accept(phase+"失败，请检查网络和模型权限。");}});
    }
    private void heard(String words){
        busy=false;
        if(words.isEmpty() || words.length()>2000 || Plan.sensitive(words)){status.accept("语句无效，仍暂停。");return;}
        if(echo.feedback(words,onset) && !VoiceTurn.command(words,true).matches("stop|pause"))return;
        String action=echo.hear(words,true,onset);
        if(!action.isEmpty()){
            if(action.startsWith("edit:"))goal=action.substring(5);
            signal.accept(action);return;
        }
        if(!VoiceTurn.command(words,true).isEmpty())return;
        busy=true;status.accept("你说 · "+words);
        final int ticket=generation;
        Plan call=new Plan();request=call;
        String previous=goal;
        JSONArray recent=new JSONArray(history);
        new Thread(()->{
            try{
                String input=new JSONObject().put("task",previous).put("recent",recent).put("speech",words).toString();
                String instructions="Respond conversationally in the speaker's language. Return JSON only, exactly { \"answer\":\"short reply\", \"revision\":\"\" }. The task is paused. You cannot see the screen, execute, approve, authorize or resume. For questions, conversation, ambiguous requests and confirmations always leave revision empty. Only when the latest speech clearly requests a task correction, put the complete revised task in revision, retaining prior constraints. Do not expand permissions. Answer in <=160 characters.";
                JSONObject obj=new JSONObject(call.ask(config,Plan.messages(config,instructions,input)));
                if(obj.length()!=2 || !(obj.get("answer") instanceof String) || !(obj.get("revision") instanceof String))throw new IOException();
                String reply=obj.getString("answer").trim(),edit=obj.getString("revision").trim();
                if(reply.isEmpty() || reply.length()>400 || edit.length()>2000 || Plan.sensitive(reply) || Plan.sensitive(edit))throw new IOException();
                ui.post(()->{
                    if(ticket!=generation)return;
                    history.add(words);history.add(reply);while(history.size()>8)history.remove();
                    if(!edit.isEmpty()){goal=edit;signal.accept("edit:"+edit);}
                    busy=false;status.accept(reply+" · 已暂停");say(reply);
                });
            }catch(Exception e){failed(ticket,"对话");}
        },"Conversation").start();
    }
    void say(String words){
        if(closed || busy || words.isEmpty() || Plan.sensitive(words))return;
        cancel();final int ticket=generation;
        String text=words.substring(0,Math.min(words.length(),400));
        Plan call=new Plan();request=call;
        new Thread(()->{
            try{
                byte[] body=new JSONObject().put("model","gpt-4o-mini-tts").put("voice","alloy")
                    .put("response_format","pcm").put("input",text).toString().getBytes(UTF_8);
                byte[] clip=call.post(config,API+"audio/speech","application/json",body,in->{
                    ByteArrayOutputStream bytes=new ByteArrayOutputStream();byte[] part=new byte[8192];int n;
                    while((n=in.read(part))!=-1){if(bytes.size()+n>3000000)throw new IOException();bytes.write(part,0,n);}
                    if(bytes.size()==0 || (bytes.size()&1)!=0)throw new IOException();
                    return bytes.toByteArray();
                });
                ui.post(()->{
                    if(ticket!=generation)return;
                    try{
                        audio.play(clip,24000);echo.speak(text,SystemClock.elapsedRealtime());
                        ui.postDelayed(()->{if(ticket==generation)echo.ended(SystemClock.elapsedRealtime());},clip.length/48);
                    }catch(RuntimeException e){failed(ticket,"播放");}
                });
            }catch(Exception e){failed(ticket,"播报");}
        },"Speech").start();
    }
    void stopListening(){
        listening=false;
        if(busy)reset();
        audio.stopCapture();
    }
    public void close(){closed=true;listening=false;cancel();audio.close();ui.removeCallbacksAndMessages(null);history.clear();}
}
