package app.openskydive.agent;

import android.content.*;
import android.os.*;
import android.speech.*;
import android.speech.tts.TextToSpeech;
import java.util.*;
import java.util.function.Consumer;

// Explicit opt-in during a visible run. Speech never grants an approval.
final class SpeechSession implements RecognitionListener {
    private final Context context;
    private final Handler ui=new Handler(Looper.getMainLooper());
    private final Consumer<String> listener,status;
    private SpeechRecognizer mic;
    private TextToSpeech output;
    private int retries;
    private boolean ready;
    private boolean interrupted;
    SpeechSession(Context c,Consumer<String> commands,Consumer<String> status){
        context=c;listener=commands;this.status=status;
    }
    void start(){
        try{
            output=new TextToSpeech(context,code->{
                if(output==null || code!=TextToSpeech.SUCCESS)return;
                ready=output.getVoice()!=null && !output.getVoice().isNetworkConnectionRequired();
            });
            mic=SpeechRecognizer.createOnDeviceSpeechRecognizer(context);mic.setRecognitionListener(this);
            listen();
        }catch(RuntimeException e){unavailable();}
    }
    private void listen(){
        if(mic==null)return;
        Intent intent=new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL,RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
        intent.putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE,true);
        intent.putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS,true);
        interrupted=false;
        try{mic.startListening(intent);}catch(RuntimeException e){unavailable();}
    }
    private void unavailable(){close();status.accept("本机对讲不可用，请用浮条控制。");}
    void say(String words){
        if(output!=null && ready)output.speak(words.substring(0,Math.min(150,words.length())),TextToSpeech.QUEUE_FLUSH,null,"status");
    }
    static String command(String text,boolean complete){
        String phrase=text.toLowerCase(Locale.ROOT).trim().replaceAll("[。.!！,，?？]+$","")
            .replaceFirst("^(请|麻烦|please\\s+)\\s*","").replaceAll("\\s+"," ");
        if(phrase.matches("stop|stop now|cancel|停止|停一下|别动|取消|结束任务"))return "stop";
        if(phrase.matches("pause|wait|暂停|等一下|等等"))return "pause";
        if(complete && phrase.matches("resume|continue|继续|继续执行"))return "resume";
        return "";
    }
    private void accept(Bundle b,boolean complete){
        if(mic==null || b==null)return;
        ArrayList<String> candidates=b.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION);
        if(candidates!=null && !candidates.isEmpty()){
            String signal=command(candidates.get(0),complete);
            if(signal.isEmpty() || (interrupted && !signal.equals("stop")))return;
            // A partial pause consumes the turn. A later transcription revision
            // cannot unexpectedly resume or grant an approval.
            interrupted=true;
            if(output!=null)output.stop();
            listener.accept(signal);
        }
    }
    public void onResults(Bundle b){
        if(mic==null)return;
        retries=0;
        accept(b,true);
        if(mic!=null)ui.postDelayed(this::listen,250);
    }
    public void onError(int code){
        if(mic==null)return;
        if(code!=SpeechRecognizer.ERROR_NO_MATCH && code!=SpeechRecognizer.ERROR_SPEECH_TIMEOUT && ++retries>2){unavailable();return;}
        ui.postDelayed(this::listen,650);
    }
    void stopListening(){
        ui.removeCallbacksAndMessages(null);
        if(mic!=null){SpeechRecognizer r=mic;mic=null;r.cancel();r.destroy();}
    }
    void close(){
        stopListening();ready=false;
        if(output!=null){output.stop();output.shutdown();output=null;}
    }
    public void onReadyForSpeech(Bundle b){} public void onBeginningOfSpeech(){}
    public void onEndOfSpeech(){} public void onBufferReceived(byte[] b){}
    public void onRmsChanged(float f){} public void onEvent(int n,Bundle b){}
    public void onPartialResults(Bundle b){accept(b,false);}
}
