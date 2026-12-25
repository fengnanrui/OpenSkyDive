package app.openskydive.agent;

import android.content.Context;
import android.media.*;
import android.media.audiofx.AcousticEchoCanceler;
import java.io.*;
import java.util.*;
import java.util.function.Consumer;
import java.util.zip.*;

// Small offline control vocabulary for devices without an on-device recognizer.
// A user supplies reference speech and playback cues. No recordings are retained.
final class OfflineTalk implements AutoCloseable {
    static final String FILE="talk-v1.zip";
    private static final String[] NAMES={"pause","resume","stop","working","paused","review"};
    private static final int RATE=16000, FRAME=320;
    private final Map<String,byte[]> clips=new HashMap<>();
    private final Map<String,List<float[]>> samples=new HashMap<>();
    private final List<float[]> utterance=new ArrayList<>();
    private final Consumer<String> command;
    private int quietFrames,active;
    private volatile boolean closed;
    private AudioRecord recorder;
    private AcousticEchoCanceler aec;
    private AudioTrack track;
    private String playback="";

    static File file(Context c){return new File(c.getNoBackupFilesDir(),FILE);}
    static void install(Context c,InputStream in)throws IOException{
        File stage=File.createTempFile("talk-",".tmp",c.getNoBackupFilesDir());
        try{
            try(FileOutputStream out=new FileOutputStream(stage)){
                byte[] buf=new byte[4096];int total=0,n;
                while((n=in.read(buf))!=-1){
                    if((total+=n)>900000)throw new IOException();
                    out.write(buf,0,n);
                }
            }
            new OfflineTalk(new FileInputStream(stage),ignored->{}).close();
            if(!stage.renameTo(file(c)))throw new IOException();
        }finally{stage.delete();}
    }
    OfflineTalk(InputStream stream,Consumer<String> command)throws IOException{
        this.command=command;
        try(ZipInputStream zip=new ZipInputStream(stream)){
            ZipEntry entry;
            while((entry=zip.getNextEntry())!=null){
                String key=entry.getName().replaceFirst("\\.pcm$","");
                if(!Arrays.asList(NAMES).contains(key) || clips.containsKey(key))throw new IOException();
                ByteArrayOutputStream out=new ByteArrayOutputStream();
                byte[] buf=new byte[4096];int n;
                while((n=zip.read(buf))!=-1){
                    if(out.size()+n>128000)throw new IOException();
                    out.write(buf,0,n);
                }
                byte[] raw=out.toByteArray();
                if((raw.length&1)!=0)throw new IOException();
                List<float[]> ref=new ArrayList<>();
                for(int i=0;i+2*FRAME<=raw.length;i+=2*FRAME){
                    float[] feature=feature(raw,i);if(feature!=null)ref.add(feature);
                }
                if(ref.size()<7)throw new IOException();
                samples.put(key,ref);clips.put(key,raw);
            }
        }
        if(clips.size()!=NAMES.length)throw new IOException();
    }
    // Energy-normalized log spectrum at speech frequencies, 20 ms frames.
    private static float[] feature(byte[] raw,int offset){
        double[] pcm=new double[FRAME];double power=0;
        for(int i=0;i<FRAME;i++){
            int k=offset+i*2;
            double v=(raw[k]&255)|(raw[k+1]<<8);
            power+=v*v;
            pcm[i]=v*(.5-.5*Math.cos(2*Math.PI*i/(FRAME-1)));
        }
        if(power/FRAME<230*230)return null;
        float[] result=new float[24];double length=0;
        for(int i=0;i<result.length;i++){
            double freq=120*Math.pow(4600.0/120,i/23.0),a=2*Math.cos(2*Math.PI*freq/RATE),p=0,q=0;
            for(double v:pcm){double s=v+a*p-q;q=p;p=s;}
            float f=(float)Math.log1p(800*(p*p+q*q-a*p*q)/power);
            result[i]=f;length+=f*f;
        }
        for(int i=0;i<result.length;i++)result[i]/=Math.sqrt(Math.max(length,1e-8));
        return result;
    }
    // Dynamic time warping tolerates small shifts in tempo and initial silence.
    private static double distance(List<float[]> a,List<float[]> b){
        if(a.size()>2*b.size() || b.size()>2*a.size())return 1;
        double[] costs=new double[b.size()+1];Arrays.fill(costs,1e6);costs[0]=0;
        for(float[] left:a){
            double diagonal=costs[0];costs[0]=1e6;
            for(int j=1;j<=b.size();j++){
                float[] right=b.get(j-1);double diff=0;
                for(int f=0;f<left.length;f++){double d=left[f]-right[f];diff+=d*d;}
                double old=costs[j];
                costs[j]=diff+Math.min(diagonal,Math.min(costs[j-1],old)+.025);
                diagonal=old;
            }
        }
        return costs[b.size()]/Math.max(a.size(),b.size());
    }
    private String recognize(){
        double best=1,next=1;String hit="";
        for(String name:NAMES){
            double d=distance(utterance,samples.get(name));
            if(d<best){next=best;hit=name;best=d;}else next=Math.min(d,next);
        }
        if(best>.22 || best>.78*next || !Arrays.asList("pause","stop","resume").contains(hit))return "";
        return hit;
    }
    void input(byte[] chunk){
        if(closed || chunk.length!=2*FRAME)return;
        float[] f=feature(chunk,0);
        if(f!=null){
            quietFrames=0;
            if(utterance.size()<168)utterance.add(f);
            if(++active==4)duck();
        }else if(++quietFrames>=11 && active>0){
            String hit=active>=7 && active<168?recognize():"";
            active=0;utterance.clear();
            if(!closed && !hit.isEmpty()){silence();command.accept(hit);}
            else restore();
        }
    }
    synchronized boolean playing(){
        return track!=null && track.getPlayState()==AudioTrack.PLAYSTATE_PLAYING &&
            track.getPlaybackHeadPosition()<clips.get(playback).length/2;
    }
    private synchronized void duck(){if(playing())track.setVolume(.13f);}
    private synchronized void restore(){if(playing())track.setVolume(1f);}
    synchronized void silence(){
        if(track!=null){track.stop();track.release();track=null;}
    }
    synchronized void say(String message){
        if(closed)return;
        silence();
        playback=message.contains("暂停")?"paused":message.contains("核对")?"review":"working";
        byte[] pcm=clips.get(playback);
        track=new AudioTrack.Builder().setAudioAttributes(new AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ASSISTANT).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .setAudioFormat(new AudioFormat.Builder().setSampleRate(RATE).setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
            .setBufferSizeInBytes(pcm.length).setTransferMode(AudioTrack.MODE_STATIC).build();
        if(track.write(pcm,0,pcm.length)!=pcm.length){silence();throw new IllegalStateException();}
        track.play();
    }
    synchronized void start(Runnable unavailable){
        int size=AudioRecord.getMinBufferSize(RATE,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT);
        recorder=new AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION,RATE,
            AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT,Math.max(size,FRAME*16));
        if(AcousticEchoCanceler.isAvailable()){
            aec=AcousticEchoCanceler.create(recorder.getAudioSessionId());
            if(aec!=null)aec.setEnabled(true);
        }
        recorder.startRecording();
        if(recorder.getRecordingState()!=AudioRecord.RECORDSTATE_RECORDING)throw new IllegalStateException();
        final AudioRecord input=recorder;
        new Thread(()->{
            byte[] buf=new byte[2*FRAME];
            try{
                int pos=0;
                while(!closed){
                    int n=input.read(buf,pos,buf.length-pos,AudioRecord.READ_BLOCKING);
                    if(n<=0)break;
                    if((pos+=n)==buf.length){input(buf);pos=0;}
                }
            }finally{if(!closed)unavailable.run();}
        },"OfflineTalk").start();
    }
    @Override public synchronized void close(){
        closed=true;silence();
        if(aec!=null){aec.release();aec=null;}
        if(recorder!=null){
            if(recorder.getRecordingState()==AudioRecord.RECORDSTATE_RECORDING)recorder.stop();
            recorder.release();recorder=null;
        }
    }
}
