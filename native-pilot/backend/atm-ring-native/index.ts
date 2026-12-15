// Provisioning draft: deploy as atm-ring-native after applying native private schema.
import {createClient} from 'npm:@supabase/supabase-js@2.99.1';
const db=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth:{persistSession:false,autoRefreshToken:false}});
const headers={'Access-Control-Allow-Origin':'https://oficinaautomotrizmedina-cmd.github.io','Access-Control-Allow-Headers':'authorization,apikey,content-type','Access-Control-Allow-Methods':'POST,OPTIONS','Content-Type':'application/json','Cache-Control':'no-store'};
const out=(v:unknown,status=200)=>new Response(JSON.stringify(v),{status,headers});
const uuid=(x:unknown)=>typeof x==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(x);
const token=(x:unknown)=>typeof x==='string'&&x.length>=20&&x.length<=4096;
Deno.serve(async(req)=>{
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
 if(req.method!=='POST')return out({ok:false},405);
 try{
  const b=await req.json();let rpc:string,args:Record<string,unknown>;
  if(b.action==='admin_pair'){
   const jwt=(req.headers.get('Authorization')||'').replace(/^Bearer\s+/i,'');
   if(!jwt)return out({ok:false},401);
   const {data,error}=await db.auth.getUser(jwt);
   if(error||!data?.user)return out({ok:false},401);
   rpc='atm_native_admin_pair';args={p_actor:data.user.id};
  }else if(b.action==='pair'){
   if(!uuid(b.code)||!token(b.fcm_token))return out({ok:false},400);
   rpc='atm_native_pair';args={p_code:b.code,p_fcm_token:b.fcm_token};
  }else if(['state','receipt','refresh_token'].includes(b.action)){
   if(!uuid(b.device_id)||!uuid(b.device_key))return out({ok:false,active:false},401);
   if(b.action==='refresh_token'&&!token(b.fcm_token))return out({ok:false},400);
   if(b.action!=='refresh_token'&&!uuid(b.id))return out({ok:false},400);
   if(b.action==='receipt'&&(!Number.isInteger(b.attempt)||b.attempt<1||typeof b.sound_started!=='boolean'))return out({ok:false},400);
   rpc='atm_native_device_action';args={p_device:b.device_id,p_key:b.device_key,p_action:b.action,p_payload:b.action==='refresh_token'?{fcm_token:b.fcm_token}:b.action==='receipt'?{id:b.id,attempt:b.attempt,sound_started:b.sound_started}:{id:b.id}};
  }else return out({ok:false},400);
  const {data,error}=await db.rpc(rpc,args);
  if(error)return out({ok:false},error.code==='42501'?403:503);
  return out(data,data?.ok===false&&b.action!=='state'?403:200);
 }catch(_){return out({ok:false},503)}
});
