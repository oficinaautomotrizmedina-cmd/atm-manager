CREATE OR REPLACE FUNCTION public.atm_set_task_deadline(p_work_id uuid, p_due_at timestamp with time zone, p_expected_due_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.atm_work_items%rowtype; t timestamptz;
begin
 if auth.uid() is null or not public.atm_is_admin() then
   raise exception 'Sin permiso' using errcode='42501';
 end if;
 select * into w from public.atm_work_items where id=p_work_id for update;
 if not found or w.assigned_to is null then raise exception 'Tarea no disponible'; end if;
 t:=clock_timestamp();
 if w.atm_due_at is distinct from p_expected_due_at then
   raise exception 'El plazo cambió. Actualizá la tarea.' using errcode='40001';
 end if;
 if p_due_at is null or not isfinite(p_due_at) then
   raise exception 'Seleccioná una fecha y hora válidas';
 end if;
 -- Explicit admin change starts a newly configured interval. A reduction is not a token grant.
 update public.atm_work_items set atm_due_at=p_due_at,
  atm_window_started_at=least(t,p_due_at-interval '1 second'),
  atm_paused_at=case when w.atm_paused_at is not null and p_due_at>t then t else null end,
  atm_tokens_remaining=case when w.atm_due_at is null then 2
    when p_due_at>(case when w.atm_paused_at is not null then w.atm_due_at+(t-w.atm_paused_at) else w.atm_due_at end) then 2
    else coalesce(w.atm_tokens_remaining,2) end
 where id=w.id returning * into w;
 return jsonb_build_object('id',w.id,'due_at',w.atm_due_at,'started_at',w.atm_window_started_at,'tokens',w.atm_tokens_remaining,'paused_at',w.atm_paused_at,'server_now',t);

end; $function$;

CREATE OR REPLACE FUNCTION public.atm_task_transition(p_work_id uuid, p_expected_due_at timestamp with time zone, p_expected_finished_at timestamp with time zone, p_action text, p_correction boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.atm_work_items%rowtype; actor uuid:=auth.uid(); t timestamptz; admin boolean; event_id uuid; actor_name text; admin_id uuid; notice_ids jsonb:='[]'::jsonb;
begin
 if actor is null or p_action is null or p_action not in ('finish','reactivate','cancel_deadline','pause','resume') then
  raise exception 'Sin permiso' using errcode='42501';
 end if;
 admin:=public.atm_is_admin();
 if p_action in ('cancel_deadline','pause','resume') then
  if not admin then raise exception 'Sin permiso' using errcode='42501'; end if;
 elsif not exists(select 1 from public.atm_profiles where user_id=actor and active and role in ('employee','supervisor')) then
  raise exception 'Sin permiso' using errcode='42501';
 end if;
 select * into w from public.atm_work_items where id=p_work_id and (p_action in ('cancel_deadline','pause','resume') or assigned_to=actor) for update;
 if not found then raise exception 'Tarea no disponible' using errcode='42501'; end if;
 if w.atm_due_at is distinct from p_expected_due_at or w.atm_finished_at is distinct from p_expected_finished_at then
  raise exception 'La tarea cambió. Actualizá el calendario.' using errcode='40001';
 end if;
 t:=clock_timestamp();
 if p_action='finish' then
  if w.atm_is_general or p_correction is null or w.atm_finished_at is not null or (w.atm_paused_at is null and w.atm_due_at is not null and w.atm_due_at<=t)
   or w.work_day<>(t at time zone 'America/El_Salvador')::date then
   raise exception 'La tarea no está disponible para finalizar.' using errcode='40001';
  end if;
  update public.atm_work_items set atm_finished_at=t,atm_finished_by=actor,
   atm_finish_correction=p_correction,atm_tokens_remaining=coalesce(w.atm_tokens_remaining,2),
   atm_due_at=case when w.atm_paused_at is not null then w.atm_due_at+(t-w.atm_paused_at) else w.atm_due_at end,
   atm_window_started_at=case when w.atm_paused_at is not null then w.atm_window_started_at+(t-w.atm_paused_at) else w.atm_window_started_at end,
   atm_paused_at=null
   where id=w.id returning * into w;
  select coalesce(nullif(display_name,''),username,'Técnico') into actor_name from public.atm_profiles where user_id=actor;
  for admin_id in select user_id from public.atm_profiles where role='admin' and active loop
   insert into public.atm_calendar_changes(work_item_id,recipient_id,work_day,vehicle,detail,change_type,atm_finish_actor)
    values(w.id,admin_id,w.work_day,w.vehicle,coalesce(actor_name,'Técnico')||' · '||case when p_correction then 'Finalizada con corrección automática' else 'Finalizada sin corrección automática' end,'finished',actor)
    returning id into event_id;
   notice_ids:=notice_ids||jsonb_build_array(event_id);
  end loop;
 elsif p_action='reactivate' then
  if p_correction is not null or (w.atm_finished_at is null and (w.atm_paused_at is not null or w.atm_due_at is null or w.atm_due_at>t))
   or coalesce(w.atm_tokens_remaining,0)<1 then
   raise exception 'No se puede reactivar esta tarea. Actualizá el calendario.' using errcode='40001';
  end if;
  update public.atm_work_items set atm_due_at=t+interval '4 hours',atm_window_started_at=t,
   atm_tokens_remaining=w.atm_tokens_remaining-1,atm_finished_at=null,atm_finish_correction=null,atm_finished_by=null,atm_paused_at=null
   where id=w.id returning * into w;
 elsif p_action='pause' then
  if p_correction is not null or w.assigned_to is null or w.atm_finished_at is not null or w.atm_due_at is null or w.atm_due_at<=t or w.atm_paused_at is not null then
   raise exception 'No se puede pausar este plazo.' using errcode='40001';
  end if;
  update public.atm_work_items set atm_paused_at=t where id=w.id returning * into w;
 elsif p_action='resume' then
  if p_correction is not null or w.assigned_to is null or w.atm_finished_at is not null or w.atm_paused_at is null then
   raise exception 'No hay un plazo pausado.' using errcode='40001';
  end if;
  update public.atm_work_items set atm_due_at=w.atm_due_at+(t-w.atm_paused_at),
   atm_window_started_at=w.atm_window_started_at+(t-w.atm_paused_at),atm_paused_at=null
   where id=w.id returning * into w;
 else
  if p_correction is not null or w.atm_due_at is null then
   raise exception 'No hay plazo para cancelar.' using errcode='40001';
  end if;
  update public.atm_work_items set atm_due_at=null,atm_window_started_at=null,atm_paused_at=null,
   atm_tokens_remaining=case when w.atm_finished_at is not null then w.atm_tokens_remaining else null end
   where id=w.id returning * into w;
 end if;
 return jsonb_build_object('id',w.id,'due_at',w.atm_due_at,'started_at',w.atm_window_started_at,
  'tokens',w.atm_tokens_remaining,'finished_at',w.atm_finished_at,'correction',w.atm_finish_correction,'paused_at',w.atm_paused_at,'notice_ids',notice_ids,'server_now',t);
end; $function$;

-- Original constraint: CHECK ((((atm_due_at IS NULL) AND (atm_window_started_at IS NULL) AND ((atm_tokens_remaining IS NULL) OR ((atm_finished_at IS NOT NULL) AND ((atm_tokens_remaining >= 0) AND (atm_tokens_remaining <= 2))))) OR ((atm_due_at IS NOT NULL) AND (atm_window_started_at IS NOT NULL) AND (atm_due_at > atm_window_started_at) AND (atm_tokens_remaining IS NOT NULL) AND ((atm_tokens_remaining >= 0) AND (atm_tokens_remaining <= 2)))))