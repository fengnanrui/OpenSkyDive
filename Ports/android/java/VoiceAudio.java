package app.openskydive.agent;

import android.media.*;
import android.media.audiofx.AcousticEchoCanceler;
import java.util.function.Consumer;

// Frames are borrowed for one callback. Capture and playback stay independent.
final class VoiceAudio implements AutoCloseable {
    static final int RATE=16000, FRAME=320;
    private volatile boolean captureStopped;
    private boolean closed;
    private int samples;
    private AudioRecord recorder;
    private AcousticEchoCanceler aec;
    private AudioTrack track;
    synchronized boolean playing(){
        return track!=null && track.getPlayState()==AudioTrack.PLAYSTATE_PLAYING &&
            track.getPlaybackHeadPosition()<samples;
    }
    synchronized void duck(){if(playing())track.setVolume(.13f);}
    synchronized void restore(){if(playing())track.setVolume(1f);}
    synchronized void silence(){
        if(track!=null){track.stop();track.release();track=null;}
    }
    synchronized void play(byte[] pcm,int rate){
        if(closed)return;
        silence();samples=pcm.length/2;
        track=new AudioTrack.Builder().setAudioAttributes(new AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ASSISTANT).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .setAudioFormat(new AudioFormat.Builder().setSampleRate(rate).setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
            .setBufferSizeInBytes(pcm.length).setTransferMode(AudioTrack.MODE_STATIC).build();
        if(track.write(pcm,0,pcm.length)!=pcm.length){silence();throw new IllegalStateException();}
        track.play();
    }
    synchronized void start(Consumer<byte[]> frames,Runnable unavailable){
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
                while(!captureStopped){
                    int n=input.read(buf,pos,buf.length-pos,AudioRecord.READ_BLOCKING);
                    if(n<=0)break;
                    if((pos+=n)==buf.length){frames.accept(buf);pos=0;}
                }
            }finally{if(!captureStopped)unavailable.run();}
        },"OfflineTalk").start();
    }
    @Override public synchronized void close(){
        closed=true;silence();stopCapture();
    }
    synchronized void stopCapture(){
        captureStopped=true;
        if(aec!=null){aec.release();aec=null;}
        if(recorder!=null){
            if(recorder.getRecordingState()==AudioRecord.RECORDSTATE_RECORDING)recorder.stop();
            recorder.release();recorder=null;
        }
    }
}
