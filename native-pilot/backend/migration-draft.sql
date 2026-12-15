-- PROVISIONING DRAFT ONLY. Do not apply until Firebase credentials and APK are ready.
begin;
create table atm_ring_private.native_pair_codes(
 id uuid primary key default gen_random_uuid(),
 pilot_id uuid not null references atm_ring_private.pilot(user_id) on delete cascade,
 code_hash bytea not null unique,
 expires_at timestamptz not null,
 consumed_at timestamptz
);
create table atm_ring_private.native_devices(
 id uuid primary key default gen_random_uuid(),
 pilot_id uuid not null references atm_ring_private.pilot(user_id) on delete cascade,
 key_hash bytea not null unique,
 fcm_token text not null check(length(fcm_token) between 20 and 4096),
 paired_at timestamptz not null default clock_timestamp(),
 last_seen timestamptz not null default clock_timestamp(),
 revoked_at timestamptz
);
create unique index atm_native_single_device on atm_ring_private.native_devices(pilot_id) where revoked_at is null;
alter table atm_ring_private.native_pair_codes enable row level security;
alter table atm_ring_private.native_devices enable row level security;
revoke all on atm_ring_private.native_pair_codes,atm_ring_private.native_devices from public,anon,authenticated;
grant select,insert,update,delete on atm_ring_private.native_pair_codes,atm_ring_private.native_devices to service_role;
alter table atm_ring_private.calls add column received_transport text check(received_transport in ('native','web')), add column native_sound_started boolean;

create function public.atm_native_admin_pair(p_actor uuid)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare v_pilot uuid; code uuid:=gen_random_uuid(); exp timestamptz:=clock_timestamp()+interval '5 minutes';
begin
 if not exists(select 1 from public.atm_profiles where user_id=p_actor and active and role='admin') then raise exception 'Solo administrador' using errcode='42501'; end if;
 select p.user_id into v_pilot from atm_ring_private.pilot x join public.atm_profiles p on p.user_id=x.user_id where p.active and p.role='employee' and lower(btrim(p.username))='prueba';
 if v_pilot is null then raise exception 'PRUEBA no disponible' using errcode='42501'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_pilot::text,918));
 delete from atm_ring_private.native_pair_codes where pilot_id=v_pilot;
 insert into atm_ring_private.native_pair_codes(pilot_id,code_hash,expires_at) values(v_pilot,extensions.digest(code::text,'sha256'),exp);
 return jsonb_build_object('ok',true,'code',code,'expires_at',exp);
end$$;
revoke all on function public.atm_native_admin_pair(uuid) from public,anon,authenticated;
grant execute on function public.atm_native_admin_pair(uuid) to service_role;

create function public.atm_native_pair(p_code uuid,p_fcm_token text)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare v_pair atm_ring_private.native_pair_codes%rowtype; v_key uuid:=gen_random_uuid(); v_device uuid; v_pilot uuid;
begin
 if p_code is null or p_fcm_token is null or length(p_fcm_token) not between 20 and 4096 then return jsonb_build_object('ok',false); end if;
 select pilot_id into v_pilot from atm_ring_private.native_pair_codes where code_hash=extensions.digest(p_code::text,'sha256');
 if v_pilot is null then return jsonb_build_object('ok',false); end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_pilot::text,918));
 update atm_ring_private.native_pair_codes c set consumed_at=clock_timestamp()
 where c.code_hash=extensions.digest(p_code::text,'sha256') and c.consumed_at is null and c.expires_at>clock_timestamp()
 and exists(select 1 from atm_ring_private.pilot x join public.atm_profiles p on p.user_id=x.user_id where x.user_id=c.pilot_id and p.active and p.role='employee' and lower(btrim(p.username))='prueba')
 returning * into v_pair;
 if v_pair.id is null then return jsonb_build_object('ok',false); end if;
 update atm_ring_private.native_devices set revoked_at=clock_timestamp() where pilot_id=v_pair.pilot_id and revoked_at is null;
 insert into atm_ring_private.native_devices(pilot_id,key_hash,fcm_token) values(v_pair.pilot_id,extensions.digest(v_key::text,'sha256'),p_fcm_token) returning id into v_device;
 return jsonb_build_object('ok',true,'device_id',v_device,'device_key',v_key);
end$$;
revoke all on function public.atm_native_pair(uuid,text) from public,anon,authenticated;
grant execute on function public.atm_native_pair(uuid,text) to service_role;

create function public.atm_native_device_action(p_device uuid,p_key uuid,p_action text,p_payload jsonb default '{}'::jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare v_device atm_ring_private.native_devices%rowtype; v_ring uuid; v_attempt integer; v_sound boolean; v_active boolean; v_fcm text;
begin
 select d.* into v_device from atm_ring_private.native_devices d join atm_ring_private.pilot x on x.user_id=d.pilot_id join public.atm_profiles p on p.user_id=x.user_id
 where d.id=p_device and d.key_hash=extensions.digest(p_key::text,'sha256') and d.revoked_at is null and p.active and p.role='employee' and lower(btrim(p.username))='prueba';
 if v_device.id is null then return jsonb_build_object('ok',false,'active',false); end if;
 if p_action='refresh_token' then
  v_fcm:=p_payload->>'fcm_token';
  if v_fcm is null or length(v_fcm) not between 20 and 4096 then return jsonb_build_object('ok',false); end if;
  update atm_ring_private.native_devices set fcm_token=v_fcm,last_seen=clock_timestamp() where id=v_device.id and revoked_at is null;
  return jsonb_build_object('ok',found);
 end if;
 if p_action not in ('state','receipt') then return jsonb_build_object('ok',false,'active',false); end if;
 v_ring:=(p_payload->>'id')::uuid;
 select exists(select 1 from atm_ring_private.calls where id=v_ring and recipient_id=v_device.pilot_id and status='active' and expires_at>clock_timestamp()) into v_active;
 if p_action='receipt' then
  v_attempt:=(p_payload->>'attempt')::integer;v_sound:=coalesce((p_payload->>'sound_started')::boolean,false);
  if v_attempt is null or v_attempt<1 then return jsonb_build_object('ok',false,'active',v_active); end if;
  update atm_ring_private.calls set received_attempt=v_attempt,received_at=clock_timestamp(),received_context='background',received_transport='native',native_sound_started=v_sound
   where id=v_ring and recipient_id=v_device.pilot_id and attempts>=v_attempt and received_attempt<=v_attempt
   and exists(select 1 from atm_ring_private.native_devices where id=v_device.id and revoked_at is null);
  return jsonb_build_object('ok',found,'active',v_active);
 end if;
 return jsonb_build_object('ok',true,'active',v_active);
end$$;
revoke all on function public.atm_native_device_action(uuid,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.atm_native_device_action(uuid,uuid,text,jsonb) to service_role;

create function public.atm_native_target(p_ring uuid,p_worker uuid,p_lease uuid)
returns jsonb language sql security invoker set search_path='' as $$
 select jsonb_build_object('device_id',d.id,'fcm_token',d.fcm_token)
 from atm_ring_private.calls c join atm_ring_private.native_devices d on d.pilot_id=c.recipient_id
 join atm_ring_private.pilot x on x.user_id=c.recipient_id join public.atm_profiles p on p.user_id=x.user_id
 where c.id=p_ring and c.worker_token=p_worker and c.lease=p_lease and c.status='active' and c.expires_at>clock_timestamp() and d.revoked_at is null and p.active and p.role='employee' and lower(btrim(p.username))='prueba'
 limit 1
$$;
revoke all on function public.atm_native_target(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.atm_native_target(uuid,uuid,uuid) to service_role;
commit;
