-- ATM Manager: isolated attendance/entry notices pilot. No existing table or policy changed.
create schema atm_entry_private;
revoke all on schema atm_entry_private from public, anon, authenticated;
grant usage on schema atm_entry_private to authenticated;
create table atm_entry_private.arrivals (
 user_id uuid not null references auth.users(id) on delete cascade,
 work_day date not null,
 arrived_at timestamptz,
 method text check (method in ('simulated_scan','pilot_pin')),
 failures integer not null default 0 check (failures between 0 and 3),
 pin_failures integer not null default 0,
 pin_retry_at timestamptz,
 primary key(user_id,work_day)
);
create table atm_entry_private.notices (
 id uuid primary key default gen_random_uuid(),
 request_id uuid not null unique,
 author_id uuid not null references auth.users(id) on delete cascade,
 recipient_id uuid not null references auth.users(id) on delete cascade,
 title text not null check (char_length(title) between 1 and 120),
 message text not null check (char_length(message) between 1 and 3000),
 kind text not null check (kind in ('info','task')),
 minutes integer,
 deliver_on date not null,
 created_at timestamptz not null default now(),
 read_at timestamptz,
 started_at timestamptz,
 finished_at timestamptz,
 check ((kind='info' and minutes is null) or (kind='task' and minutes between 1 and 1440)),
 check (finished_at is null or started_at is not null)
);
create index atm_entry_notices_recipient_day on atm_entry_private.notices(recipient_id,deliver_on);
create index atm_entry_notices_author on atm_entry_private.notices(author_id,created_at desc);
alter table atm_entry_private.arrivals enable row level security;
alter table atm_entry_private.notices enable row level security;
revoke all on all tables in schema atm_entry_private from public, anon, authenticated;

create function atm_entry_private.notice_json(n atm_entry_private.notices, t timestamptz)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object(
 'id',n.id,'title',n.title,'message',n.message,'kind',n.kind,'minutes',n.minutes,
 'recipient_id',n.recipient_id,'deliver_on',n.deliver_on,'created_at',n.created_at,
 'read_at',n.read_at,'started_at',n.started_at,'finished_at',n.finished_at,
 'deadline',n.started_at+make_interval(mins=>n.minutes),
 'state',case when n.kind='info' then case when n.read_at is null then 'pending' else 'read' end
 when n.finished_at is not null then 'finished'
 when n.started_at is null then 'pending'
 when n.started_at+make_interval(mins=>n.minutes)<=t then 'expired'
 else 'running' end);
$$;
revoke all on function atm_entry_private.notice_json(atm_entry_private.notices,timestamptz) from public,anon,authenticated;

create function atm_entry_private.dispatch(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 actor uuid:=auth.uid();
 prof public.atm_profiles%rowtype;
 a atm_entry_private.arrivals%rowtype;
 n atm_entry_private.notices%rowtype;
 t timestamptz:=clock_timestamp();
 d date:=(t at time zone 'America/El_Salvador')::date;
 target uuid; rid uuid; title_text text; body_text text; kind_text text; mins integer; delivery date;
 rows_json jsonb; people_json jsonb; outcome text:=''; pin_wait integer:=0;
begin
 if actor is null then raise exception 'Sesión requerida' using errcode='42501'; end if;
 select * into prof from public.atm_profiles where user_id=actor and active=true;
 if not found then raise exception 'Cuenta inactiva' using errcode='42501'; end if;
 if p_action in ('admin_list','admin_create') then
  if prof.role is distinct from 'admin' then raise exception 'Sin permiso' using errcode='42501'; end if;
  if p_action='admin_create' then
   target:=(p_payload->>'recipient_id')::uuid; rid:=(p_payload->>'request_id')::uuid;
   if target is null or rid is null then raise exception 'Destinatario o solicitud inválida'; end if;
   if not exists(select 1 from public.atm_profiles p where p.user_id=target and p.active and p.role='employee' and lower(btrim(p.username))='prueba') then
    raise exception 'El piloto solo admite al usuario PRUEBA' using errcode='42501';
   end if;
   title_text:=btrim(coalesce(p_payload->>'title','')); body_text:=btrim(coalesce(p_payload->>'message','')); kind_text:=p_payload->>'kind';
   if char_length(title_text) not between 1 and 120 or char_length(body_text) not between 1 and 3000 or kind_text is null or kind_text not in ('info','task') then raise exception 'Revisá el título, la descripción y el tipo'; end if;
   if kind_text='task' then
    mins:=(p_payload->>'minutes')::integer;
    if mins is null or mins not between 1 and 1440 then raise exception 'Tiempo inválido'; end if;
   else mins:=null; end if;
   delivery:=coalesce(nullif(p_payload->>'deliver_on','')::date,d);
   if delivery<d then raise exception 'La fecha de entrega no puede ser anterior a hoy'; end if;
   insert into atm_entry_private.notices(request_id,author_id,recipient_id,title,message,kind,minutes,deliver_on)
    values(rid,actor,target,title_text,body_text,kind_text,mins,delivery) on conflict(request_id) do nothing;
   select * into n from atm_entry_private.notices where request_id=rid and author_id=actor;
   if not found or n.recipient_id<>target or n.title<>title_text or n.message<>body_text or n.kind<>kind_text or n.minutes is distinct from mins or n.deliver_on<>delivery then raise exception 'Solicitud duplicada o diferente'; end if;
   return jsonb_build_object('ok',true,'notice',atm_entry_private.notice_json(n,t));
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',p.user_id,'name',p.display_name,'username',p.username,'enabled',lower(btrim(p.username))='prueba') order by p.display_name),'[]'::jsonb)
   into people_json from public.atm_profiles p where p.active and p.role='employee';
  select coalesce(jsonb_agg(q.row_json order by q.created_at desc),'[]'::jsonb) into rows_json
   from (select x.created_at,atm_entry_private.notice_json(x,t)||jsonb_build_object('recipient',p.display_name,'recipient_username',p.username) row_json
   from atm_entry_private.notices x join public.atm_profiles p on p.user_id=x.recipient_id
   order by x.created_at desc limit 500) q;
  return jsonb_build_object('server_now',t,'people',people_json,'notices',rows_json);
 end if;
 if prof.role is distinct from 'employee' or lower(btrim(prof.username)) is distinct from 'prueba' then
  raise exception 'Piloto exclusivo de PRUEBA' using errcode='42501';
 end if;
 if p_action not in ('state','scan','pin','read','start','finish','continue') then raise exception 'Acción no admitida'; end if;
 if p_action in ('scan','pin') then
  insert into atm_entry_private.arrivals(user_id,work_day) values(actor,d) on conflict do nothing;
  select * into a from atm_entry_private.arrivals where user_id=actor and work_day=d for update;
  if p_action='scan' then
   if a.failures>=3 then outcome:='pin';
   elsif random() < (case a.failures when 0 then 0.16 when 1 then 0.07 else 0.04 end) then
    update atm_entry_private.arrivals set failures=failures+1 where user_id=actor and work_day=d returning * into a;
    outcome:=case when a.failures>=3 then 'pin' else 'error' end;
   else
    update atm_entry_private.arrivals set arrived_at=coalesce(arrived_at,t),method=coalesce(method,'simulated_scan'),failures=0,pin_failures=0,pin_retry_at=null where user_id=actor and work_day=d returning * into a;
    outcome:='accepted';
   end if;
  else
   if a.failures<3 then raise exception 'El PIN se habilita después de tres intentos fallidos'; end if;
   if a.pin_retry_at is not null and a.pin_retry_at>t then
    outcome:='pin_wait';pin_wait:=ceil(extract(epoch from a.pin_retry_at-t))::integer;
   elsif coalesce(p_payload->>'pin','')<>'1234' then
    update atm_entry_private.arrivals set pin_failures=case when pin_failures>=4 then 0 else pin_failures+1 end,
    pin_retry_at=case when pin_failures>=4 then t+interval '60 seconds' else null end
    where user_id=actor and work_day=d returning * into a;
    outcome:='pin_error';
   else
    update atm_entry_private.arrivals set arrived_at=coalesce(arrived_at,t),method=coalesce(method,'pilot_pin'),failures=0,pin_failures=0,pin_retry_at=null where user_id=actor and work_day=d returning * into a;
    outcome:='accepted';
   end if;
  end if;
 else
  select * into a from atm_entry_private.arrivals where user_id=actor and work_day=d;
  if p_action in ('read','start','finish','continue') and a.arrived_at is null then raise exception 'Primero registrá tu entrada'; end if;
  if p_action in ('read','start','finish') then
   select * into n from atm_entry_private.notices where id=(p_payload->>'id')::uuid and recipient_id=actor and deliver_on<=d for update;
   if not found then raise exception 'Notificación no disponible' using errcode='42501'; end if;
   if p_action='read' and n.kind='info' then
    update atm_entry_private.notices set read_at=coalesce(read_at,t) where id=n.id returning * into n;
   elsif p_action='start' and n.kind='task' then
    update atm_entry_private.notices set started_at=coalesce(started_at,t) where id=n.id returning * into n;
   elsif p_action='finish' and n.kind='task' and n.started_at is not null then
    if n.finished_at is null and t<n.started_at+make_interval(mins=>n.minutes) then
     update atm_entry_private.notices set finished_at=t where id=n.id returning * into n;
    end if;
   else raise exception 'Acción no válida para esta notificación';
   end if;
  end if;
 end if;
 select coalesce(jsonb_agg(atm_entry_private.notice_json(x,t) order by x.created_at),'[]'::jsonb) into rows_json
 from atm_entry_private.notices x where x.recipient_id=actor and x.deliver_on<=d
 and ((x.kind='info' and x.read_at is null) or (x.kind='task' and x.finished_at is null and (x.started_at is null or x.started_at+make_interval(mins=>x.minutes)>t)));
 return jsonb_build_object('server_now',t,'day',d,'arrival',a.arrived_at,'failures',coalesce(a.failures,0),'outcome',outcome,'pin_wait',pin_wait,
 'pending',rows_json,'can_continue',a.arrived_at is not null and jsonb_array_length(rows_json)=0,
 'notice',case when n.id is null then null else atm_entry_private.notice_json(n,t) end);
end;
$$;
revoke all on function atm_entry_private.dispatch(text,jsonb) from public,anon,authenticated;
grant execute on function atm_entry_private.dispatch(text,jsonb) to authenticated;
create function public.atm_entry_pilot(p_action text,p_payload jsonb default '{}'::jsonb)
returns jsonb language sql security invoker set search_path='' as $$
 select atm_entry_private.dispatch(p_action,coalesce(p_payload,'{}'::jsonb));
$$;
revoke all on function public.atm_entry_pilot(text,jsonb) from public,anon,authenticated;
grant execute on function public.atm_entry_pilot(text,jsonb) to authenticated;
notify pgrst,'reload schema';