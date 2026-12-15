package sv.medina.atm.timbrepilot;

import android.app.Service;
import android.content.Intent;
import android.media.AudioAttributes;
import android.media.MediaPlayer;
import android.os.*;
import java.util.concurrent.*;

public final class RingSoundService extends Service {
    static final String START="sv.medina.atm.timbrepilot.START", STOP="sv.medina.atm.timbrepilot.STOP";
    private Handler handler;
    private MediaPlayer player;
    private ExecutorService worker;
    private String id;
    private long expires;
    private int attempt;
    private boolean polling,continuous;
    private final Runnable end=()->finish(false);
    private final Runnable poll=new Runnable(){@Override public void run(){
        if(id==null)return;
        if(System.currentTimeMillis()>=expires){finish(true);return;}
        if(!polling) {
            polling=true;String current=id;
            worker.execute(()->{
                Boolean active=null;
                try{active=new NativeApi(RingSoundService.this).state(current).getBoolean("active");}catch(Exception ignored){}
                Boolean result=active;
                handler.post(()->{polling=false;if(current.equals(id)&&Boolean.FALSE.equals(result))finish(true);});
            });
        }
        handler.postDelayed(this,4000);
    }};
    @Override public void onCreate(){super.onCreate();handler=new Handler(Looper.getMainLooper());worker=Executors.newSingleThreadExecutor();}
    @Override public IBinder onBind(Intent i){return null;}
    @Override public int onStartCommand(Intent i,int flags,int startId){
        if(i==null){stopSelf();return START_NOT_STICKY;}
        if(STOP.equals(i.getAction())){
            String x=i.getStringExtra("id");if(id==null||x==null||x.equals(id))finish(true);return START_NOT_STICKY;
        }
        String incoming=i.getStringExtra("id"),mode=i.getStringExtra("mode");
        long deadline=i.getLongExtra("expires",0);int n=i.getIntExtra("attempt",0);
        if(!START.equals(i.getAction())||incoming==null||deadline<=System.currentTimeMillis()||!new NativeApi(this).paired()){stopSelf();return START_NOT_STICKY;}
        if(incoming.equals(id)&&continuous&&player!=null){attempt=Math.max(attempt,n);receipt(incoming,n,true);return START_NOT_STICKY;}
        cleanupPlayer();handler.removeCallbacks(end);handler.removeCallbacks(poll);
        id=incoming;expires=deadline;attempt=n;continuous="continuous".equals(mode);
        try{
            startForeground(RingNotifications.ID,RingNotifications.notification(this,RingNotifications.PLAYER_CHANNEL,expires,true,false));
            player=MediaPlayer.create(this,R.raw.atm_beep,new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build(),0);
            if(player==null)throw new IllegalStateException("No audio");
            player.setWakeMode(this,PowerManager.PARTIAL_WAKE_LOCK);player.setLooping(continuous);player.start();
            receipt(id,attempt,true);
            handler.postDelayed(end,Math.min(expires-System.currentTimeMillis(),continuous?RingPolicy.MAX_MS:5000));
            if(continuous)handler.postDelayed(poll,2000);
            else handler.postDelayed(poll,1000);
        }catch(RuntimeException e){
            getSystemService(android.app.NotificationManager.class).notify(RingNotifications.ID,RingNotifications.notification(this,RingNotifications.SOUND_CHANNEL,expires,false,continuous));
            receipt(id,attempt,false);finish(false);
        }
        return START_NOT_STICKY;
    }
    private void receipt(String ring,int n,boolean sound){if(ring!=null)worker.execute(()->{try{new NativeApi(this).receipt(ring,n,sound);}catch(Exception ignored){}});}
    private void cleanupPlayer(){if(player!=null){try{player.stop();}catch(Exception ignored){}player.release();player=null;}}
    private void finish(boolean remove){
        handler.removeCallbacks(end);handler.removeCallbacks(poll);cleanupPlayer();id=null;
        stopForeground(remove?STOP_FOREGROUND_REMOVE:STOP_FOREGROUND_DETACH);
        if(remove)RingNotifications.cancel(this);stopSelf();
    }
    @Override public void onDestroy(){handler.removeCallbacksAndMessages(null);cleanupPlayer();worker.shutdownNow();super.onDestroy();}
}
