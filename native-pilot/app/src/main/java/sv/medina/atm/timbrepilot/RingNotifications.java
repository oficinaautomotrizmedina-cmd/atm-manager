package sv.medina.atm.timbrepilot;

import android.app.*;
import android.content.*;
import android.media.AudioAttributes;
import android.net.Uri;
import android.os.Build;

final class RingNotifications {
    static final int ID=17035;
    static final String SOUND_CHANNEL="atm_timbre_alarma_v1", PLAYER_CHANNEL="atm_timbre_reproduccion_v1";
    static void channels(Context c){
        NotificationManager m=c.getSystemService(NotificationManager.class);
        NotificationChannel audible=new NotificationChannel(SOUND_CHANNEL,"Timbre ATM",NotificationManager.IMPORTANCE_HIGH);
        audible.setDescription("Avisos urgentes del administrador de ATM");
        audible.setSound(Uri.parse("android.resource://"+c.getPackageName()+"/"+R.raw.atm_beep),
                new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build());
        audible.enableVibration(true); audible.setVibrationPattern(new long[]{0,150,150,150,150,150,150,150,150});
        audible.setLockscreenVisibility(Notification.VISIBILITY_PUBLIC);
        m.createNotificationChannel(audible);
        NotificationChannel player=new NotificationChannel(PLAYER_CHANNEL,"Timbre activo de ATM",NotificationManager.IMPORTANCE_HIGH);
        player.setSound(null,null);player.enableVibration(false);player.setLockscreenVisibility(Notification.VISIBILITY_PUBLIC);
        m.createNotificationChannel(player);
    }
    static Notification notification(Context c,String channel,long expires,boolean ongoing,boolean insistent){
        channels(c);
        Intent i=new Intent(c,MainActivity.class).setAction(MainActivity.ACTION_OPEN_ATM).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP);
        PendingIntent tap=PendingIntent.getActivity(c,0,i,PendingIntent.FLAG_UPDATE_CURRENT|PendingIntent.FLAG_IMMUTABLE);
        Notification n=new Notification.Builder(c,channel)
            .setSmallIcon(R.drawable.ic_ring).setContentTitle("ATM Manager").setContentText("Revisa la aplicación.")
            .setCategory(Notification.CATEGORY_ALARM).setVisibility(Notification.VISIBILITY_PUBLIC)
            .setContentIntent(tap).setAutoCancel(!ongoing).setOngoing(ongoing)
            .setTimeoutAfter(Math.max(1000,expires-System.currentTimeMillis())).build();
        if(insistent)n.flags|=Notification.FLAG_INSISTENT;
        return n;
    }
    static void cancel(Context c){c.getSystemService(NotificationManager.class).cancel(ID);}
}
