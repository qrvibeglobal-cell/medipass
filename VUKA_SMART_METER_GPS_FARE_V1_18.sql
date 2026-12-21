-- ============================================================================
-- This migration is safe to re-run after VUKA_SMART_METER_MIGRATION.sql.
-- It replaces the previous time-based / 10-KES-rounded fare formula with:
-- KES 50 + (GPS distance in km × KES 35), rounded up to the nearest whole KES.
-- VUKA VER.1.0.18 — REAL GPS SMART METER FARE UPDATE
-- Run once in Supabase SQL Editor AFTER the existing VUKA migrations.
-- Supports destination-free street rides, GPS meter checkpoints and completion.
-- Fare policy: KES 50 base + KES 35 per GPS-measured kilometre. No time charge.
-- Elapsed time is recorded for display/audit only. Fare is based only on GPS distance.
-- ============================================================================
begin;

create or replace function public.vuka_start_passenger_meter_ride(
  p_driver_id text,
  p_pickup_name text,
  p_pickup_lat numeric,
  p_pickup_lon numeric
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
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (select 1 from public.vuka_profiles where user_id=v_uid and role='passenger') then
    raise exception 'Passenger profile required';
  end if;
  if not exists (select 1 from public.vuka_driver_profiles where driver_id=p_driver_id and verification_status='active') then
    raise exception 'Driver is not active and verified';
  end if;
  if p_pickup_lat is null or p_pickup_lon is null
     or p_pickup_lat not between -90 and 90 or p_pickup_lon not between -180 and 180 then
    raise exception 'Valid pickup coordinates are required';
  end if;

  insert into public.vuka_rides (
    driver_id, passenger_user_id, pickup_name, destination_name,
    pickup_lat, pickup_lon, destination_lat, destination_lon,
    distance_km, fare_kes, status
  ) values (
    p_driver_id, v_uid, coalesce(nullif(trim(p_pickup_name),''),'Current location'), 'Street ride (meter)',
    p_pickup_lat, p_pickup_lon, null, null,
    0, 50, 'in_progress'
  ) returning id into v_ride_id;
  return v_ride_id;
end;
$$;

create or replace function public.vuka_update_passenger_meter(
  p_ride_id uuid,
  p_distance_km numeric,
  p_elapsed_seconds integer,
  p_current_lat numeric,
  p_current_lon numeric
)
returns numeric
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_created_at timestamptz;
  v_elapsed_seconds integer;
  v_fare numeric;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_distance_km is null or p_distance_km < 0 or p_distance_km > 500 then raise exception 'Invalid meter distance'; end if;
  if p_elapsed_seconds is null or p_elapsed_seconds < 0 or p_elapsed_seconds > 86400 then raise exception 'Invalid elapsed time'; end if;
  if p_current_lat is null or p_current_lon is null
     or p_current_lat not between -90 and 90 or p_current_lon not between -180 and 180 then
    raise exception 'Invalid current GPS coordinates';
  end if;

  select created_at into v_created_at
  from public.vuka_rides
  where id=p_ride_id and passenger_user_id=v_uid
    and status='in_progress' and destination_name='Street ride (meter)'
  for update;
  if not found then raise exception 'Active smart-meter ride not found'; end if;

  v_elapsed_seconds := greatest(0, floor(extract(epoch from (now()-v_created_at)))::integer);
  v_fare := ceil(50 + (35 * p_distance_km));

  update public.vuka_rides
  set distance_km=p_distance_km, fare_kes=v_fare,
      destination_lat=p_current_lat, destination_lon=p_current_lon
  where id=p_ride_id and passenger_user_id=v_uid
    and status='in_progress' and destination_name='Street ride (meter)';
  if not found then raise exception 'Active smart-meter ride not found'; end if;
  return v_fare;
end;
$$;

create or replace function public.vuka_complete_passenger_meter_ride(
  p_ride_id uuid,
  p_distance_km numeric,
  p_elapsed_seconds integer,
  p_current_lat numeric,
  p_current_lon numeric,
  p_payment_method text,
  p_rating text
)
returns numeric
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_created_at timestamptz;
  v_elapsed_seconds integer;
  v_fare numeric;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_payment_method not in ('Cash','M-Pesa') then raise exception 'Invalid payment method'; end if;
  if p_rating not in ('Good','Bad') then raise exception 'Invalid rating'; end if;
  if p_distance_km is null or p_distance_km < 0 or p_distance_km > 500 then raise exception 'Invalid meter distance'; end if;
  if p_elapsed_seconds is null or p_elapsed_seconds < 0 or p_elapsed_seconds > 86400 then raise exception 'Invalid elapsed time'; end if;
  if p_current_lat is null or p_current_lon is null
     or p_current_lat not between -90 and 90 or p_current_lon not between -180 and 180 then
    raise exception 'Invalid current GPS coordinates';
  end if;

  select created_at into v_created_at
  from public.vuka_rides
  where id=p_ride_id and passenger_user_id=v_uid
    and status='in_progress' and destination_name='Street ride (meter)'
  for update;
  if not found then raise exception 'Active smart-meter ride not found'; end if;

  v_elapsed_seconds := greatest(0, floor(extract(epoch from (now()-v_created_at)))::integer);
  v_fare := ceil(50 + (35 * p_distance_km));

  update public.vuka_rides
  set distance_km=p_distance_km, fare_kes=v_fare,
      destination_lat=p_current_lat, destination_lon=p_current_lon,
      status='completed', payment_method=p_payment_method,
      payment_confirmed=true, passenger_rating=p_rating, completed_at=now()
  where id=p_ride_id and passenger_user_id=v_uid
    and status='in_progress' and destination_name='Street ride (meter)';
  if not found then raise exception 'Active smart-meter ride not found'; end if;
  -- Existing AFTER UPDATE trigger adds the final fare once to the driver's ledger.
  return v_fare;
end;
$$;

revoke all on function public.vuka_start_passenger_meter_ride(text,text,numeric,numeric) from public, anon;
revoke all on function public.vuka_update_passenger_meter(uuid,numeric,integer,numeric,numeric) from public, anon;
revoke all on function public.vuka_complete_passenger_meter_ride(uuid,numeric,integer,numeric,numeric,text,text) from public, anon;
grant execute on function public.vuka_start_passenger_meter_ride(text,text,numeric,numeric) to authenticated;
grant execute on function public.vuka_update_passenger_meter(uuid,numeric,integer,numeric,numeric) to authenticated;
grant execute on function public.vuka_complete_passenger_meter_ride(uuid,numeric,integer,numeric,numeric,text,text) to authenticated;

notify pgrst, 'reload schema';
commit;
