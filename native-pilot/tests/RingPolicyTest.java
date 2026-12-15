package sv.medina.atm.timbrepilot;
import java.util.*;
public class RingPolicyTest{
 public static void main(String[] args){
  long now=System.currentTimeMillis();String dev=UUID.randomUUID().toString();
  Map<String,String> data=new HashMap<>(Map.of("kind","atm-ring","id",UUID.randomUUID().toString(),"device_id",dev,"mode","continuous","expires_ms",Long.toString(now+600000),"attempt","1"));
  RingPolicy r=RingPolicy.parse(data,dev,now);assert r!=null&&r.soundDuration(now)==600000;
  data.put("mode","cycles");assert RingPolicy.parse(data,dev,now).soundDuration(now)==5000;
  assert RingPolicy.parse(data,"otros",now)==null;assert RingPolicy.parse(data,null,now)==null;
  data.put("expires_ms",Long.toString(now-1));assert RingPolicy.parse(data,dev,now)==null;
  data.put("expires_ms",Long.toString(now+700000));assert RingPolicy.parse(data,dev,now)==null;
  data.put("expires_ms",Long.toString(now+600000));data.put("mode","arbitrary");assert RingPolicy.parse(data,dev,now)==null;
  data.put("mode","continuous");data.put("attempt","99");assert RingPolicy.parse(data,dev,now)==null;
  data.put("attempt","1");data.put("id","malformed");assert RingPolicy.parse(data,dev,now)==null;
  System.out.println("9 pruebas de política de timbre correctas");
 }
}