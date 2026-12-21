-- ============================================================================
-- VUKA CLOUD BACKEND — FULL SUPABASE SETUP
-- Project URL: https://vgdffbkktmzqatfwnxne.supabase.co
-- Run this entire file once in Supabase Dashboard > SQL Editor > New query.
-- No M-Pesa API. Payments are paid directly to the driver and self-confirmed.
-- No application records are stored in browser localStorage.
-- ============================================================================

begin;

create extension if not exists pgcrypto;

-- --------------------------------------------------------------------------
-- 1. AUTHENTICATED USER PROFILE
-- Public registration is limited to passenger and driver. To make a user a
-- Chairman, register/login first, then promote the user using the SQL snippet
-- in README.txt (service/admin action; never expose this as a browser action).
-- --------------------------------------------------------------------------
create table if not exists public.vuka_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email text not null,
  full_name text not null,
  phone text,
  role text not null default 'passenger'
    check (role in ('passenger', 'driver', 'chairman')),
  language text not null default 'en'
    check (language in ('en', 'sw')),
  eco_mode boolean not null default false,
  created_at timestamptz not null default now()
);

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
  if v_role not in ('passenger', 'driver') then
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
    full_name = excluded.full_name;

  return new;
end;
$$;

drop trigger if exists vuka_auth_user_created on auth.users;
create trigger vuka_auth_user_created
after insert on auth.users
for each row execute function public.vuka_handle_new_auth_user();

-- Backfill accounts that were created before this cloud schema was installed.
-- Existing Chairman assignments are preserved on conflict; user metadata is
-- never trusted to grant Chairman privileges.
insert into public.vuka_profiles as existing_profile (user_id, email, full_name, phone, role)
select
  u.id,
  coalesce(u.email, ''),
  coalesce(nullif(trim(u.raw_user_meta_data ->> 'full_name'), ''), 'VUKA User'),
  nullif(trim(u.raw_user_meta_data ->> 'phone'), ''),
  case when lower(coalesce(u.raw_user_meta_data ->> 'role', 'passenger')) = 'driver'
       then 'driver' else 'passenger' end
from auth.users u
on conflict (user_id) do update set
  email = excluded.email,
  full_name = excluded.full_name,
  phone = coalesce(existing_profile.phone, excluded.phone);

-- --------------------------------------------------------------------------
-- 2. STAGES AND DRIVER REGISTRY
-- --------------------------------------------------------------------------
create table if not exists public.vuka_stages (
  id uuid primary key default gen_random_uuid(),
  stage_name text not null check (length(trim(stage_name)) between 3 and 100),
  invite_code text not null unique check (length(trim(invite_code)) between 6 and 40),
  chairman_id uuid not null unique references public.vuka_profiles(user_id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.vuka_driver_profiles (
  driver_id text primary key
    check (driver_id ~ '^VK-[A-Z]{3}-[0-9]{4}$'),
  user_id uuid references public.vuka_profiles(user_id) on delete cascade,
  full_name text not null check (length(trim(full_name)) between 2 and 100),
  bike_number text not null unique check (length(trim(bike_number)) between 3 and 30),
  stage_id uuid references public.vuka_stages(id) on delete set null,
  stage_name text not null default 'Independent Driver',
  incident_free_rides integer not null default 0 check (incident_free_rides >= 0),
  verification_status text not null default 'pending'
    check (verification_status in ('pending', 'active', 'suspended')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Migration compatibility: an earlier VUKA QR-only setup may already have
-- created this table without cloud-account ownership or stage foreign keys.
-- Add the missing columns safely, then attach the foreign keys and uniqueness.
alter table public.vuka_driver_profiles
  add column if not exists user_id uuid,
  add column if not exists stage_id uuid;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'vuka_driver_profiles_user_id_fkey'
      and conrelid = 'public.vuka_driver_profiles'::regclass
  ) then
    alter table public.vuka_driver_profiles
      add constraint vuka_driver_profiles_user_id_fkey
      foreign key (user_id) references public.vuka_profiles(user_id) on delete cascade;
  end if;
  if not exists (
    select 1 from pg_constraint
    where conname = 'vuka_driver_profiles_stage_id_fkey'
      and conrelid = 'public.vuka_driver_profiles'::regclass
  ) then
    alter table public.vuka_driver_profiles
      add constraint vuka_driver_profiles_stage_id_fkey
      foreign key (stage_id) references public.vuka_stages(id) on delete set null;
  end if;
end;
$$;

create unique index if not exists vuka_driver_profiles_user_id_uidx
  on public.vuka_driver_profiles(user_id) where user_id is not null;
create index if not exists vuka_driver_profiles_stage_idx
  on public.vuka_driver_profiles(stage_id);
create index if not exists vuka_driver_profiles_user_idx
  on public.vuka_driver_profiles(user_id);

-- QR lookup view exposes only the fields a passenger needs; it never exposes
-- a driver's auth user UUID, email, phone, or stage foreign key.
create or replace view public.vuka_public_driver_registry
with (security_barrier = true)
as
select driver_id, full_name, bike_number, stage_name,
       incident_free_rides, verification_status
from public.vuka_driver_profiles
where verification_status = 'active';

-- --------------------------------------------------------------------------
-- 3. RIDES, LEDGER AND SAVINGS
-- --------------------------------------------------------------------------
create table if not exists public.vuka_rides (
  id uuid primary key default gen_random_uuid(),
  driver_id text not null references public.vuka_driver_profiles(driver_id),
  passenger_user_id uuid references public.vuka_profiles(user_id) on delete set null,
  pickup_name text not null default 'Local pickup',
  destination_name text not null default 'Local destination',
  distance_km numeric(8,2) not null default 0 check (distance_km >= 0),
  fare_kes numeric(12,2) not null check (fare_kes > 0),
  status text not null default 'in_progress'
    check (status in ('in_progress', 'completed', 'cancelled')),
  payment_method text check (payment_method in ('Cash', 'M-Pesa')),
  payment_confirmed boolean not null default false,
  passenger_rating text check (passenger_rating in ('Good', 'Bad')),
  created_at timestamptz not null default now(),
  completed_at timestamptz
);

create index if not exists vuka_rides_driver_created_idx
  on public.vuka_rides(driver_id, created_at desc);
create index if not exists vuka_rides_passenger_created_idx
  on public.vuka_rides(passenger_user_id, created_at desc);

create table if not exists public.vuka_ledger_entries (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.vuka_profiles(user_id) on delete cascade,
  entry_type text not null check (entry_type in ('income', 'expense', 'saving')),
  category text not null,
  amount numeric(12,2) not null check (amount > 0),
  note text,
  ride_id uuid unique references public.vuka_rides(id) on delete set null,
  created_at timestamptz not null default now()
);

create index if not exists vuka_ledger_user_created_idx
  on public.vuka_ledger_entries(user_id, created_at desc);

create table if not exists public.vuka_savings (
  user_id uuid primary key references public.vuka_profiles(user_id) on delete cascade,
  goal_amount numeric(12,2) not null default 150000 check (goal_amount > 0),
  balance numeric(12,2) not null default 0 check (balance >= 0),
  updated_at timestamptz not null default now()
);

-- A completed ride automatically becomes driver income. The unique ride_id
-- prevents a duplicated ledger entry if a request is retried.
create or replace function public.vuka_add_ride_income()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_driver_user_id uuid;
  v_should_process boolean := false;
begin
  if tg_op = 'INSERT' then
    v_should_process := (new.status = 'completed');
  elsif tg_op = 'UPDATE' then
    v_should_process := (new.status = 'completed' and old.status is distinct from 'completed');
  end if;

  if v_should_process then
    update public.vuka_driver_profiles
    set incident_free_rides = incident_free_rides + case when new.passenger_rating = 'Bad' then 0 else 1 end,
        updated_at = now()
    where driver_id = new.driver_id;

    select user_id into v_driver_user_id
    from public.vuka_driver_profiles
    where driver_id = new.driver_id;

    if v_driver_user_id is not null then
      insert into public.vuka_ledger_entries
        (user_id, entry_type, category, amount, note, ride_id, created_at)
      values
        (v_driver_user_id, 'income', 'ride_income', new.fare_kes,
         'Ride fare · ' || new.pickup_name || ' → ' || new.destination_name,
         new.id, coalesce(new.completed_at, now()))
      on conflict (ride_id) do nothing;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists vuka_ride_income_after_write on public.vuka_rides;
create trigger vuka_ride_income_after_write
after insert or update on public.vuka_rides
for each row execute function public.vuka_add_ride_income();

-- --------------------------------------------------------------------------
-- 4. SECURE RPC FUNCTIONS
-- All writes go through these functions. Browser clients get no direct
-- INSERT/UPDATE/DELETE rights on operational tables.
-- --------------------------------------------------------------------------
create or replace function public.vuka_update_settings(
  p_language text,
  p_eco_mode boolean
)
returns void
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_language not in ('en', 'sw') then raise exception 'Invalid language'; end if;
  update public.vuka_profiles
  set language = p_language, eco_mode = p_eco_mode
  where user_id = auth.uid();
  if not found then raise exception 'Profile not found'; end if;
end;
$$;

create or replace function public.vuka_create_stage(
  p_stage_name text,
  p_invite_code text
)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_stage_id uuid;
  v_names text[] := array['Peter Mwangi','Grace Wanjiku','Brian Otieno','Joseph Kiptoo','Mary Njeri'];
  v_bike_prefixes text[] := array['KMDX','KMLA','KMFH','KMDP','KMEQ'];
  v_bike text;
  v_status text[] := array['active','active','active','pending','active'];
  v_id text;
  i integer;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (select 1 from public.vuka_profiles where user_id = v_uid and role = 'chairman') then
    raise exception 'Chairman role is required';
  end if;
  if length(trim(p_stage_name)) not between 3 and 100 then raise exception 'Invalid stage name'; end if;
  if upper(trim(p_invite_code)) !~ '^[A-Z0-9-]{6,40}$' then raise exception 'Invite code must use 6-40 letters, numbers or hyphens'; end if;

  insert into public.vuka_stages(stage_name, invite_code, chairman_id)
  values (trim(p_stage_name), upper(trim(p_invite_code)), v_uid)
  returning id into v_stage_id;

  for i in 1..5 loop
    loop
      v_id := 'VK-NBO-' || lpad((floor(random() * 9000) + 1000)::integer::text, 4, '0');
      exit when not exists (select 1 from public.vuka_driver_profiles where driver_id = v_id);
    end loop;
    loop
      v_bike := v_bike_prefixes[i] || ' ' || lpad((floor(random() * 900) + 100)::integer::text, 3, '0') || chr(65 + floor(random() * 26)::integer);
      exit when not exists (select 1 from public.vuka_driver_profiles where bike_number = v_bike);
    end loop;

    insert into public.vuka_driver_profiles
      (driver_id, full_name, bike_number, stage_id, stage_name, incident_free_rides, verification_status)
    values
      (v_id, v_names[i], v_bike, v_stage_id, trim(p_stage_name), 60 + i * 37, v_status[i]);

    -- A few realistic stage demonstration rides make the roster summary useful.
    if i <= 3 then
      insert into public.vuka_rides
        (driver_id, pickup_name, destination_name, distance_km, fare_kes,
         status, payment_method, payment_confirmed, created_at, completed_at)
      values
        (v_id, 'Westlands', 'CBD', 4.2 + i, 150 + i * 50,
         'completed', 'Cash', true, now() - (i * interval '7 minutes'), now() - (i * interval '7 minutes'));
    end if;
  end loop;

  return jsonb_build_object('id', v_stage_id, 'stage_name', trim(p_stage_name), 'invite_code', upper(trim(p_invite_code)));
end;
$$;

create or replace function public.vuka_register_driver(
  p_bike_number text,
  p_stage_invite_code text
)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_name text;
  v_stage_id uuid;
  v_stage_name text;
  v_driver_id text;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (select 1 from public.vuka_profiles where user_id = v_uid and role = 'driver') then
    raise exception 'A driver account is required';
  end if;
  select full_name into v_name from public.vuka_profiles where user_id = v_uid;
  select id, stage_name into v_stage_id, v_stage_name
  from public.vuka_stages where invite_code = upper(trim(p_stage_invite_code));
  if v_stage_id is null then raise exception 'Stage invite code was not found'; end if;
  if length(trim(p_bike_number)) not between 3 and 30 then raise exception 'Invalid bike number'; end if;
  if exists (select 1 from public.vuka_driver_profiles where user_id = v_uid) then
    raise exception 'This account already has a driver profile';
  end if;

  -- If the Chairman pre-added this person, attach the new account to that
  -- placeholder instead of creating a duplicate bike/roster row.
  select driver_id into v_driver_id
  from public.vuka_driver_profiles
  where bike_number = upper(trim(p_bike_number))
    and stage_id = v_stage_id
    and user_id is null
    and verification_status = 'pending';

  if v_driver_id is not null then
    update public.vuka_driver_profiles
    set user_id = v_uid, full_name = v_name, updated_at = now()
    where driver_id = v_driver_id;
  else
    if exists (select 1 from public.vuka_driver_profiles where bike_number = upper(trim(p_bike_number))) then
      raise exception 'This bike number is already registered';
    end if;
    loop
      v_driver_id := 'VK-NBO-' || lpad((floor(random() * 9000) + 1000)::integer::text, 4, '0');
      exit when not exists (select 1 from public.vuka_driver_profiles where driver_id = v_driver_id);
    end loop;

    insert into public.vuka_driver_profiles
      (driver_id, user_id, full_name, bike_number, stage_id, stage_name, verification_status)
    values
      (v_driver_id, v_uid, v_name, upper(trim(p_bike_number)), v_stage_id, v_stage_name, 'pending');
  end if;

  insert into public.vuka_savings(user_id) values (v_uid) on conflict (user_id) do nothing;

  return jsonb_build_object('driver_id', v_driver_id, 'stage_name', v_stage_name);
end;
$$;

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
begin
  select id, stage_name into v_stage_id, v_stage_name
  from public.vuka_stages where chairman_id = v_uid;
  if v_uid is null or v_stage_id is null then raise exception 'Chairman stage not found'; end if;
  if length(trim(p_full_name)) not between 2 and 100 then raise exception 'Invalid member name'; end if;
  if length(trim(p_bike_number)) not between 3 and 30 then raise exception 'Invalid bike number'; end if;

  loop
    v_driver_id := 'VK-NBO-' || lpad((floor(random() * 9000) + 1000)::integer::text, 4, '0');
    exit when not exists (select 1 from public.vuka_driver_profiles where driver_id = v_driver_id);
  end loop;

  insert into public.vuka_driver_profiles
    (driver_id, full_name, bike_number, stage_id, stage_name, verification_status)
  values
    (v_driver_id, trim(p_full_name), upper(trim(p_bike_number)), v_stage_id, v_stage_name, 'pending');

  return jsonb_build_object('driver_id', v_driver_id, 'verification_status', 'pending');
end;
$$;

create or replace function public.vuka_update_member_status(
  p_driver_id text,
  p_status text
)
returns void
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
begin
  if p_status not in ('active', 'pending', 'suspended') then raise exception 'Invalid status'; end if;
  update public.vuka_driver_profiles dp
  set verification_status = p_status, updated_at = now()
  where dp.driver_id = p_driver_id
    and dp.stage_id in (select s.id from public.vuka_stages s where s.chairman_id = v_uid);
  if not found then raise exception 'Member not found in your stage'; end if;
end;
$$;

create or replace function public.vuka_start_passenger_ride(
  p_driver_id text,
  p_pickup_name text,
  p_destination_name text,
  p_distance_km numeric,
  p_fare_kes numeric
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
  if not exists (select 1 from public.vuka_driver_profiles where driver_id = p_driver_id and verification_status = 'active') then
    raise exception 'Driver is not active and verified';
  end if;
  if p_fare_kes <= 0 or p_distance_km < 0 then raise exception 'Invalid fare or distance'; end if;

  insert into public.vuka_rides
    (driver_id, passenger_user_id, pickup_name, destination_name, distance_km, fare_kes, status)
  values
    (p_driver_id, v_uid, trim(p_pickup_name), trim(p_destination_name), p_distance_km, p_fare_kes, 'in_progress')
  returning id into v_ride_id;
  return v_ride_id;
end;
$$;

create or replace function public.vuka_complete_passenger_ride(
  p_ride_id uuid,
  p_payment_method text,
  p_rating text
)
returns void
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
begin
  if p_payment_method not in ('Cash', 'M-Pesa') then raise exception 'Invalid payment method'; end if;
  if p_rating not in ('Good', 'Bad') then raise exception 'Invalid rating'; end if;

  update public.vuka_rides
  set status = 'completed', payment_method = p_payment_method,
      payment_confirmed = true, passenger_rating = p_rating, completed_at = now()
  where id = p_ride_id and passenger_user_id = auth.uid() and status = 'in_progress';
  if not found then raise exception 'Active ride not found'; end if;
end;
$$;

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
  if p_fare_kes <= 0 then raise exception 'Fare must be greater than zero'; end if;
  if p_payment_method not in ('Cash', 'M-Pesa') then raise exception 'Invalid payment method'; end if;

  select driver_id into v_driver_id
  from public.vuka_driver_profiles
  where user_id = auth.uid() and verification_status = 'active';
  if v_driver_id is null then raise exception 'Your VUKA driver profile is not active'; end if;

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
  if not exists (select 1 from public.vuka_profiles p join public.vuka_driver_profiles d on d.user_id = p.user_id where p.user_id = auth.uid() and p.role = 'driver' and d.verification_status = 'active') then
    raise exception 'An active VUKA driver profile is required';
  end if;
  if p_amount <= 0 then raise exception 'Amount must be greater than zero'; end if;
  if p_entry_type = 'income' and p_category <> 'other_income' then raise exception 'Invalid income category'; end if;
  if p_entry_type = 'expense' and p_category not in ('fuel','bike_rent','maintenance','food_airtime','other_expense') then
    raise exception 'Invalid expense category';
  end if;
  if p_entry_type not in ('income','expense') then raise exception 'Invalid entry type'; end if;

  insert into public.vuka_ledger_entries(user_id, entry_type, category, amount, note)
  values (auth.uid(), p_entry_type, p_category, p_amount, nullif(trim(coalesce(p_note,'')), ''))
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
  if p_goal_amount <= 0 then raise exception 'Savings goal must be greater than zero'; end if;
  if not exists (select 1 from public.vuka_profiles p join public.vuka_driver_profiles d on d.user_id = p.user_id where p.user_id = auth.uid() and p.role = 'driver' and d.verification_status = 'active') then
    raise exception 'An active VUKA driver profile is required';
  end if;
  insert into public.vuka_savings(user_id, goal_amount)
  values (auth.uid(), p_goal_amount)
  on conflict (user_id) do update set goal_amount = excluded.goal_amount, updated_at = now();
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
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_amount <= 0 then raise exception 'Savings amount must be greater than zero'; end if;
  if not exists (select 1 from public.vuka_profiles p join public.vuka_driver_profiles d on d.user_id = p.user_id where p.user_id = v_uid and p.role = 'driver' and d.verification_status = 'active') then
    raise exception 'An active VUKA driver profile is required';
  end if;

  insert into public.vuka_savings(user_id) values (v_uid) on conflict (user_id) do nothing;
  perform 1 from public.vuka_savings where user_id = v_uid for update;

  select
    coalesce(sum(amount) filter (where entry_type = 'income'), 0),
    coalesce(sum(amount) filter (where entry_type = 'expense'), 0),
    coalesce(sum(amount) filter (where entry_type = 'saving'), 0)
  into v_revenue, v_expenses, v_saved_today
  from public.vuka_ledger_entries
  where user_id = v_uid
    and (created_at at time zone 'Africa/Nairobi')::date = (now() at time zone 'Africa/Nairobi')::date;

  v_available := greatest(0, v_revenue - v_expenses - v_saved_today);
  if p_amount > v_available then raise exception 'Savings transfer exceeds today’s available net profit'; end if;

  update public.vuka_savings
  set balance = balance + p_amount, updated_at = now()
  where user_id = v_uid
  returning balance into v_balance;

  insert into public.vuka_ledger_entries(user_id, entry_type, category, amount, note)
  values (v_uid, 'saving', 'bike_savings', p_amount, 'Transfer to bike savings goal');

  return jsonb_build_object('balance', v_balance, 'available_today', v_available - p_amount);
end;
$$;

create or replace function public.vuka_delete_ledger_entry(p_entry_id uuid)
returns void
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_type text;
  v_amount numeric(12,2);
begin
  select entry_type, amount into v_type, v_amount
  from public.vuka_ledger_entries
  where id = p_entry_id and user_id = auth.uid()
  for update;
  if not found then raise exception 'Transaction not found'; end if;

  if v_type = 'saving' then
    update public.vuka_savings
    set balance = greatest(0, balance - v_amount), updated_at = now()
    where user_id = auth.uid();
  end if;

  delete from public.vuka_ledger_entries where id = p_entry_id and user_id = auth.uid();
end;
$$;

-- --------------------------------------------------------------------------
-- 5. ROW LEVEL SECURITY AND PRIVILEGES
-- --------------------------------------------------------------------------
grant usage on schema public to anon, authenticated;
alter table public.vuka_profiles enable row level security;
alter table public.vuka_stages enable row level security;
alter table public.vuka_driver_profiles enable row level security;
alter table public.vuka_rides enable row level security;
alter table public.vuka_ledger_entries enable row level security;
alter table public.vuka_savings enable row level security;

drop policy if exists vuka_profiles_read_own on public.vuka_profiles;
create policy vuka_profiles_read_own on public.vuka_profiles
for select to authenticated using (user_id = auth.uid());

drop policy if exists vuka_stages_read_chairman on public.vuka_stages;
create policy vuka_stages_read_chairman on public.vuka_stages
for select to authenticated using (chairman_id = auth.uid());

drop policy if exists vuka_driver_profiles_public_active on public.vuka_driver_profiles;
drop policy if exists "Public can read active VUKA drivers" on public.vuka_driver_profiles;

drop policy if exists vuka_driver_profiles_read_owner on public.vuka_driver_profiles;
create policy vuka_driver_profiles_read_owner on public.vuka_driver_profiles
for select to authenticated using (user_id = auth.uid());

drop policy if exists vuka_driver_profiles_read_chairman_stage on public.vuka_driver_profiles;
create policy vuka_driver_profiles_read_chairman_stage on public.vuka_driver_profiles
for select to authenticated using (
  stage_id in (select id from public.vuka_stages where chairman_id = auth.uid())
);

drop policy if exists vuka_rides_read_participants on public.vuka_rides;
create policy vuka_rides_read_participants on public.vuka_rides
for select to authenticated using (
  passenger_user_id = auth.uid()
  or driver_id in (select driver_id from public.vuka_driver_profiles where user_id = auth.uid())
  or driver_id in (
    select dp.driver_id
    from public.vuka_driver_profiles dp
    join public.vuka_stages s on s.id = dp.stage_id
    where s.chairman_id = auth.uid()
  )
);

drop policy if exists vuka_ledger_read_owner on public.vuka_ledger_entries;
create policy vuka_ledger_read_owner on public.vuka_ledger_entries
for select to authenticated using (user_id = auth.uid());

drop policy if exists vuka_savings_read_owner on public.vuka_savings;
create policy vuka_savings_read_owner on public.vuka_savings
for select to authenticated using (user_id = auth.uid());

revoke all on public.vuka_profiles from anon, authenticated;
revoke all on public.vuka_stages from anon, authenticated;
revoke all on public.vuka_driver_profiles from anon, authenticated;
revoke all on public.vuka_public_driver_registry from anon, authenticated;
revoke all on public.vuka_rides from anon, authenticated;
revoke all on public.vuka_ledger_entries from anon, authenticated;
revoke all on public.vuka_savings from anon, authenticated;

grant select on public.vuka_profiles to authenticated;
grant select on public.vuka_stages to authenticated;
grant select on public.vuka_driver_profiles to authenticated;
grant select on public.vuka_public_driver_registry to anon, authenticated;
grant select on public.vuka_rides to authenticated;
grant select on public.vuka_ledger_entries to authenticated;
grant select on public.vuka_savings to authenticated;

-- Do not expose internal trigger functions or RPCs to unauthenticated callers.
revoke all on function public.vuka_handle_new_auth_user() from public, anon, authenticated;
revoke all on function public.vuka_add_ride_income() from public, anon, authenticated;
revoke all on function public.vuka_update_settings(text, boolean) from public, anon;
revoke all on function public.vuka_create_stage(text, text) from public, anon;
revoke all on function public.vuka_register_driver(text, text) from public, anon;
revoke all on function public.vuka_add_stage_member(text, text) from public, anon;
revoke all on function public.vuka_update_member_status(text, text) from public, anon;
revoke all on function public.vuka_start_passenger_ride(text, text, text, numeric, numeric) from public, anon;
revoke all on function public.vuka_complete_passenger_ride(uuid, text, text) from public, anon;
revoke all on function public.vuka_record_driver_ride(numeric, text) from public, anon;
revoke all on function public.vuka_record_ledger_entry(text, text, numeric, text) from public, anon;
revoke all on function public.vuka_update_savings_goal(numeric) from public, anon;
revoke all on function public.vuka_transfer_to_savings(numeric) from public, anon;
revoke all on function public.vuka_delete_ledger_entry(uuid) from public, anon;

grant execute on function public.vuka_update_settings(text, boolean) to authenticated;
grant execute on function public.vuka_create_stage(text, text) to authenticated;
grant execute on function public.vuka_register_driver(text, text) to authenticated;
grant execute on function public.vuka_add_stage_member(text, text) to authenticated;
grant execute on function public.vuka_update_member_status(text, text) to authenticated;
grant execute on function public.vuka_start_passenger_ride(text, text, text, numeric, numeric) to authenticated;
grant execute on function public.vuka_complete_passenger_ride(uuid, text, text) to authenticated;
grant execute on function public.vuka_record_driver_ride(numeric, text) to authenticated;
grant execute on function public.vuka_record_ledger_entry(text, text, numeric, text) to authenticated;
grant execute on function public.vuka_update_savings_goal(numeric) to authenticated;
grant execute on function public.vuka_transfer_to_savings(numeric) to authenticated;
grant execute on function public.vuka_delete_ledger_entry(uuid) to authenticated;

-- --------------------------------------------------------------------------
-- 6. PUBLIC DEMONSTRATION DRIVER FOR PASSENGER QR TESTING
-- This profile is a demo and is not linked to an authenticated driver account.
-- Real drivers register through the app and are initially pending approval.
-- --------------------------------------------------------------------------
insert into public.vuka_driver_profiles
  (driver_id, user_id, full_name, bike_number, stage_id, stage_name,
   incident_free_rides, verification_status)
values
  ('VK-NBO-0842', null, 'David Kamau', 'KMFA 482X', null,
   'Westlands Main Stage', 412, 'active')
on conflict (driver_id) do update set
  full_name = excluded.full_name,
  bike_number = excluded.bike_number,
  stage_name = excluded.stage_name,
  incident_free_rides = excluded.incident_free_rides,
  verification_status = excluded.verification_status,
  updated_at = now();

notify pgrst, 'reload schema';

commit;

-- --------------------------------------------------------------------------
-- 7. POST-SETUP CHECKS
-- Run separately after the full script succeeds:
-- select driver_id, full_name, bike_number, stage_name, verification_status
-- from public.vuka_driver_profiles where driver_id = 'VK-NBO-0842';
--
-- CHAIRMAN PROMOTION (run manually in SQL Editor after the user registers):
-- update public.vuka_profiles
-- set role = 'chairman'
-- where email = lower('CHAIRMAN_EMAIL_HERE');
-- --------------------------------------------------------------------------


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
