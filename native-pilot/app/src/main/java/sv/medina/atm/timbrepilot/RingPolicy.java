package sv.medina.atm.timbrepilot;

import java.util.Map;
import java.util.UUID;

final class RingPolicy {
    static final long MAX_MS = 10 * 60 * 1000L;
    final String id, mode, deviceId;
    final long expires;
    final int attempt;
    private RingPolicy(String id,String mode,String deviceId,long expires,int attempt) {
        this.id=id; this.mode=mode; this.deviceId=deviceId; this.expires=expires;this.attempt=attempt;
    }
    static RingPolicy parse(Map<String,String> d,String pairedDevice,long now) {
        try {
            if (!"atm-ring".equals(d.get("kind")) || pairedDevice==null || !pairedDevice.equals(d.get("device_id"))) return null;
            String id=UUID.fromString(d.get("id")).toString();
            String mode=d.get("mode"); if (!"continuous".equals(mode)&&!"cycles".equals(mode)) return null;
            long expires=Long.parseLong(d.get("expires_ms"));
            int attempt=Integer.parseInt(d.get("attempt"));
            if(expires<=now || expires-now>MAX_MS+15000 || attempt<1 || attempt>40) return null;
            return new RingPolicy(id,mode,pairedDevice,expires,attempt);
        } catch(RuntimeException e){return null;}
    }
    long soundDuration(long now){return Math.max(0,Math.min(expires-now,"cycles".equals(mode)?5000:MAX_MS));}
}
