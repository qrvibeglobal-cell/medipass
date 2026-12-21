-- ============================================================================
-- VUKA PASSENGER EXPERIENCE MIGRATION
-- Run AFTER VUKA_SUPABASE_SETUP.sql and ENTRY_FLOW_MIGRATION.sql.
-- Adds passenger emergency WhatsApp contact and exact route coordinates.
-- No localStorage data is introduced. All passenger records remain in Supabase.
-- ============================================================================

begin;

alter table public.vuka_profiles
  add column if not exists emergency_whatsapp text;

alter table public.vuka_rides
  add column if not exists pickup_lat numeric(10,7),
  add column if not exists pickup_lon numeric(10,7),
  add column if not exists destination_lat numeric(10,7),
  add column if not exists destination_lon numeric(10,7);

create or replace function public.vuka_update_passenger_emergency_contact(
  p_emergency_whatsapp text
)
returns void
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_phone text;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  v_phone := regexp_replace(coalesce(p_emergency_whatsapp, ''), '[^0-9]', '', 'g');
  if length(v_phone) < 8 or length(v_phone) > 15 then
    raise exception 'Enter a valid international WhatsApp number';
  end if;

  update public.vuka_profiles
  set emergency_whatsapp = '+' || v_phone
  where user_id = v_uid
    and role = 'passenger';

  if not found then
    raise exception 'Passenger profile not found';
  end if;
end;
$$;

-- Coordinate-aware overload. Keep the earlier 5-argument RPC intact for compatibility.
create or replace function public.vuka_start_passenger_ride(
  p_driver_id text,
  p_pickup_name text,
  p_destination_name text,
  p_distance_km numeric,
  p_fare_kes numeric,
  p_pickup_lat numeric,
  p_pickup_lon numeric,
  p_destination_lat numeric,
  p_destination_lon numeric
)
returns uuid
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_ride_id uuid;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.vuka_driver_profiles
    where driver_id = p_driver_id
      and verification_status = 'active'
  ) then
    raise exception 'Driver is not active and verified';
  end if;

  if p_fare_kes <= 0 or p_distance_km < 0 then
    raise exception 'Invalid fare or distance';
  end if;

  if p_pickup_lat not between -90 and 90
     or p_destination_lat not between -90 and 90
     or p_pickup_lon not between -180 and 180
     or p_destination_lon not between -180 and 180 then
    raise exception 'Invalid route coordinates';
  end if;

  insert into public.vuka_rides (
    driver_id, passenger_user_id, pickup_name, destination_name,
    pickup_lat, pickup_lon, destination_lat, destination_lon,
    distance_km, fare_kes, status
  ) values (
    p_driver_id, v_uid, trim(p_pickup_name), trim(p_destination_name),
    p_pickup_lat, p_pickup_lon, p_destination_lat, p_destination_lon,
    p_distance_km, p_fare_kes, 'in_progress'
  ) returning id into v_ride_id;

  return v_ride_id;
end;
$$;

revoke all on function public.vuka_update_passenger_emergency_contact(text)
  from public, anon;
grant execute on function public.vuka_update_passenger_emergency_contact(text)
  to authenticated;

revoke all on function public.vuka_start_passenger_ride(text,text,text,numeric,numeric,numeric,numeric,numeric,numeric)
  from public, anon;
grant execute on function public.vuka_start_passenger_ride(text,text,text,numeric,numeric,numeric,numeric,numeric,numeric)
  to authenticated;

notify pgrst, 'reload schema';
commit;

-- Verification:
-- select column_name from information_schema.columns
-- where table_schema='public' and table_name='vuka_profiles' and column_name='emergency_whatsapp';
-- select column_name from information_schema.columns
-- where table_schema='public' and table_name='vuka_rides' and column_name in ('pickup_lat','pickup_lon','destination_lat','destination_lon');
