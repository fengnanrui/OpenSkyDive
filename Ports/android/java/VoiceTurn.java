package app.openskydive.agent;

import java.util.Locale;

// The playback engine can finish a cue before the recognizer publishes its
// last words. Keep an echo tail across utterances but never hide stop/pause.
final class VoiceTurn {
    private String cue="",previous="";
    private long echoUntil,previousUntil;
    private boolean consumed,playing,editing;
    private int loudFrames;
    void begin(){editing=false;consumed=false;loudFrames=0;}
    void speak(String text,long now){
        previous=cue;previousUntil=playing?now+800:echoUntil;
        cue=normalize(text);playing=true;loudFrames=0;
    }
    void ended(long now){if(playing)echoUntil=now+800;playing=false;}
    private static String normalize(String text){
        return text.toLowerCase(Locale.ROOT).replace("繼續","继续").replace("暫停","暂停").replace("執行","执行").trim().replaceAll("[。.!！,，?？]+$","").trim()
            .replaceFirst("^(请|麻烦|please\\s+)\\s*","").replaceAll("\\s+"," ");
    }
    static String command(String text,boolean complete){
        String phrase=normalize(text);
        if(phrase.matches("stop|stop now|cancel|停止|停一下|别动|取消|结束任务"))return "stop";
        if(phrase.matches("pause|wait|hold on|暂停|等一下|等等|先暂停|稍等一下"))return "pause";
        if(complete && phrase.matches("resume|continue|继续|继续执行"))return "resume";
        return "";
    }
    boolean feedback(String words,long now){
        String phrase=normalize(words);
        return ((playing || now<echoUntil) && cue.contains(phrase)) ||
                (now<previousUntil && previous.contains(phrase));
    }
    String hear(String words,boolean complete,long now){
        String signal=command(words,complete),phrase=normalize(words);
        if(signal.equals("stop"))return signal;
        if(consumed || phrase.isEmpty())return "";
        if(!signal.equals("pause") && feedback(words,now))return "";
        if(signal.isEmpty() && phrase.matches("^(改成|改为|change to\\b).*")){
            if(!complete){editing=true;return "interrupt";}
            String edit=words.trim().replaceFirst("(?i)^(?:请|麻烦|please\\s+)?\\s*(?:改成|改为|change to\\b)\\s*","").trim();
            if(edit.isEmpty() || edit.length()>2000 || Plan.sensitive(edit) ||
               normalize(edit).matches("确认|允许|批准|同意|approve|yes|ok|继续|resume|continue"))return "pause";
            signal="edit:"+edit;
        }
        if(editing && signal.equals("resume"))signal="pause";
        if(!signal.isEmpty())consumed=true;
        return signal;
    }
    // Some offline recognizers also expose 16-bit little endian input.
    // Sustained energy may silence a cue early, never dispatch a command.
    boolean interruptPlayback(byte[] pcm){
        if(!playing || pcm==null || pcm.length<2 || (pcm.length&1)!=0)return false;
        long energy=0;
        for(int i=0;i<pcm.length;i+=2){
            int sample=(pcm[i]&255)|(pcm[i+1]<<8);
            energy+=(long)sample*sample;
        }
        int samples=pcm.length/2;
        loudFrames=energy/samples>=1000000?loudFrames+samples:0;
        return loudFrames>=1280;
    }
}
