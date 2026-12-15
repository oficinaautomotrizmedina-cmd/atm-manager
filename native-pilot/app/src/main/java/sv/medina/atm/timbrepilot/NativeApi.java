package sv.medina.atm.timbrepilot;

import android.content.Context;
import android.content.SharedPreferences;
import org.json.JSONObject;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;

final class NativeApi {
    // Deliberately separate from the live web endpoint; enabled only after provisioning.
    private static final String URL="https://mnwqvzhjkkoxcjxdolac.supabase.co/functions/v1/atm-ring-native";
    private final SharedPreferences prefs;
    NativeApi(Context ctx){prefs=ctx.getSharedPreferences("pilot_binding",Context.MODE_PRIVATE);}
    String id(){return prefs.getString("device_id",null);}
    String key(){return prefs.getString("device_key",null);}
    boolean paired(){return id()!=null&&key()!=null;}
    JSONObject request(JSONObject data)throws Exception{
        HttpURLConnection c=(HttpURLConnection)new URL(URL).openConnection();
        c.setInstanceFollowRedirects(false); c.setConnectTimeout(5000);c.setReadTimeout(5000);
        c.setRequestMethod("POST");c.setDoOutput(true);c.setRequestProperty("Content-Type","application/json");
        try{
            try(OutputStream out=c.getOutputStream()){out.write(data.toString().getBytes(StandardCharsets.UTF_8));}
            int status=c.getResponseCode();
            if(status<200||status>=300)throw new IOException("Servidor no disponible ("+status+")");
            try(InputStream in=c.getInputStream(); ByteArrayOutputStream b=new ByteArrayOutputStream()){
                byte[] buffer=new byte[2048]; int n; while((n=in.read(buffer))!=-1){b.write(buffer,0,n);if(b.size()>32768)throw new IOException("Respuesta inválida");}
                return new JSONObject(b.toString("UTF-8"));
            }
        }finally{c.disconnect();}
    }
    void pair(String code,String token)throws Exception{
        JSONObject r=request(new JSONObject().put("action","pair").put("code",code).put("fcm_token",token));
        if(!r.optBoolean("ok"))throw new IOException("No se pudo vincular PRUEBA");
        String id=r.getString("device_id"),key=r.getString("device_key");
        if(id.isEmpty()||key.isEmpty())throw new IOException("Vinculación incompleta");
        prefs.edit().putString("device_id",id).putString("device_key",key).remove("last_ring").remove("last_attempt").apply();
    }
    JSONObject authenticated(String action)throws Exception{
        if(!paired())throw new IOException("Teléfono no vinculado");
        return new JSONObject().put("action",action).put("device_id",id()).put("device_key",key());
    }
    void refreshToken(String token)throws Exception{request(authenticated("refresh_token").put("fcm_token",token));}
    JSONObject state(String ring)throws Exception{return request(authenticated("state").put("id",ring));}
    void receipt(String ring,int attempt,boolean sound)throws Exception{
        request(authenticated("receipt").put("id",ring).put("attempt",attempt).put("sound_started",sound));
    }
    boolean isLatestRing(String id){return id!=null&&id.equals(prefs.getString("last_ring",""));}
    synchronized boolean accept(RingPolicy r){
        String last=prefs.getString("last_ring","");
        int attempt=prefs.getInt("last_attempt",0);
        if(last.equals(r.id)&&r.attempt<=attempt)return false;
        prefs.edit().putString("last_ring",r.id).putInt("last_attempt",r.attempt).apply();
        return true;
    }
}
