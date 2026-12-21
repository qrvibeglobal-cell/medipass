-- ============================================================================
-- VUKA VER.1.0 FINAL MIGRATION
-- Requires VUKA_SUPABASE_SETUP.sql, VUKA_ENTRY_FLOW_MIGRATION.sql and
-- VUKA_PASSENGER_EXPERIENCE_MIGRATION.sql to have been executed already.
-- Adds a demo marker, a VERIFIED Westlands Sarit demo driver, a real seven-day
-- demo ledger (6 previous days + today), and a safe Reset Demo RPC.
-- ============================================================================

begin;

alter table public.vuka_driver_profiles
  add column if not exists is_demo boolean not null default false;

create index if not exists vuka_driver_profiles_is_demo_idx
  on public.vuka_driver_profiles(is_demo) where is_demo = true;

-- Keep the role values aligned with the three app workspaces.
create or replace function public.vuka_handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_role text;
begin
  v_role := lower(coalesce(new.raw_user_meta_data ->> 'role', 'passenger'));
  if v_role not in ('passenger', 'driver', 'chairman') then
    v_role := 'passenger';
  end if;

  insert into public.vuka_profiles (user_id, email, full_name, phone, role)
  values (
    new.id,
    coalesce(new.email, ''),
    coalesce(nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''), 'VUKA User'),
    nullif(trim(new.raw_user_meta_data ->> 'phone'), ''),
    v_role
  )
  on conflict (user_id) do update set
    email = excluded.email,
    full_name = excluded.full_name,
    phone = coalesce(excluded.phone, public.vuka_profiles.phone),
    role = excluded.role;

  return new;
end;
$$;

-- Internal helper. A completed sample ride invokes the app's existing ride
-- trigger, so the revenue is recorded in the same ledger as real rides.
create or replace function public.vuka_seed_demo_driver_history(
  p_user_id uuid,
  p_driver_id text
)
returns void
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_today date := (now() at time zone 'Africa/Nairobi')::date;
  v_day date;
  v_created timestamptz;
  v_revenue numeric[] := array[1850, 2200, 2450, 1950, 2600, 2350, 2150];
  v_expense numeric[] := array[1120, 1280, 1430, 1180, 1500, 1340, 1250];
  v_days_ago integer;
  v_index integer;
begin
  if p_user_id is null or p_driver_id is null then
    raise exception 'A demo driver profile is required';
  end if;

  if not exists (
    select 1 from public.vuka_driver_profiles
    where driver_id = p_driver_id and user_id = p_user_id and is_demo = true
  ) then
    raise exception 'This profile is not a VUKA demo driver';
  end if;

  -- Delete only the seeded demo rides and their tagged expense rows.
  delete from public.vuka_rides
  where driver_id = p_driver_id
    and pickup_name = 'VUKA DEMO'
    and destination_name = 'CBD';

  delete from public.vuka_ledger_entries
  where user_id = p_user_id
    and (
      note like 'VUKA DEMO BASELINE:%'
      or note like 'Ride fare · VUKA DEMO → CBD'
    );

  update public.vuka_driver_profiles
  set incident_free_rides = 405,
      verification_status = 'active',
      stage_name = 'Westlands Sarit Stage',
      updated_at = now()
  where driver_id = p_driver_id and user_id = p_user_id;

  -- Six preceding days plus today's starter activity keep every chart column populated.
  for v_days_ago in reverse 6..0 loop
    v_index := 7 - v_days_ago;
    v_day := v_today - v_days_ago;

    if v_days_ago = 0 then
      v_created := ((v_day::timestamp + time '06:00') at time zone 'Africa/Nairobi');
    else
      v_created := ((v_day::timestamp + time '10:00') at time zone 'Africa/Nairobi');
    end if;

    insert into public.vuka_rides (
      driver_id, passenger_user_id, pickup_name, destination_name,
      distance_km, fare_kes, status, payment_method, payment_confirmed,
      created_at, completed_at
    ) values (
      p_driver_id, null, 'VUKA DEMO', 'CBD', 4.9, v_revenue[v_index],
      'completed', 'Cash', true, v_created, v_created
    );

    insert into public.vuka_ledger_entries (
      user_id, entry_type, category, amount, note, created_at
    ) values (
      p_user_id, 'expense', 'fuel', v_expense[v_index],
      'VUKA DEMO BASELINE: Daily operating costs',
      v_created + interval '1 hour'
    );
  end loop;

  update public.vuka_driver_profiles
  set incident_free_rides = 412,
      verification_status = 'active',
      stage_name = 'Westlands Sarit Stage',
      updated_at = now()
  where driver_id = p_driver_id and user_id = p_user_id;
end;
$$;

revoke all on function public.vuka_seed_demo_driver_history(uuid, text)
  from public, anon, authenticated;

-- Upgrade previously-created demo drivers from the earlier beta migration.
-- Only clearly marked old demo-stage rows are promoted; normal Pending drivers
-- are not changed by this migration.
do $$
declare
  r record;
begin
  for r in
    select d.driver_id, d.user_id
    from public.vuka_driver_profiles d
    left join public.vuka_profiles p on p.user_id = d.user_id
    where d.user_id is not null
      and (
        d.stage_name ilike '%demo%'
        or d.stage_name = 'Offline demo workspace'
        or (
          lower(coalesce(p.full_name, '')) = 'david kamau'
          and upper(coalesce(d.bike_number, '')) = 'KMFA 482X'
        )
      )
  loop
    update public.vuka_driver_profiles
    set is_demo = true,
        verification_status = 'active',
        stage_name = 'Westlands Sarit Stage',
        incident_free_rides = 405,
        updated_at = now()
    where driver_id = r.driver_id and user_id = r.user_id;

    insert into public.vuka_savings(user_id, goal_amount)
    values (r.user_id, 150000)
    on conflict (user_id) do nothing;

    perform public.vuka_seed_demo_driver_history(r.user_id, r.driver_id);
  end loop;
end;
$$;

-- Demo-aware driver quick registration. Real drivers remain Pending; demo
-- drivers are Active/VERIFIED and belong to Westlands Sarit Stage.
create or replace function public.vuka_quick_register_driver(
  p_bike_number text,
  p_is_demo boolean default false,
  p_driver_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_name text;
  v_role text;
  v_bike text := upper(trim(coalesce(p_bike_number, '')));
  v_existing_id text;
  v_existing_user uuid;
  v_stage_id uuid;
  v_stage_name text;
  v_driver_id text;
  v_demo boolean := coalesce(p_is_demo, false);
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  select full_name, role into v_name, v_role
  from public.vuka_profiles where user_id = v_uid;

  if v_role is distinct from 'driver' then
    raise exception 'A VUKA driver account is required';
  end if;

  if length(v_bike) not between 3 and 30 then
    raise exception 'Enter a valid bike registration number';
  end if;

  -- Idempotent repeat call for the current account.
  select driver_id into v_existing_id
  from public.vuka_driver_profiles where user_id = v_uid;

  if v_existing_id is not null then
    if v_demo then
      update public.vuka_driver_profiles
      set is_demo = true,
          verification_status = 'active',
          stage_name = 'Westlands Sarit Stage',
          updated_at = now()
      where driver_id = v_existing_id and user_id = v_uid;

      insert into public.vuka_savings(user_id, goal_amount)
      values (v_uid, 150000)
      on conflict (user_id) do nothing;

      perform public.vuka_seed_demo_driver_history(v_uid, v_existing_id);
    end if;

    return jsonb_build_object(
      'driver_id', v_existing_id,
      'already_registered', true,
      'is_demo', v_demo,
      'verification_status', case when v_demo then 'active' else 'pending' end
    );
  end if;

  if nullif(trim(coalesce(p_driver_id, '')), '') is not null then
    if upper(trim(p_driver_id)) !~ '^VK-[A-Z]{3}-[0-9]{4}$' then
      raise exception 'Invalid VUKA Driver ID';
    end if;

    select driver_id, user_id, stage_id, stage_name
    into v_existing_id, v_existing_user, v_stage_id, v_stage_name
    from public.vuka_driver_profiles
    where driver_id = upper(trim(p_driver_id))
      and upper(bike_number) = v_bike
    limit 1;

    if v_existing_id is null then
      raise exception 'Driver ID and bike number do not match the VUKA registry';
    end if;
  else
    select driver_id, user_id, stage_id, stage_name
    into v_existing_id, v_existing_user, v_stage_id, v_stage_name
    from public.vuka_driver_profiles
    where upper(bike_number) = v_bike
    limit 1;
  end if;

  -- Claim an unassigned Chairman roster entry or the public demonstration QR.
  if v_existing_id is not null and v_existing_user is null then
    update public.vuka_driver_profiles
    set user_id = v_uid,
        full_name = v_name,
        stage_name = case when v_demo then 'Westlands Sarit Stage' else coalesce(v_stage_name, 'Independent Driver') end,
        verification_status = case when v_demo then 'active' else 'pending' end,
        incident_free_rides = case when v_demo then 405 else incident_free_rides end,
        is_demo = v_demo,
        updated_at = now()
    where driver_id = v_existing_id;

    insert into public.vuka_savings(user_id, goal_amount)
    values (v_uid, 150000)
    on conflict (user_id) do nothing;

    if v_demo then
      perform public.vuka_seed_demo_driver_history(v_uid, v_existing_id);
    end if;

    return jsonb_build_object(
      'driver_id', v_existing_id,
      'stage_name', case when v_demo then 'Westlands Sarit Stage' else coalesce(v_stage_name, 'Independent Driver') end,
      'verification_status', case when v_demo then 'active' else 'pending' end,
      'is_demo', v_demo,
      'attached_to_stage_roster', v_stage_id is not null
    );
  end if;

  -- Do not take over a profile claimed by another account. Generate an isolated
  -- demo identity if the shared sample bike has already been claimed.
  if v_existing_id is not null and v_existing_user is not null and v_existing_user <> v_uid then
    if not v_demo then
      raise exception 'This bike number is already registered. Ask your stage Chairman to add your existing profile.';
    end if;

    loop
      v_bike := 'DEMO-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
      exit when not exists (
        select 1 from public.vuka_driver_profiles where upper(bike_number) = v_bike
      );
    end loop;
  end if;

  loop
    v_driver_id := 'VK-NBO-' ||
      lpad((floor(random() * 9000) + 1000)::integer::text, 4, '0');
    exit when not exists (
      select 1 from public.vuka_driver_profiles where driver_id = v_driver_id
    );
  end loop;

  insert into public.vuka_driver_profiles (
    driver_id, user_id, full_name, bike_number, stage_id, stage_name,
    incident_free_rides, verification_status, is_demo
  ) values (
    v_driver_id,
    v_uid,
    v_name,
    v_bike,
    null,
    case when v_demo then 'Westlands Sarit Stage' else 'Independent Driver' end,
    case when v_demo then 405 else 0 end,
    case when v_demo then 'active' else 'pending' end,
    v_demo
  );

  insert into public.vuka_savings(user_id, goal_amount)
  values (v_uid, 150000)
  on conflict (user_id) do nothing;

  if v_demo then
    perform public.vuka_seed_demo_driver_history(v_uid, v_driver_id);
  end if;

  return jsonb_build_object(
    'driver_id', v_driver_id,
    'stage_name', case when v_demo then 'Westlands Sarit Stage' else 'Independent Driver' end,
    'verification_status', case when v_demo then 'active' else 'pending' end,
    'is_demo', v_demo,
    'attached_to_stage_roster', false
  );
end;
$$;

-- Reset only a demo workspace and repopulate its seven-day starter data.
create or replace function public.vuka_reset_demo_driver_workspace()
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_driver_id text;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  select driver_id into v_driver_id
  from public.vuka_driver_profiles
  where user_id = v_uid and is_demo = true
  for update;

  if v_driver_id is null then
    raise exception 'Reset Demo is available only in a VUKA demo driver workspace';
  end if;

  delete from public.vuka_rides where driver_id = v_driver_id;
  delete from public.vuka_ledger_entries where user_id = v_uid;

  insert into public.vuka_savings(user_id, goal_amount, balance)
  values (v_uid, 150000, 0)
  on conflict (user_id) do update
  set goal_amount = 150000, balance = 0, updated_at = now();

  update public.vuka_driver_profiles
  set incident_free_rides = 405,
      verification_status = 'active',
      stage_name = 'Westlands Sarit Stage',
      updated_at = now()
  where driver_id = v_driver_id and user_id = v_uid;

  perform public.vuka_seed_demo_driver_history(v_uid, v_driver_id);

  return jsonb_build_object(
    'reset', true,
    'driver_id', v_driver_id,
    'stage_name', 'Westlands Sarit Stage',
    'sample_days', 7
  );
end;
$$;

revoke all on function public.vuka_quick_register_driver(text, boolean, text)
  from public, anon;
revoke all on function public.vuka_reset_demo_driver_workspace()
  from public, anon;
grant execute on function public.vuka_quick_register_driver(text, boolean, text)
  to authenticated;
grant execute on function public.vuka_reset_demo_driver_workspace()
  to authenticated;

notify pgrst, 'reload schema';
commit;

-- Verification, run separately:
-- select driver_id, full_name, bike_number, stage_name, verification_status,
--        is_demo, incident_free_rides
-- from public.vuka_driver_profiles where is_demo = true;
-- select entry_type, category, amount, note, created_at
-- from public.vuka_ledger_entries where note like 'VUKA DEMO BASELINE:%'
-- order by created_at desc;
