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
    private OfflineTalk offline;
    private Conversation chat;
    private TextToSpeech output;
    private int retries;
    private boolean ready;
    private final VoiceTurn turn=new VoiceTurn();
    private long cueID;
    private void complete(String id){
        ui.post(()->{if(id.equals(Long.toString(cueID)))turn.ended(SystemClock.elapsedRealtime());});
    }
    private void quiet(){
        cueID++;
        turn.ended(SystemClock.elapsedRealtime());
        if(output!=null)output.stop();
    }
    SpeechSession(Context c,Plan.Config config,Consumer<String> commands,Consumer<String> status){
        context=c;listener=commands;this.status=status;
        if(config.conversation)chat=new Conversation(config,commands,status);
    }
    void start(){
        try{
            if(chat!=null){
                chat.start(()->ui.post(()->{if(chat!=null)unavailable();}));
                return;
            }
            if(OfflineTalk.file(context).isFile()){
                try{
                    offline=new OfflineTalk(new java.io.FileInputStream(OfflineTalk.file(context)),
                        signal->ui.post(()->{if(offline!=null)listener.accept(signal);}));
                    offline.start(()->ui.post(()->{if(offline!=null)unavailable();}));
                }catch(Exception badAudio){unavailable();}
                return;
            }
            output=new TextToSpeech(context,code->{
                if(output==null)return;
                if(code!=TextToSpeech.SUCCESS){status.accept("无离线播报服务，仅监听控制指令。");return;}
                output.setOnUtteranceProgressListener(new android.speech.tts.UtteranceProgressListener(){
                    public void onStart(String id){}
                    public void onDone(String id){complete(id);}
                    public void onError(String id){complete(id);}
                    public void onStop(String id,boolean interrupted){complete(id);}
                });
                ready=output.getVoice()!=null && !output.getVoice().isNetworkConnectionRequired();
                if(!ready)status.accept("缺少离线音色，仅监听控制指令。");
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
        turn.begin();
        try{mic.startListening(intent);}catch(RuntimeException e){unavailable();}
    }
    private void unavailable(){close();status.accept("本机对讲不可用，请用浮条控制。");}
    void say(String words){
        if(chat!=null){chat.say(words);return;}
        if(offline!=null){
            try{offline.say(words);}catch(RuntimeException error){unavailable();}
            return;
        }
        if(output==null || !ready || words.isEmpty() || Plan.sensitive(words))return;
        String text=words.substring(0,Math.min(150,words.length()));
        turn.speak(text,SystemClock.elapsedRealtime());
        if(output.speak(text,TextToSpeech.QUEUE_FLUSH,null,Long.toString(++cueID))==TextToSpeech.ERROR)
            turn.ended(SystemClock.elapsedRealtime());
    }
    static String command(String text,boolean complete){return VoiceTurn.command(text,complete);}
    private void accept(Bundle b,boolean complete){
        if(mic==null || b==null)return;
        ArrayList<String> candidates=b.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION);
        if(candidates==null || candidates.isEmpty() || candidates.get(0)==null)return;
        String signal=turn.hear(candidates.get(0),complete,SystemClock.elapsedRealtime());
        if(signal.isEmpty())return;
        quiet();
        listener.accept(signal);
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
    void reset(){if(chat!=null)chat.reset();}
    void stopListening(){
        ui.removeCallbacksAndMessages(null);
        if(chat!=null)chat.stopListening();
        if(offline!=null){offline.close();offline=null;}
        if(mic!=null){SpeechRecognizer r=mic;mic=null;r.cancel();r.destroy();}
    }
    void close(){
        stopListening();ready=false;
        if(chat!=null){chat.close();chat=null;}
        if(output!=null){output.stop();output.shutdown();output=null;}
    }
    public void onReadyForSpeech(Bundle b){} public void onBeginningOfSpeech(){}
    public void onEndOfSpeech(){} public void onBufferReceived(byte[] b){
        if(mic!=null && turn.interruptPlayback(b))quiet();
    }
    public void onRmsChanged(float f){} public void onEvent(int n,Bundle b){}
    public void onPartialResults(Bundle b){accept(b,false);}
}
