-- ATM Manager: read-only attendance report for the existing isolated pilot.
-- No table, row, policy, or existing function is modified.
begin;
create function atm_entry_private.attendance_report(p_from date, p_to date, p_employee uuid default null)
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
  'method', a.method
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

create function public.atm_admin_attendance_report(p_from date, p_to date, p_employee uuid default null)
returns jsonb language sql stable security invoker set search_path = ''
as $$
 select atm_entry_private.attendance_report(p_from,p_to,p_employee);
$$;
revoke all on function public.atm_admin_attendance_report(date,date,uuid) from public,anon,authenticated;
grant execute on function public.atm_admin_attendance_report(date,date,uuid) to authenticated;
commit;
