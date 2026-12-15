package sv.medina.atm.timbrepilot;

import android.Manifest;
import android.app.Activity;
import android.content.*;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.net.Uri;
import android.os.*;
import android.provider.Settings;
import android.view.Gravity;
import android.widget.*;
import com.google.firebase.messaging.FirebaseMessaging;
import java.util.UUID;
import java.util.concurrent.*;

public final class MainActivity extends Activity {
    static final String ACTION_OPEN_ATM="sv.medina.atm.timbrepilot.OPEN";
    private static final String ATM_URL="https://oficinaautomotrizmedina-cmd.github.io/atm-manager/";
    private final ExecutorService worker=Executors.newSingleThreadExecutor();
    private NativeApi api; private TextView status;private EditText code;private Button pair;
    @Override public void onCreate(Bundle b){
        super.onCreate(b);api=new NativeApi(this);RingNotifications.channels(this);
        LinearLayout layout=new LinearLayout(this);layout.setOrientation(LinearLayout.VERTICAL);layout.setPadding(dp(24),dp(36),dp(24),dp(24));layout.setGravity(Gravity.CENTER_VERTICAL);layout.setBackgroundColor(Color.WHITE);
        TextView title=new TextView(this);title.setText("Timbre ATM");title.setTextSize(30);title.setTextColor(Color.rgb(14,96,77));layout.addView(title);
        TextView sub=new TextView(this);sub.setText("Receptor de avisos · PRUEBA");sub.setTextSize(17);layout.addView(sub);
        status=new TextView(this);status.setPadding(0,dp(20),0,dp(16));layout.addView(status);
        code=new EditText(this);code.setSingleLine(true);code.setHint("Código de vinculación de ATM");layout.addView(code);
        pair=new Button(this);pair.setText("Vincular teléfono");pair.setOnClickListener(v->pair());layout.addView(pair);
        Button settings=new Button(this);settings.setText("Revisar permisos de notificación");settings.setOnClickListener(v->permissionSettings());layout.addView(settings);
        Button open=new Button(this);open.setText("Abrir ATM");open.setOnClickListener(v->openAtm());layout.addView(open);setContentView(layout);
        if(Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},10);
        draw();if(ACTION_OPEN_ATM.equals(getIntent().getAction()))openAtm();
    }
    @Override protected void onNewIntent(Intent i){super.onNewIntent(i);setIntent(i);if(ACTION_OPEN_ATM.equals(i.getAction()))openAtm();}
    @Override protected void onResume(){super.onResume();if(api!=null)draw();if(api!=null&&api.paired())FirebaseMessaging.getInstance().getToken().addOnSuccessListener(token->{if(!worker.isShutdown())worker.execute(()->{try{api.refreshToken(token);}catch(Exception ignored){}});});}
    private int dp(int n){return Math.round(n*getResources().getDisplayMetrics().density);}
    private void draw(){
        status.setText(api.paired()?"Teléfono vinculado a PRUEBA. Puedes cerrar esta aplicación.":"Pendiente de vinculación con el administrador de ATM.");
        code.setEnabled(!api.paired());pair.setEnabled(!api.paired());
    }
    private void pair(){
        String value=code.getText().toString().trim();try{UUID.fromString(value);}catch(Exception e){status.setText("Introduce el código completo generado por ATM.");return;}
        pair.setEnabled(false);status.setText("Vinculando…");
        FirebaseMessaging.getInstance().getToken().addOnCompleteListener(task->{
            if(!task.isSuccessful()){status.setText("Firebase no está disponible. Revisa la conexión y Servicios de Google Play.");pair.setEnabled(true);return;}
            worker.execute(()->{try{api.pair(value,task.getResult());runOnUiThread(()->{code.setText("");draw();});}
            catch(Exception e){runOnUiThread(()->{status.setText("No se pudo vincular. Verifica el código y vuelve a intentar.");pair.setEnabled(true);});}});
        });
    }
    private void permissionSettings(){startActivity(new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE,getPackageName()));}
    private void openAtm(){
        stopService(new Intent(this,RingSoundService.class));RingNotifications.cancel(this);
        startActivity(new Intent(Intent.ACTION_VIEW,Uri.parse(ATM_URL)));finish();
    }
    @Override protected void onDestroy(){worker.shutdown();super.onDestroy();}
}
