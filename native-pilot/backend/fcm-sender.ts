// Server-only FCM HTTP v1 adapter; requires securely supplied ATM_FCM_SERVICE_ACCOUNT.
// Import into atm-ring dispatch after it claims a valid pilot ring. Never place credentials in app/client source.
const encoder=new TextEncoder();
const base64url=(a:Uint8Array)=>btoa(String.fromCharCode(...a)).replace(/=/g,'').replace(/\+/g,'-').replace(/\//g,'_');
const json64=(value:unknown)=>base64url(encoder.encode(JSON.stringify(value)));
let cache:{access_token:string,project_id:string,until:number}|null=null;
async function access(){
 if(cache&&cache.until>Date.now()+60000)return cache;
 const raw=Deno.env.get('ATM_FCM_SERVICE_ACCOUNT');
 if(!raw)throw Error('FCM no aprovisionado');
 const sa=JSON.parse(raw);
 if(typeof sa.client_email!=='string'||typeof sa.private_key!=='string'||typeof sa.project_id!=='string'||!/^[a-z0-9-]{4,63}$/.test(sa.project_id))throw Error('FCM config inválida');
 const key=await crypto.subtle.importKey('pkcs8',Uint8Array.from(atob(sa.private_key.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g,'')),c=>c.charCodeAt(0)),{name:'RSASSA-PKCS1-v1_5',hash:'SHA-256'},false,['sign']);
 const iat=Math.floor(Date.now()/1000);
 const signed=json64({alg:'RS256',typ:'JWT'})+'.'+json64({iss:sa.client_email,scope:'https://www.googleapis.com/auth/firebase.messaging',aud:'https://oauth2.googleapis.com/token',iat,exp:iat+3600});
 const signature=await crypto.subtle.sign('RSASSA-PKCS1-v1_5',key,encoder.encode(signed));
 const body=new URLSearchParams({grant_type:'urn:ietf:params:oauth:grant-type:jwt-bearer',assertion:signed+'.'+base64url(new Uint8Array(signature))});
 const response=await fetch('https://oauth2.googleapis.com/token',{method:'POST',body,signal:AbortSignal.timeout(6000)});
 const result=await response.json();
 if(!response.ok||typeof result.access_token!=='string')throw Error('FCM autenticación no disponible');
 cache={access_token:result.access_token,project_id:sa.project_id,until:Date.now()+Number(result.expires_in||3600)*1000};
 return cache;
}
export async function sendNative(target:{device_id:string,fcm_token:string}, event:{id:string,mode:string,expires_at:string,attempt:number}){
 const credential=await access();
 const expiry=Date.parse(event.expires_at),ttl=Math.max(0,Math.min(600,Math.floor((expiry-Date.now())/1000)));
 if(ttl<1)return false;
 const response=await fetch('https://fcm.googleapis.com/v1/projects/'+credential.project_id+'/messages:send',{
  method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+credential.access_token},
  body:JSON.stringify({message:{token:target.fcm_token,data:{kind:'atm-ring',id:event.id,mode:event.mode,expires_ms:String(expiry),attempt:String(event.attempt),device_id:target.device_id},android:{priority:'HIGH',ttl:ttl+'s',collapse_key:event.id}}}),signal:AbortSignal.timeout(6000)
 });
 return response.ok;
}
