-- ATM Manager: calendar exceptions and attendance-report corrections.
-- Real clock events remain immutable. All administrative writes verify the active admin.
create table atm_entry_private.non_working_days (
 work_day date not null,
 user_id uuid references auth.users(id) on delete cascade,
 reason text not null check(char_length(reason) between 1 and 200),
 updated_by uuid not null,
 updated_at timestamptz not null default clock_timestamp(),
 unique nulls not distinct(work_day,user_id)
);
create table atm_entry_private.attendance_corrections (
 user_id uuid not null references auth.users(id) on delete cascade,
 work_day date not null,
 mark text not null check(mark in ('entry','exit')),
 corrected_at timestamptz not null,
 reason text not null check(char_length(reason) between 1 and 300),
 updated_by uuid not null,
 updated_at timestamptz not null default clock_timestamp(),
 primary key(user_id,work_day,mark),
 check((corrected_at at time zone 'America/El_Salvador')::date=work_day)
);
create index attendance_corrections_day_idx on atm_entry_private.attendance_corrections(work_day);
alter table atm_entry_private.non_working_days enable row level security;
alter table atm_entry_private.attendance_corrections enable row level security;
revoke all on atm_entry_private.non_working_days,atm_entry_private.attendance_corrections from public,anon,authenticated;

create function atm_entry_private.day_exempt(p_actor uuid,p_day date)
returns boolean language sql stable set search_path='' as $$
 select exists(select 1 from atm_entry_private.non_working_days x where x.work_day=p_day and (x.user_id is null or x.user_id=p_actor))
$$;
revoke all on function atm_entry_private.day_exempt(uuid,date) from public,anon,authenticated;

create function atm_entry_private.manage_attendance(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 actor uuid:=auth.uid(); today date:=(clock_timestamp() at time zone 'America/El_Salvador')::date;
 cutoff date:=(today-interval '6 months')::date; target uuid; d date; lo date; hi date;
 reason_text text; dates date[]; mark_type text; mark_time timestamptz; entry_at timestamptz; exit_at timestamptz;
 result jsonb;
begin
 if actor is null or not exists(select 1 from public.atm_profiles p where p.user_id=actor and p.active and p.role='admin') then
  raise exception 'Sin permiso para administrar asistencia' using errcode='42501';
 end if;
 target:=nullif(p_payload->>'user_id','')::uuid;
 if target is not null and not exists(select 1 from public.atm_profiles p where p.user_id=target and p.active and p.role in ('employee','supervisor')) then
  raise exception 'Empleado no disponible' using errcode='22023';
 end if;
 if p_action='calendar_list' then
  lo:=(p_payload->>'from')::date; hi:=(p_payload->>'to')::date;
  if lo is null or hi is null or hi<lo or hi-lo>30 then raise exception 'Seleccioná un mes válido'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('work_day',x.work_day,'user_id',x.user_id,'reason',x.reason) order by x.work_day,x.user_id),'[]'::jsonb)
  into result from atm_entry_private.non_working_days x where x.work_day between lo and hi and (x.user_id is null or x.user_id=target);
  return jsonb_build_object('ok',true,'rows',result);
 elsif p_action in ('calendar_save','calendar_remove') then
  if jsonb_typeof(p_payload->'days') is distinct from 'array' then raise exception 'Seleccioná fechas válidas';end if;
  if jsonb_array_length(p_payload->'days') not between 1 and 31 then raise exception 'Seleccioná entre 1 y 31 días';end if;
  select array_agg(distinct v::date) into dates from jsonb_array_elements_text(p_payload->'days') v;
  if exists(select 1 from unnest(dates) x where x is null or x<cutoff or x>today+730) then raise exception 'Fecha fuera del período permitido';end if;
  if p_action='calendar_save' then
   reason_text:=coalesce(nullif(btrim(p_payload->>'reason'),''),'Día no laborable');
   if char_length(reason_text)>200 then raise exception 'Motivo demasiado largo';end if;
   insert into atm_entry_private.non_working_days(work_day,user_id,reason,updated_by)
    select x,target,reason_text,actor from unnest(dates) x
    on conflict(work_day,user_id) do update set reason=excluded.reason,updated_by=actor,updated_at=clock_timestamp();
  else
   delete from atm_entry_private.non_working_days x where x.work_day=any(dates) and x.user_id is not distinct from target;
  end if;
  return atm_entry_private.manage_attendance('calendar_list',p_payload);
 elsif p_action in ('correct','restore') then
  d:=(p_payload->>'work_day')::date; mark_type:=p_payload->>'mark';
  if target is null or d is null or d<cutoff or d>today or mark_type is null or mark_type not in ('entry','exit') then raise exception 'Empleado, fecha o marcación inválida';end if;
  perform pg_advisory_xact_lock(hashtextextended(target::text||':'||d::text,0));
  if p_action='restore' then
   select a.arrived_at,a.departed_at into entry_at,exit_at from atm_entry_private.arrivals a where a.user_id=target and a.work_day=d;
   if mark_type='entry' then exit_at:=coalesce((select c.corrected_at from atm_entry_private.attendance_corrections c where c.user_id=target and c.work_day=d and c.mark='exit'),exit_at);
   else entry_at:=coalesce((select c.corrected_at from atm_entry_private.attendance_corrections c where c.user_id=target and c.work_day=d and c.mark='entry'),entry_at);end if;
   if entry_at is not null and exit_at is not null and exit_at<entry_at then raise exception 'Restaurá primero la otra marcación para conservar el orden de las horas';end if;
   delete from atm_entry_private.attendance_corrections c where c.user_id=target and c.work_day=d and c.mark=mark_type;
   return jsonb_build_object('ok',true,'report',atm_entry_private.attendance_report(d,d,target));
  end if;
  reason_text:=btrim(coalesce(p_payload->>'reason',''));
  if char_length(reason_text) not between 1 and 300 then raise exception 'Escribí el motivo de la corrección';end if;
  if coalesce(p_payload->>'time','') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then raise exception 'Hora inválida';end if;
  mark_time:=(d+(p_payload->>'time')::time) at time zone 'America/El_Salvador';
  if mark_time>clock_timestamp() then raise exception 'No se puede registrar una hora futura';end if;
  select a.arrived_at,a.departed_at into entry_at,exit_at from atm_entry_private.arrivals a where a.user_id=target and a.work_day=d;
  entry_at:=coalesce((select c.corrected_at from atm_entry_private.attendance_corrections c where c.user_id=target and c.work_day=d and c.mark='entry'),entry_at);
  exit_at:=coalesce((select c.corrected_at from atm_entry_private.attendance_corrections c where c.user_id=target and c.work_day=d and c.mark='exit'),exit_at);
  if (mark_type='entry' and exit_at is not null and mark_time>exit_at) or (mark_type='exit' and entry_at is not null and mark_time<entry_at) then
   raise exception 'La salida no puede ser anterior a la entrada';
  end if;
  insert into atm_entry_private.attendance_corrections(user_id,work_day,mark,corrected_at,reason,updated_by)
   values(target,d,mark_type,mark_time,reason_text,actor)
   on conflict(user_id,work_day,mark) do update set corrected_at=excluded.corrected_at,reason=excluded.reason,updated_by=actor,updated_at=clock_timestamp();
  return jsonb_build_object('ok',true,'report',atm_entry_private.attendance_report(d,d,target));
 end if;
 raise exception 'Acción no admitida' using errcode='22023';
end;
$$;
revoke all on function atm_entry_private.manage_attendance(text,jsonb) from public,anon,authenticated;
grant execute on function atm_entry_private.manage_attendance(text,jsonb) to authenticated;
create function public.atm_admin_attendance_manage(p_action text,p_payload jsonb)
returns jsonb language sql security invoker set search_path='' as $$
 select atm_entry_private.manage_attendance(p_action,coalesce(p_payload,'{}'::jsonb))
$$;
revoke all on function public.atm_admin_attendance_manage(text,jsonb) from public,anon,authenticated;
grant execute on function public.atm_admin_attendance_manage(text,jsonb) to authenticated;

create or replace function atm_entry_private.attendance_report(p_from date,p_to date,p_employee uuid default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare actor uuid:=auth.uid(); today_sv date:=(statement_timestamp() at time zone 'America/El_Salvador')::date; result_rows jsonb;
begin
 if actor is null or not exists(select 1 from public.atm_profiles p where p.user_id=actor and p.active and p.role='admin') then
  raise exception 'Sin permiso para consultar asistencia.' using errcode='42501';
 end if;
 if p_from is null or p_to is null or p_from>p_to or p_to>today_sv or p_to-p_from>30 then
  raise exception 'Período inválido; máximo 31 días y no posterior a hoy.' using errcode='22023';
 end if;
 with people as (
  select p.user_id,p.display_name from public.atm_profiles p where p.role in ('employee','supervisor') and (p_employee is null or p.user_id=p_employee)
 ), keys as (
  select a.user_id,a.work_day from atm_entry_private.arrivals a join people p using(user_id) where a.work_day between p_from and p_to and (a.arrived_at is not null or a.departed_at is not null)
  union select c.user_id,c.work_day from atm_entry_private.attendance_corrections c join people p using(user_id) where c.work_day between p_from and p_to
  union select p.user_id,x.work_day from atm_entry_private.non_working_days x join people p on x.user_id is null or x.user_id=p.user_id where x.work_day between p_from and p_to
 )
 select coalesce(jsonb_agg(jsonb_build_object(
  'user_id',k.user_id,'display_name',p.display_name,'work_day',k.work_day,
  'arrived_at',coalesce(ce.corrected_at,a.arrived_at),'departed_at',coalesce(cx.corrected_at,a.departed_at),
  'original_arrived_at',a.arrived_at,'original_departed_at',a.departed_at,
  'entry_correction',case when ce.mark is not null then jsonb_build_object('reason',ce.reason,'updated_at',ce.updated_at) end,
  'exit_correction',case when cx.mark is not null then jsonb_build_object('reason',cx.reason,'updated_at',cx.updated_at) end,
  'method',a.method,'departure_method',a.departure_method,
  'punctuality',case when ce.mark is null and a.user_id is not null then atm_entry_private.punctuality_json(a) end,
  'non_working_day',coalesce(s.work_day,g.work_day) is not null,'non_working_reason',coalesce(s.reason,g.reason)
 ) order by k.work_day desc,k.user_id),'[]'::jsonb) into result_rows
 from keys k join people p using(user_id)
 left join atm_entry_private.arrivals a using(user_id,work_day)
 left join atm_entry_private.attendance_corrections ce on ce.user_id=k.user_id and ce.work_day=k.work_day and ce.mark='entry'
 left join atm_entry_private.attendance_corrections cx on cx.user_id=k.user_id and cx.work_day=k.work_day and cx.mark='exit'
 left join atm_entry_private.non_working_days s on s.work_day=k.work_day and s.user_id=k.user_id
 left join atm_entry_private.non_working_days g on g.work_day=k.work_day and g.user_id is null;
 return jsonb_build_object('rows',result_rows);
end;
$$;

-- The server-side agenda gate must honor the same calendar.
create or replace function atm_entry_private.agenda_allowed()
returns boolean language sql stable security definer set search_path='' as $$
 select case when not atm_entry_private.attendance_required(auth.uid(),(statement_timestamp() at time zone 'America/El_Salvador')::date)
 or atm_entry_private.day_exempt(auth.uid(),(statement_timestamp() at time zone 'America/El_Salvador')::date) then true else exists(
  select 1 from atm_entry_private.arrivals a where a.user_id=auth.uid()
   and a.work_day=(statement_timestamp() at time zone 'America/El_Salvador')::date
   and coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false)
 ) end
$$;
do $patch$
declare def text:=pg_get_functiondef('atm_entry_private.dispatch(text,jsonb)'::regprocedure);
begin
 if (length(def)-length(replace(def,$old$if not found or a.justification_at is null or atm_entry_private.late_minutes(a.arrived_at)<15 then$old$,'')))/length($old$if not found or a.justification_at is null or atm_entry_private.late_minutes(a.arrived_at)<15 then$old$)<>1 then raise exception 'Unexpected existing function: patch 1';end if;
 def:=replace(def,$old$if not found or a.justification_at is null or atm_entry_private.late_minutes(a.arrived_at)<15 then$old$,$new$if not found or atm_entry_private.day_exempt(target,target_day) or a.justification_at is null or atm_entry_private.late_minutes(a.arrived_at)<15 then$new$);
 if (length(def)-length(replace(def,$old$punc jsonb; reason_text text; target_day date;$old$,'')))/length($old$punc jsonb; reason_text text; target_day date;$old$)<>1 then raise exception 'Unexpected existing function: patch 2';end if;
 def:=replace(def,$old$punc jsonb; reason_text text; target_day date;$old$,$new$punc jsonb; reason_text text; target_day date; holiday boolean:=false;$new$);
 if (length(def)-length(replace(def,$old$if not atm_entry_private.attendance_required(actor,d) then$old$,'')))/length($old$if not atm_entry_private.attendance_required(actor,d) then$old$)<>1 then raise exception 'Unexpected existing function: patch 3';end if;
 def:=replace(def,$old$if not atm_entry_private.attendance_required(actor,d) then$old$,$new$holiday:=atm_entry_private.day_exempt(actor,d);
 if not holiday and not atm_entry_private.attendance_required(actor,d) then$new$);
 if (length(def)-length(replace(def,$old$and a.arrived_at is null then raise exception 'Primero registrá tu entrada'$old$,'')))/length($old$and a.arrived_at is null then raise exception 'Primero registrá tu entrada'$old$)<>1 then raise exception 'Unexpected existing function: patch 4';end if;
 def:=replace(def,$old$and a.arrived_at is null then raise exception 'Primero registrá tu entrada'$old$,$new$and a.arrived_at is null and not holiday then raise exception 'Primero registrá tu entrada'$new$);
 if (length(def)-length(replace(def,$old$or not coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) then raise exception 'Primero completá tu registro de entrada'$old$,'')))/length($old$or not coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) then raise exception 'Primero completá tu registro de entrada'$old$)<>1 then raise exception 'Unexpected existing function: patch 5';end if;
 def:=replace(def,$old$or not coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) then raise exception 'Primero completá tu registro de entrada'$old$,$new$or (not holiday and not coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false)) then raise exception 'Primero completá tu registro de entrada'$new$);
 if (length(def)-length(replace(def,$old$if p_action='justify' then$old$,'')))/length($old$if p_action='justify' then$old$)<>1 then raise exception 'Unexpected existing function: patch 6';end if;
 def:=replace(def,$old$if p_action='justify' then$old$,$new$if p_action='justify' then
   if holiday then raise exception 'No se requiere justificación en un día no laborable';end if;$new$);
 if (length(def)-length(replace(def,$old$and not coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) then$old$,'')))/length($old$and not coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) then$old$)<>1 then raise exception 'Unexpected existing function: patch 7';end if;
 def:=replace(def,$old$and not coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) then$old$,$new$and not holiday and not coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) then$new$);
 if (length(def)-length(replace(def,$old$where p.role in ('employee','supervisor') and x.arrived_at is not null and atm_entry_private.late_minutes(x.arrived_at)>=6$old$,'')))/length($old$where p.role in ('employee','supervisor') and x.arrived_at is not null and atm_entry_private.late_minutes(x.arrived_at)>=6$old$)<>1 then raise exception 'Unexpected existing function: patch 8';end if;
 def:=replace(def,$old$where p.role in ('employee','supervisor') and x.arrived_at is not null and atm_entry_private.late_minutes(x.arrived_at)>=6$old$,$new$where p.role in ('employee','supervisor') and not atm_entry_private.day_exempt(x.user_id,x.work_day) and x.arrived_at is not null and atm_entry_private.late_minutes(x.arrived_at)>=6$new$);
 if (length(def)-length(replace(def,$old$'attendance_required',true,'departure',a.departed_at$old$,'')))/length($old$'attendance_required',true,'departure',a.departed_at$old$)<>1 then raise exception 'Unexpected existing function: patch 9';end if;
 def:=replace(def,$old$'attendance_required',true,'departure',a.departed_at$old$,$new$'attendance_required',not holiday,'non_working_day',holiday,'departure',a.departed_at$new$);
 if (length(def)-length(replace(def,$old$and (atm_entry_private.punctuality_json(a)->>'allowed')::boolean and atm_entry_private.exit_time_allowed(t)$old$,'')))/length($old$and (atm_entry_private.punctuality_json(a)->>'allowed')::boolean and atm_entry_private.exit_time_allowed(t)$old$)<>1 then raise exception 'Unexpected existing function: patch 10';end if;
 def:=replace(def,$old$and (atm_entry_private.punctuality_json(a)->>'allowed')::boolean and atm_entry_private.exit_time_allowed(t)$old$,$new$and (holiday or (atm_entry_private.punctuality_json(a)->>'allowed')::boolean) and atm_entry_private.exit_time_allowed(t)$new$);
 if (length(def)-length(replace(def,$old$'punctuality',atm_entry_private.punctuality_json(a),$old$,'')))/length($old$'punctuality',atm_entry_private.punctuality_json(a),$old$)<>1 then raise exception 'Unexpected existing function: patch 11';end if;
 def:=replace(def,$old$'punctuality',atm_entry_private.punctuality_json(a),$old$,$new$'punctuality',case when holiday then jsonb_build_object('user_id',actor,'work_day',d,'arrival',a.arrived_at,'status','non_working','allowed',true) else atm_entry_private.punctuality_json(a) end,$new$);
 if (length(def)-length(replace(def,$old$'can_continue',coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) and$old$,'')))/length($old$'can_continue',coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) and$old$)<>1 then raise exception 'Unexpected existing function: patch 12';end if;
 def:=replace(def,$old$'can_continue',coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false) and$old$,$new$'can_continue',(holiday or coalesce((atm_entry_private.punctuality_json(a)->>'allowed')::boolean,false)) and$new$);
 execute def;
end;
$patch$;
do $patch$
declare def text:=pg_get_functiondef('atm_maintenance_private.run_retention()'::regprocedure);
begin
 if (length(def)-length(replace(def,$old$get diagnostics v_n=row_count;v_result:=v_result||jsonb_build_object('attendance',v_n);$old$,'')))/length($old$get diagnostics v_n=row_count;v_result:=v_result||jsonb_build_object('attendance',v_n);$old$)<>1 then raise exception 'Unexpected existing function: patch 1';end if;
 def:=replace(def,$old$get diagnostics v_n=row_count;v_result:=v_result||jsonb_build_object('attendance',v_n);$old$,$new$get diagnostics v_n=row_count;v_result:=v_result||jsonb_build_object('attendance',v_n);
 delete from atm_entry_private.attendance_corrections where work_day<v_six_months;
 get diagnostics v_n=row_count;v_result:=v_result||jsonb_build_object('attendance_corrections',v_n);
 delete from atm_entry_private.non_working_days where work_day<v_six_months;
 get diagnostics v_n=row_count;v_result:=v_result||jsonb_build_object('non_working_days',v_n);$new$);
 execute def;
end;
$patch$;

notify pgrst,'reload schema';
