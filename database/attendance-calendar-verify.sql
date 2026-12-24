do $verify$
declare administrator uuid; worker uuid; another_worker uuid; d date:=(clock_timestamp() at time zone 'America/El_Salvador')::date; report jsonb; s jsonb; found_row jsonb;
begin
 select p.user_id into administrator from public.atm_profiles p where p.active and p.role='admin' limit 1;
 select p.user_id into worker from public.atm_profiles p where p.active and p.role in ('employee','supervisor') order by (lower(p.username)='prueba') desc limit 1;
 select p.user_id into another_worker from public.atm_profiles p where p.active and p.role in ('employee','supervisor') and p.user_id<>worker limit 1;
 if administrator is null or worker is null then raise exception 'No active test roles';end if;
 -- All test writes below are rolled back by a controlled subtransaction.
 begin
  perform set_config('request.jwt.claim.sub',administrator::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',administrator,'role','authenticated')::text,true);
  s:=public.atm_admin_attendance_manage('calendar_save',jsonb_build_object('user_id',worker,'days',jsonb_build_array(d),'from',d,'to',d,'reason','Verification'));
  if not (s->>'ok')::boolean or not atm_entry_private.day_exempt(worker,d) then raise exception 'Calendar individual save failed';end if;
  if another_worker is not null and atm_entry_private.day_exempt(another_worker,d) then raise exception 'Individual exclusion leaked to another employee';end if;
  report:=public.atm_admin_attendance_report(d,d,worker);
  if not exists(select 1 from jsonb_array_elements(report->'rows') x where (x->>'non_working_day')::boolean) then raise exception 'Exempt day missing from report';end if;
  perform set_config('request.jwt.claim.sub',worker::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',worker,'role','authenticated')::text,true);
  s:=public.atm_entry_pilot('state','{}');
  if s->>'non_working_day' is distinct from 'true' or s->>'attendance_required' is distinct from 'false' or not atm_entry_private.agenda_allowed() then raise exception 'Employee gate not exempt';end if;
  begin
   perform public.atm_admin_attendance_manage('calendar_list',jsonb_build_object('from',d,'to',d));
   raise exception 'Employee could administer calendar';
  exception when insufficient_privilege then null;end;
  begin
   perform public.atm_admin_attendance_report(d,d,worker);
   raise exception 'Employee could read admin report';
  exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',administrator::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',administrator,'role','authenticated')::text,true);
  perform public.atm_admin_attendance_manage('calendar_remove',jsonb_build_object('user_id',worker,'days',jsonb_build_array(d),'from',d,'to',d));
  if atm_entry_private.day_exempt(worker,d) then raise exception 'Calendar removal failed';end if;
  perform public.atm_admin_attendance_manage('calendar_save',jsonb_build_object('days',jsonb_build_array(d),'from',d,'to',d,'reason','Verification'));
  if not atm_entry_private.day_exempt(worker,d) or (another_worker is not null and not atm_entry_private.day_exempt(another_worker,d)) then raise exception 'Global exclusion failed';end if;
  -- Find a past day without a real stamp solely for a rollback-only correction test.
  select dd::date into d from generate_series(d-30,d-1,interval '1 day') dd where not exists(select 1 from atm_entry_private.arrivals a where a.user_id=worker and a.work_day=dd::date) limit 1;
  if d is null then raise exception 'No safe correction test date';end if;
  s:=public.atm_admin_attendance_manage('correct',jsonb_build_object('user_id',worker,'work_day',d,'mark','entry','time','07:50','reason','Verification'));
  select x into found_row from jsonb_array_elements(s->'report'->'rows') x where x->>'work_day'=d::text;
  if found_row->>'arrived_at' is null or found_row->>'original_arrived_at' is not null or found_row->'entry_correction'->>'reason' is distinct from 'Verification' then raise exception 'Correction not isolated or missing';end if;
  s:=public.atm_admin_attendance_manage('correct',jsonb_build_object('user_id',worker,'work_day',d,'mark','exit','time','17:45','reason','Verification'));
  if not exists(select 1 from jsonb_array_elements(s->'report'->'rows') x where x->>'departed_at' is not null and x->>'original_departed_at' is null) then raise exception 'Exit correction failed';end if;
  perform public.atm_admin_attendance_manage('restore',jsonb_build_object('user_id',worker,'work_day',d,'mark','entry'));
  perform public.atm_admin_attendance_manage('restore',jsonb_build_object('user_id',worker,'work_day',d,'mark','exit'));
  if exists(select 1 from atm_entry_private.attendance_corrections c where c.user_id=worker and c.work_day=d) then raise exception 'Restore failed';end if;
  if has_table_privilege('authenticated','atm_entry_private.non_working_days','INSERT') or has_table_privilege('authenticated','atm_entry_private.attendance_corrections','UPDATE') then raise exception 'Unauthorized direct table grants';end if;
  raise exception using errcode='ZX001',message='Rollback successful tests';
 exception when sqlstate 'ZX001' then null;
 end;
end;
$verify$;
