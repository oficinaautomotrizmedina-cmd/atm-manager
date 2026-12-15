-- BORRADOR: verificar esquema real y autorización antes de aplicar.
-- Pilot punctuality: private server-side records, no changes to other users.
alter table atm_entry_private.arrivals
 add column if not exists justification text,
 add column if not exists justification_at timestamptz,
 add column if not exists approved_at timestamptz,
 add column if not exists approved_by uuid references auth.users(id);
create or replace function atm_entry_private.late_minutes(v timestamptz)
returns integer language sql stable set search_path='' as $$
 select case when v is null then null else extract(hour from v at time zone 'America/El_Salvador')::int*60+extract(minute from v at time zone 'America/El_Salvador')::int-480 end
$$;
revoke all on function atm_entry_private.late_minutes(timestamptz) from public,anon,authenticated;
create or replace function atm_entry_private.punctuality_json(a atm_entry_private.arrivals)
returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('user_id',a.user_id,'work_day',a.work_day,'arrival',a.arrived_at,'minutes',m,
 'status',case when m is null then 'unmarked' when m<=-10 then 'excellent' when m<0 then 'early' when m=0 then 'on_time' when m<=5 then 'warning' when a.justification_at is null then 'justify' when m>=15 and a.approved_at is null then 'pending' when m>=15 then 'approved' else 'justified' end,
 'justification',a.justification,'justification_at',a.justification_at,'approved_at',a.approved_at,
 'allowed',coalesce(m<=5 or (a.justification_at is not null and (m<15 or a.approved_at is not null)),false))
 from (select atm_entry_private.late_minutes(a.arrived_at) m) x
$$;
revoke all on function atm_entry_private.punctuality_json(atm_entry_private.arrivals) from public,anon,authenticated;
create or replace function atm_entry_private.dispatch(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 actor uuid:=auth.uid();
 prof public.atm_profiles%rowtype;
 a atm_entry_private.arrivals%rowtype;
 n atm_entry_private.notices%rowtype;
 t timestamptz:=clock_timestamp();
 d date:=(t at time zone 'America/El_Salvador')::date;
 target uuid; rid uuid; title_text text; body_text text; kind_text text; mins integer; delivery date;
 rows_json jsonb; people_json jsonb; outcome text:=''; pin_wait integer:=0; old_notice atm_entry_private.notices%rowtype; expected integer; punc jsonb; reason_text text; target_day date;
begin
 if actor is null then raise exception 'Sesión requerida' using errcode='42501'; end if;
 select * into prof from public.atm_profiles where user_id=actor and active=true;
 if not found then raise exception 'Cuenta inactiva' using errcode='42501'; end if;
 if p_action in ('admin_punctuality','admin_approve_punctuality') then
  if prof.role is distinct from 'admin' then raise exception 'Sin permiso' using errcode='42501'; end if;
  if p_action='admin_approve_punctuality' then
   target:=(p_payload->>'user_id')::uuid;target_day:=(p_payload->>'work_day')::date;
   select x.* into a from atm_entry_private.arrivals x join public.atm_profiles p on p.user_id=x.user_id
   where x.user_id=target and x.work_day=target_day and p.active and p.role='employee' and lower(btrim(p.username))='prueba' for update of x;
   if not found or a.justification_at is null or atm_entry_private.late_minutes(a.arrived_at)<15 then raise exception 'No hay solicitud de autorización válida';end if;
   update atm_entry_private.arrivals set approved_at=coalesce(approved_at,t),approved_by=coalesce(approved_by,actor)
   where user_id=target and work_day=target_day returning * into a;
   return jsonb_build_object('ok',true,'punctuality',atm_entry_private.punctuality_json(a));
  end if;
  select coalesce(jsonb_agg(q.item order by q.work_day desc),'[]'::jsonb) into rows_json
   from (select x.work_day,atm_entry_private.punctuality_json(x)||jsonb_build_object('name',p.display_name) item
   from atm_entry_private.arrivals x join public.atm_profiles p on p.user_id=x.user_id
   where p.role='employee' and lower(btrim(p.username))='prueba' and x.arrived_at is not null and atm_entry_private.late_minutes(x.arrived_at)>=6 and (x.work_day>=d-30 or (x.justification_at is not null and x.approved_at is null and atm_entry_private.late_minutes(x.arrived_at)>=15))
   order by x.work_day desc limit 200) q;
  return jsonb_build_object('rows',rows_json);
 end if;
 if p_action in ('admin_list','admin_create','admin_update','admin_delete') then
  if prof.role is distinct from 'admin' then raise exception 'Sin permiso' using errcode='42501'; end if;
  if p_action in ('admin_update','admin_delete') then
   expected:=(p_payload->>'revision')::integer;
   select * into old_notice from atm_entry_private.notices where id=(p_payload->>'id')::uuid and deleted_at is null for update;
   if not found then raise exception 'La notificación ya no está disponible' using errcode='P0002'; end if;
   if expected is distinct from old_notice.revision then raise exception 'La notificación cambió. Actualizá antes de continuar' using errcode='40001'; end if;
   if p_action='admin_delete' then
    if p_payload->>'confirm' is distinct from 'ELIMINAR' then raise exception 'Confirmación requerida'; end if;
    update atm_entry_private.notices set deleted_at=t,deleted_by=actor,revision=revision+1 where id=old_notice.id;
    return jsonb_build_object('ok',true,'id',old_notice.id);
   end if;
  end if;
  if p_action in ('admin_create','admin_update') then
   target:=(p_payload->>'recipient_id')::uuid; rid:=(p_payload->>'request_id')::uuid;
   if target is null or (p_action='admin_create' and rid is null) then raise exception 'Destinatario o solicitud inválida'; end if;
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
   if delivery<d and (p_action='admin_create' or delivery is distinct from old_notice.deliver_on) then raise exception 'La fecha de entrega no puede ser anterior a hoy'; end if;
   if p_action='admin_update' then
    -- Preserve a running task's original start when only content/duration changes.
    -- Changing kind, recipient or date creates a new obligation.
    update atm_entry_private.notices set
     recipient_id=target,title=title_text,message=body_text,kind=kind_text,minutes=mins,deliver_on=delivery,
     read_at=case when old_notice.kind is distinct from kind_text or old_notice.recipient_id is distinct from target or old_notice.deliver_on is distinct from delivery or (kind_text='info' and (old_notice.title is distinct from title_text or old_notice.message is distinct from body_text)) then null else old_notice.read_at end,
     started_at=case when old_notice.kind is distinct from kind_text or old_notice.recipient_id is distinct from target or old_notice.deliver_on is distinct from delivery then null else old_notice.started_at end,
     finished_at=case when old_notice.kind is distinct from kind_text or old_notice.recipient_id is distinct from target or old_notice.deliver_on is distinct from delivery then null else old_notice.finished_at end,
     revision=revision+1,edited_at=t,edited_by=actor
    where id=old_notice.id returning * into n;
    return jsonb_build_object('ok',true,'notice',atm_entry_private.notice_json(n,t));
   end if;
   insert into atm_entry_private.notices(request_id,author_id,recipient_id,title,message,kind,minutes,deliver_on)
    values(rid,actor,target,title_text,body_text,kind_text,mins,delivery) on conflict(request_id) do nothing;
   select * into n from atm_entry_private.notices where request_id=rid and author_id=actor and deleted_at is null;
   if not found or n.recipient_id<>target or n.title<>title_text or n.message<>body_text or n.kind<>kind_text or n.minutes is distinct from mins or n.deliver_on<>delivery then raise exception 'Solicitud duplicada o diferente'; end if;
   return jsonb_build_object('ok',true,'notice',atm_entry_private.notice_json(n,t));
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',p.user_id,'name',p.display_name,'username',p.username,'enabled',lower(btrim(p.username))='prueba') order by p.display_name),'[]'::jsonb)
   into people_json from public.atm_profiles p where p.active and p.role='employee';
  select coalesce(jsonb_agg(q.row_json order by q.created_at desc),'[]'::jsonb) into rows_json
   from (select x.created_at,atm_entry_private.notice_json(x,t)||jsonb_build_object('recipient',p.display_name,'recipient_username',p.username) row_json
   from atm_entry_private.notices x join public.atm_profiles p on p.user_id=x.recipient_id
   where x.deleted_at is null order by x.created_at desc) q;
  return jsonb_build_object('server_now',t,'people',people_json,'notices',rows_json);
 end if;
 if prof.role is distinct from 'employee' or lower(btrim(prof.username)) is distinct from 'prueba' then
  raise exception 'Piloto exclusivo de PRUEBA' using errcode='42501';
 end if;
 if p_action not in ('state','scan','pin','read','start','finish','continue','justify') then raise exception 'Acción no admitida'; end if;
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
  if p_action in ('read','start','finish','continue','justify') and a.arrived_at is null then raise exception 'Primero registrá tu entrada'; end if;
  if p_action='justify' then
   select * into a from atm_entry_private.arrivals where user_id=actor and work_day=d for update;
   if not found or atm_entry_private.late_minutes(a.arrived_at)<6 then raise exception 'No se requiere justificación'; end if;
   reason_text:=btrim(coalesce(p_payload->>'reason',''));
   if char_length(reason_text) not between 1 and 1500 then raise exception 'Escribí el motivo del retraso (máximo 1500 caracteres)'; end if;
   if a.justification_at is null then
    update atm_entry_private.arrivals set justification=reason_text,justification_at=t where user_id=actor and work_day=d returning * into a;
   end if;
  end if;
  if p_action in ('read','start','finish','continue') and not coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) then
   if p_action<>'continue' then raise exception 'Primero completá el control de puntualidad'; end if;
  end if;
  if p_action in ('read','start','finish') then
   select * into n from atm_entry_private.notices where id=(p_payload->>'id')::uuid and recipient_id=actor and deliver_on<=d and deleted_at is null for update;
   if not found then raise exception 'Notificación no disponible' using errcode='42501'; end if;
   if coalesce((p_payload->>'revision')::integer,0)<>n.revision then raise exception 'La notificación fue actualizada. Revisá el nuevo contenido' using errcode='40001'; end if;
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
 from atm_entry_private.notices x where x.recipient_id=actor and x.deliver_on<=d and x.deleted_at is null
 and ((x.kind='info' and x.read_at is null) or (x.kind='task' and x.finished_at is null and (x.started_at is null or x.started_at+make_interval(mins=>x.minutes)>t)));
 return jsonb_build_object('server_now',t,'day',d,'arrival',a.arrived_at,'failures',coalesce(a.failures,0),'outcome',outcome,'pin_wait',pin_wait,
 'punctuality',atm_entry_private.punctuality_json(a),
 'pending',rows_json,'can_continue',coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) and jsonb_array_length(rows_json)=0,
 'notice',case when n.id is null then null else atm_entry_private.notice_json(n,t) end);
end;
$$;
revoke all on function atm_entry_private.dispatch(text,jsonb) from public,anon,authenticated;
grant execute on function atm_entry_private.dispatch(text,jsonb) to authenticated;


-- RLS restriction is scoped to the single active pilot account. Existing policies
-- remain in force for everyone else. Do not load or mutate agenda data while locked.
create or replace function atm_entry_private.agenda_allowed()
returns boolean language sql stable security definer set search_path='' as $$
 select case when not exists(
  select 1 from public.atm_profiles p where p.user_id=auth.uid() and p.active and p.role='employee' and lower(btrim(p.username))='prueba'
 ) then true else exists(
  select 1 from atm_entry_private.arrivals a where a.user_id=auth.uid()
   and a.work_day=(statement_timestamp() at time zone 'America/El_Salvador')::date
   and coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false)
 ) end
$$;
revoke all on function atm_entry_private.agenda_allowed() from public,anon,authenticated;
grant execute on function atm_entry_private.agenda_allowed() to authenticated;
create policy atm_punctuality_pilot_gate on public.atm_work_items as restrictive for all to authenticated using ((select atm_entry_private.agenda_allowed())) with check ((select atm_entry_private.agenda_allowed()));
create policy atm_punctuality_pilot_gate on public.atm_notices as restrictive for all to authenticated using ((select atm_entry_private.agenda_allowed())) with check ((select atm_entry_private.agenda_allowed()));
create policy atm_punctuality_pilot_gate on public.atm_calendar_changes as restrictive for all to authenticated using ((select atm_entry_private.agenda_allowed())) with check ((select atm_entry_private.agenda_allowed()));
create policy atm_punctuality_pilot_gate on public.atm_notice_reads as restrictive for all to authenticated using ((select atm_entry_private.agenda_allowed())) with check ((select atm_entry_private.agenda_allowed()));
create or replace function atm_entry_private.attendance_report(p_from date, p_to date, p_employee uuid default null)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
 actor uuid := auth.uid();
 today_sv date := (statement_timestamp() at time zone 'America/El_Salvador')::date;
 result_rows jsonb;
begin
 if actor is null or not exists (
  select 1 from public.atm_profiles p
  where p.user_id = actor and p.active = true and p.role = 'admin'
 ) then
  raise exception 'Sin permiso para consultar asistencia.' using errcode = '42501';
 end if;
 if p_from is null or p_to is null or p_from > p_to
    or p_to > today_sv or p_to - p_from > 30 then
  raise exception 'Período inválido; máximo 31 días y no posterior a hoy.' using errcode = '22023';
 end if;
 select coalesce(jsonb_agg(jsonb_build_object(
  'user_id', a.user_id,
  'display_name', p.display_name,
  'work_day', a.work_day,
  'arrived_at', a.arrived_at,
  'method', a.method, 'punctuality', atm_entry_private.punctuality_json(a)
 ) order by a.work_day desc, a.arrived_at desc), '[]'::jsonb)
 into result_rows
 from atm_entry_private.arrivals a
 join public.atm_profiles p on p.user_id = a.user_id
 where a.work_day between p_from and p_to
   and a.arrived_at is not null
   and p.role = 'employee'
   and lower(btrim(p.username)) = 'prueba'
   and (p_employee is null or a.user_id = p_employee);
 return jsonb_build_object('rows', result_rows);
end;
$$;
revoke all on function atm_entry_private.attendance_report(date,date,uuid) from public,anon,authenticated;
grant execute on function atm_entry_private.attendance_report(date,date,uuid) to authenticated;


notify pgrst,'reload schema';
