-- ============================================================================
-- VUKA PASSWORDLESS ENTRY FLOW MIGRATION
-- Run AFTER SUPABASE_SETUP.sql.
-- Enables anonymous Supabase Auth sessions for Passenger, Driver and Chairman.
-- No email/password is used by the VUKA entry screen.
-- ============================================================================

begin;

-- 1. Let the auth.users trigger create the selected VUKA role profile.
-- RLS still keeps each account's data scoped to auth.uid().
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

-- 2. Create a driver profile from the passwordless driver entry form.
-- Existing Chairman-created pending placeholders are claimed by matching bike number.
-- Demo access may claim the original sample David Kamau profile once; if already claimed,
-- it receives a unique sample bike identity instead.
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
  v_savings_goal numeric(12,2) := 150000;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  select full_name, role into v_name, v_role
  from public.vuka_profiles
  where user_id = v_uid;

  if v_role is distinct from 'driver' then
    raise exception 'A VUKA driver session is required';
  end if;

  if length(v_bike) not between 3 and 30 then
    raise exception 'Enter a valid bike registration number';
  end if;

  -- Repeated submit in the same authenticated session is idempotent.
  select driver_id into v_existing_id
  from public.vuka_driver_profiles
  where user_id = v_uid;

  if v_existing_id is not null then
    return jsonb_build_object('driver_id', v_existing_id, 'already_registered', true);
  end if;

  -- Attach to a Chairman-created placeholder if this bike number is already on a roster.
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

  if v_existing_id is not null and v_existing_user is null then
    update public.vuka_driver_profiles
    set user_id = v_uid,
        full_name = v_name,
        updated_at = now()
    where driver_id = v_existing_id;

    insert into public.vuka_savings(user_id, goal_amount)
    values (v_uid, v_savings_goal)
    on conflict (user_id) do nothing;

    return jsonb_build_object(
      'driver_id', v_existing_id,
      'stage_name', coalesce(v_stage_name, 'Independent Driver'),
      'verification_status', 'pending',
      'attached_to_stage_roster', v_stage_id is not null
    );
  end if;

  if v_existing_id is not null and v_existing_user is not null and v_existing_user <> v_uid then
    if not coalesce(p_is_demo, false) then
      raise exception 'This bike number is already registered. Ask your stage Chairman to add your existing profile.';
    end if;

    -- Allow repeat demo visitors without letting them take over another user's profile.
    loop
      v_bike := 'DEMO-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
      exit when not exists (
        select 1 from public.vuka_driver_profiles where upper(bike_number) = v_bike
      );
    end loop;
    v_stage_name := 'Demo Workspace';
  else
    v_stage_name := 'Independent Driver';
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
    incident_free_rides, verification_status
  )
  values (
    v_driver_id, v_uid, v_name, v_bike, null, coalesce(v_stage_name, 'Independent Driver'),
    0, 'pending'
  );

  insert into public.vuka_savings(user_id, goal_amount)
  values (v_uid, v_savings_goal)
  on conflict (user_id) do nothing;

  return jsonb_build_object(
    'driver_id', v_driver_id,
    'stage_name', coalesce(v_stage_name, 'Independent Driver'),
    'verification_status', 'pending',
    'attached_to_stage_roster', false
  );
end;
$$;

-- 3. Quick stage creation. Sample rows are added only for Demo access.
create or replace function public.vuka_create_stage_quick(
  p_stage_name text,
  p_invite_code text,
  p_seed_demo boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_stage_id uuid;
  v_names text[] := array[
    'Peter Mwangi',
    'Grace Wanjiku',
    'Brian Otieno',
    'Joseph Kiptoo',
    'Mary Njeri'
  ];
  v_bike_prefixes text[] := array['KMDX','KMLA','KMFH','KMDP','KMEQ'];
  v_bike text;
  v_id text;
  v_status text[] := array['active','active','active','pending','active'];
  i integer;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.vuka_profiles
    where user_id = v_uid and role = 'chairman'
  ) then
    raise exception 'Chairman role is required';
  end if;

  if length(trim(p_stage_name)) not between 3 and 100 then
    raise exception 'Invalid stage name';
  end if;

  if upper(trim(p_invite_code)) !~ '^[A-Z0-9-]{6,40}$' then
    raise exception 'Invite code must use 6-40 letters, numbers or hyphens';
  end if;

  insert into public.vuka_stages(stage_name, invite_code, chairman_id)
  values (trim(p_stage_name), upper(trim(p_invite_code)), v_uid)
  returning id into v_stage_id;

  if coalesce(p_seed_demo, false) then
    for i in 1..5 loop
      loop
        v_id := 'VK-NBO-' ||
          lpad((floor(random() * 9000) + 1000)::integer::text, 4, '0');
        exit when not exists (
          select 1 from public.vuka_driver_profiles where driver_id = v_id
        );
      end loop;

      loop
        v_bike := v_bike_prefixes[i] || ' ' ||
          lpad((floor(random() * 900) + 100)::integer::text, 3, '0') ||
          chr(65 + floor(random() * 26)::integer);
        exit when not exists (
          select 1 from public.vuka_driver_profiles where bike_number = v_bike
        );
      end loop;

      insert into public.vuka_driver_profiles (
        driver_id, full_name, bike_number, stage_id, stage_name,
        incident_free_rides, verification_status
      )
      values (
        v_id, v_names[i], v_bike, v_stage_id, trim(p_stage_name),
        60 + i * 37, v_status[i]
      );

      if i <= 3 then
        insert into public.vuka_rides (
          driver_id, pickup_name, destination_name, distance_km,
          fare_kes, status, payment_method, payment_confirmed,
          created_at, completed_at
        )
        values (
          v_id, 'Westlands', 'CBD', 4.2 + i, 150 + i * 50,
          'completed', 'Cash', true,
          now() - (i * interval '7 minutes'),
          now() - (i * interval '7 minutes')
        );
      end if;
    end loop;
  end if;

  return jsonb_build_object(
    'id', v_stage_id,
    'stage_name', trim(p_stage_name),
    'invite_code', upper(trim(p_invite_code)),
    'demo_seeded', coalesce(p_seed_demo, false)
  );
end;
$$;

-- 4. If a Chairman adds a member who has already quick-registered,
-- attach that existing profile to the Chairman's stage instead of colliding on bike_number.
create or replace function public.vuka_add_stage_member(
  p_full_name text,
  p_bike_number text
)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_stage_id uuid;
  v_stage_name text;
  v_driver_id text;
  v_driver_user uuid;
  v_existing_stage uuid;
begin
  select id, stage_name into v_stage_id, v_stage_name
  from public.vuka_stages
  where chairman_id = v_uid;

  if v_uid is null or v_stage_id is null then
    raise exception 'Chairman stage not found';
  end if;

  if length(trim(p_full_name)) not between 2 and 100 then
    raise exception 'Invalid member name';
  end if;

  if length(trim(p_bike_number)) not between 3 and 30 then
    raise exception 'Invalid bike number';
  end if;

  select driver_id, user_id, stage_id
  into v_driver_id, v_driver_user, v_existing_stage
  from public.vuka_driver_profiles
  where upper(bike_number) = upper(trim(p_bike_number))
  limit 1;

  if v_driver_id is not null then
    if v_existing_stage is not null and v_existing_stage <> v_stage_id then
      raise exception 'This bike is already assigned to another stage';
    end if;

    update public.vuka_driver_profiles
    set stage_id = v_stage_id,
        stage_name = v_stage_name,
        full_name = case when v_driver_user is null then trim(p_full_name) else full_name end,
        verification_status = case when verification_status = 'suspended' then 'pending' else verification_status end,
        updated_at = now()
    where driver_id = v_driver_id;

    return jsonb_build_object(
      'driver_id', v_driver_id,
      'verification_status', 'pending',
      'linked_existing_profile', v_driver_user is not null
    );
  end if;

  loop
    v_driver_id := 'VK-NBO-' ||
      lpad((floor(random() * 9000) + 1000)::integer::text, 4, '0');
    exit when not exists (
      select 1 from public.vuka_driver_profiles where driver_id = v_driver_id
    );
  end loop;

  insert into public.vuka_driver_profiles
    (driver_id, full_name, bike_number, stage_id, stage_name, verification_status)
  values
    (v_driver_id, trim(p_full_name), upper(trim(p_bike_number)), v_stage_id, v_stage_name, 'pending');

  return jsonb_build_object('driver_id', v_driver_id, 'verification_status', 'pending');
end;
$$;

-- 5. Drivers may enter the cockpit and manage their own books while Pending.
-- Pending means the public passenger QR registry will not verify the driver yet.
create or replace function public.vuka_record_driver_ride(
  p_fare_kes numeric,
  p_payment_method text
)
returns uuid
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_driver_id text;
  v_ride_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  if p_fare_kes is null or p_fare_kes <= 0 then
    raise exception 'Fare must be greater than zero';
  end if;

  if p_payment_method not in ('Cash', 'M-Pesa') then
    raise exception 'Invalid payment method';
  end if;

  select dp.driver_id into v_driver_id
  from public.vuka_driver_profiles dp
  join public.vuka_profiles p on p.user_id = dp.user_id
  where dp.user_id = auth.uid()
    and p.role = 'driver';

  if v_driver_id is null then
    raise exception 'A registered VUKA driver profile is required';
  end if;

  insert into public.vuka_rides
    (driver_id, pickup_name, destination_name, distance_km, fare_kes,
     status, payment_method, payment_confirmed, completed_at)
  values
    (v_driver_id, 'Local pickup', 'Local destination', 0, p_fare_kes,
     'completed', p_payment_method, true, now())
  returning id into v_ride_id;

  return v_ride_id;
end;
$$;

create or replace function public.vuka_record_ledger_entry(
  p_entry_type text,
  p_category text,
  p_amount numeric,
  p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_id uuid;
begin
  if auth.uid() is null or not exists (
    select 1
    from public.vuka_profiles p
    join public.vuka_driver_profiles d on d.user_id = p.user_id
    where p.user_id = auth.uid() and p.role = 'driver'
  ) then
    raise exception 'A registered VUKA driver profile is required';
  end if;

  if p_amount is null or p_amount <= 0 then
    raise exception 'Amount must be greater than zero';
  end if;

  if p_entry_type = 'income' and p_category <> 'other_income' then
    raise exception 'Invalid income category';
  end if;

  if p_entry_type = 'expense' and p_category not in (
    'fuel', 'bike_rent', 'maintenance', 'food_airtime', 'other_expense'
  ) then
    raise exception 'Invalid expense category';
  end if;

  if p_entry_type not in ('income', 'expense') then
    raise exception 'Invalid entry type';
  end if;

  insert into public.vuka_ledger_entries(user_id, entry_type, category, amount, note)
  values (
    auth.uid(), p_entry_type, p_category, p_amount,
    nullif(trim(coalesce(p_note, '')), '')
  )
  returning id into v_id;

  return v_id;
end;
$$;

create or replace function public.vuka_update_savings_goal(p_goal_amount numeric)
returns void
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  if p_goal_amount is null or p_goal_amount <= 0 then
    raise exception 'Savings goal must be greater than zero';
  end if;

  if not exists (
    select 1
    from public.vuka_profiles p
    join public.vuka_driver_profiles d on d.user_id = p.user_id
    where p.user_id = auth.uid() and p.role = 'driver'
  ) then
    raise exception 'A registered VUKA driver profile is required';
  end if;

  insert into public.vuka_savings(user_id, goal_amount)
  values (auth.uid(), p_goal_amount)
  on conflict (user_id) do update
  set goal_amount = excluded.goal_amount, updated_at = now();
end;
$$;

create or replace function public.vuka_transfer_to_savings(p_amount numeric)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_revenue numeric(12,2);
  v_expenses numeric(12,2);
  v_saved_today numeric(12,2);
  v_available numeric(12,2);
  v_balance numeric(12,2);
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  if p_amount is null or p_amount <= 0 then
    raise exception 'Savings amount must be greater than zero';
  end if;

  if not exists (
    select 1
    from public.vuka_profiles p
    join public.vuka_driver_profiles d on d.user_id = p.user_id
    where p.user_id = v_uid and p.role = 'driver'
  ) then
    raise exception 'A registered VUKA driver profile is required';
  end if;

  insert into public.vuka_savings(user_id)
  values (v_uid)
  on conflict (user_id) do nothing;

  perform 1
  from public.vuka_savings
  where user_id = v_uid
  for update;

  select
    coalesce(sum(amount) filter (where entry_type = 'income'), 0),
    coalesce(sum(amount) filter (where entry_type = 'expense'), 0),
    coalesce(sum(amount) filter (where entry_type = 'saving'), 0)
  into v_revenue, v_expenses, v_saved_today
  from public.vuka_ledger_entries
  where user_id = v_uid
    and (created_at at time zone 'Africa/Nairobi')::date =
        (now() at time zone 'Africa/Nairobi')::date;

  v_available := greatest(0, v_revenue - v_expenses - v_saved_today);

  if p_amount > v_available then
    raise exception 'Savings transfer exceeds today''s available net profit';
  end if;

  update public.vuka_savings
  set balance = balance + p_amount, updated_at = now()
  where user_id = v_uid
  returning balance into v_balance;

  insert into public.vuka_ledger_entries(user_id, entry_type, category, amount, note)
  values (v_uid, 'saving', 'bike_savings', p_amount, 'Transfer to bike savings goal');

  return jsonb_build_object('balance', v_balance, 'available_today', v_available - p_amount);
end;
$$;

-- 6. Privileges: these RPCs are available only to authenticated sessions.
revoke all on function public.vuka_quick_register_driver(text, boolean, text) from public, anon;
revoke all on function public.vuka_create_stage_quick(text, text, boolean) from public, anon;
revoke all on function public.vuka_add_stage_member(text, text) from public, anon;
revoke all on function public.vuka_record_driver_ride(numeric, text) from public, anon;
revoke all on function public.vuka_record_ledger_entry(text, text, numeric, text) from public, anon;
revoke all on function public.vuka_update_savings_goal(numeric) from public, anon;
revoke all on function public.vuka_transfer_to_savings(numeric) from public, anon;

-- Ensure the full set of client RPCs is executable by authenticated (including anonymous Auth) users.
grant execute on function public.vuka_quick_register_driver(text, boolean, text) to authenticated;
grant execute on function public.vuka_create_stage_quick(text, text, boolean) to authenticated;
grant execute on function public.vuka_add_stage_member(text, text) to authenticated;
grant execute on function public.vuka_record_driver_ride(numeric, text) to authenticated;
grant execute on function public.vuka_record_ledger_entry(text, text, numeric, text) to authenticated;
grant execute on function public.vuka_update_savings_goal(numeric) to authenticated;
grant execute on function public.vuka_transfer_to_savings(numeric) to authenticated;
grant execute on function public.vuka_create_stage(text, text) to authenticated;
grant execute on function public.vuka_update_settings(text, boolean) to authenticated;
grant execute on function public.vuka_start_passenger_ride(text, text, text, numeric, numeric) to authenticated;
grant execute on function public.vuka_complete_passenger_ride(uuid, text, text) to authenticated;
grant execute on function public.vuka_delete_ledger_entry(uuid) to authenticated;
grant execute on function public.vuka_update_member_status(text, text) to authenticated;

notify pgrst, 'reload schema';

commit;

-- REQUIRED DASHBOARD SETTING:
-- Supabase Dashboard > Authentication > Sign In / Providers > Anonymous Sign-Ins
-- Turn Anonymous Sign-Ins ON. This is required for guest Passenger and quick Driver/Chairman entry.
-- No email/password forms or M-Pesa API are used by the app entry flow.
