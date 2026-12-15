const CACHE='atm-manager-shell-v34';
self.addEventListener('install',event=>{self.skipWaiting()});
self.addEventListener('activate',event=>{event.waitUntil(self.clients.claim())});
self.addEventListener('fetch',event=>{
 if(event.request.method!=='GET'||event.request.mode!=='navigate')return;
 const incoming=new URL(event.request.url);
 const scope=new URL(self.registration.scope);
 // Los accesos directos antiguos abren la raíz de la PWA: servir el
 // mismo index.html canónico que funciona al abrirlo directamente.
 // Conservar parámetros de avisos y trabajos y evitar una respuesta vieja.
 if(incoming.origin===scope.origin&&incoming.pathname===scope.pathname){
  const fresh=new URL('./index.html',scope);
  fresh.search=incoming.search;
  fresh.searchParams.set('atm_inicio',String(Date.now()));
  event.respondWith(fetch(fresh.href,{cache:'no-store',credentials:'same-origin'}).catch(()=>new Response('<h2>ATM Manager: se necesita conexión a internet</h2>',{headers:{'Content-Type':'text/html; charset=utf-8'}})));
  return;
 }
 event.respondWith(fetch(event.request,{cache:'no-store'}).catch(()=>new Response('<h2>ATM Manager: se necesita conexión a internet</h2>',{headers:{'Content-Type':'text/html; charset=utf-8'}})));
});
self.addEventListener('push',event=>{
 let data={title:'ATM Manager',body:'Tenés un nuevo aviso.',url:self.registration.scope};
 try{if(event.data)data={...data,...event.data.json()}}catch(_){if(event.data)data.body=event.data.text()}
 const isRing=data.kind==='atm-ring'&&/^[0-9a-f-]{36}$/i.test(String(data.ring_id||''))&&String(data.tag||'')==='atm-ring-'+data.ring_id;
 const options={body:String(data.body||'Tenés un nuevo aviso.').slice(0,220),icon:'./icon-192.png',badge:'./icon-192.png',tag:data.tag||undefined,renotify:false,data:{url:data.url||self.registration.scope},vibrate:[200,100,200]};
 if(isRing){options.body='Revisa la aplicación.';options.tag='atm-ring-'+data.ring_id;options.renotify=true;options.data={url:self.registration.scope,ring_id:data.ring_id};options.vibrate=Array.from({length:33},(_,i)=>i%2?150:150);}
 event.waitUntil((async()=>{
  if(isRing&&(!Number.isFinite(Date.parse(data.expires_at))||Date.parse(data.expires_at)<=Date.now()))return;
  await self.registration.showNotification(data.title||'ATM Manager',options);
  if(isRing){
   const clients=await self.clients.matchAll({type:'window',includeUncontrolled:true});for(const client of clients)client.postMessage({type:'atm-ring-push',id:data.ring_id});
  }
  if(String(data.tag||'').startsWith('atm-attendance-')){
   const clients=await self.clients.matchAll({type:'window',includeUncontrolled:true});
   for(const client of clients)client.postMessage({type:'atm-attendance-changed'});
  }
 })());
});
self.addEventListener('notificationclick',event=>{
 event.notification.close();
 const candidate=event.notification.data?.url||self.registration.scope;
 const target=new URL(candidate,self.registration.scope);
 if(target.origin!==self.location.origin||!target.pathname.startsWith(new URL(self.registration.scope).pathname))return;
 event.waitUntil((async()=>{
  const windows=await self.clients.matchAll({type:'window',includeUncontrolled:true});
  for(const client of windows){
   try{const p=new URL(client.url);if(p.origin===target.origin&&p.pathname===target.pathname){
    if('navigate' in client)await client.navigate(target.href);
    return client.focus();
   }}catch(_){}
  }
  return self.clients.openWindow(target.href);
 })());
});

self.addEventListener('message',event=>{const d=event.data;if(d?.type==='atm-ring-clear'&&/^[0-9a-f-]{36}$/i.test(String(d.id||'')))event.waitUntil(self.registration.getNotifications({tag:'atm-ring-'+d.id}).then(items=>items.forEach(item=>item.close())));});
