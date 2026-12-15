package sv.medina.atm.timbrepilot;

import android.content.Intent;
import android.app.NotificationManager;
import android.os.Build;
import com.google.firebase.messaging.FirebaseMessagingService;
import com.google.firebase.messaging.RemoteMessage;

public final class RingReceiver extends FirebaseMessagingService {
    @Override public void onNewToken(String token){
        NativeApi api=new NativeApi(this);
        if(api.paired())try{api.refreshToken(token);}catch(Exception ignored){}
    }
    @Override public void onMessageReceived(RemoteMessage m){
        NativeApi api=new NativeApi(this);
        if(!api.paired())return;
        var d=m.getData();
        if("atm-ring-stop".equals(d.get("kind"))&&api.id().equals(d.get("device_id"))&&api.isLatestRing(d.get("id"))){
            Intent stop=new Intent(this,RingSoundService.class).setAction(RingSoundService.STOP).putExtra("id",d.get("id"));
            try{startService(stop);}catch(RuntimeException ignored){}
            RingNotifications.cancel(this);return;
        }
        RingPolicy r=RingPolicy.parse(d,api.id(),System.currentTimeMillis());
        if(r==null||!api.accept(r))return;
        Intent i=new Intent(this,RingSoundService.class).setAction(RingSoundService.START)
            .putExtra("id",r.id).putExtra("mode",r.mode).putExtra("expires",r.expires).putExtra("attempt",r.attempt);
        // High priority FCM can normally start a short-lived foreground service even on a locked phone.
        if(m.getPriority()==RemoteMessage.PRIORITY_HIGH)try{startForegroundService(i);return;}catch(RuntimeException ignored){}
        // OS fallback: system notification plays the dedicated five-second tone; continuous uses FLAG_INSISTENT.
        try{
            getSystemService(NotificationManager.class).notify(RingNotifications.ID,
                RingNotifications.notification(this,RingNotifications.SOUND_CHANNEL,r.expires,false,"continuous".equals(r.mode)));
            api.receipt(r.id,r.attempt,false);
        }catch(Exception ignored){}
    }
}
