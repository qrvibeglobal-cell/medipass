-- ============================================================================
-- VUKA VER.1.0.20 — DRIVER STAGE INVITE AUTO-VERIFICATION + ROSTER VISIBILITY
-- Run once in Supabase SQL Editor after the main VUKA schema migrations.
-- A valid Chairman invite code links the authenticated Driver to that stage
-- and sets the stage-invite verification status to active (VERIFIED).
-- This is not a government identity check.
-- ============================================================================

begin;

create index if not exists vuka_driver_profiles_stage_id_idx
  on public.vuka_driver_profiles(stage_id);

create or replace function public.vuka_join_driver_stage_by_invite_code(
  p_invite_code text
)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_driver_id text;
  v_existing_stage_id uuid;
  v_stage_id uuid;
  v_stage_name text;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  if p_invite_code is null
     or length(trim(p_invite_code)) not between 6 and 40 then
    raise exception 'Enter a valid stage invite code';
  end if;

  if not exists (
    select 1
    from public.vuka_profiles
    where user_id = v_uid
      and role = 'driver'
  ) then
    raise exception 'A VUKA driver account is required';
  end if;

  select driver_id, stage_id
    into v_driver_id, v_existing_stage_id
  from public.vuka_driver_profiles
  where user_id = v_uid
  for update;

  if v_driver_id is null then
    raise exception 'Complete driver registration before joining a stage';
  end if;

  select id, stage_name
    into v_stage_id, v_stage_name
  from public.vuka_stages
  where upper(trim(invite_code)) = upper(trim(p_invite_code))
  limit 1;

  if v_stage_id is null then
    raise exception 'Stage invite code was not found';
  end if;

  if v_existing_stage_id is not null
     and v_existing_stage_id <> v_stage_id then
    raise exception 'This driver is already linked to another stage';
  end if;

  update public.vuka_driver_profiles
  set
    stage_id = v_stage_id,
    stage_name = v_stage_name,
    verification_status = 'active',
    updated_at = now()
  where user_id = v_uid
  returning driver_id into v_driver_id;

  return jsonb_build_object(
    'driver_id', v_driver_id,
    'stage_id', v_stage_id,
    'stage_name', v_stage_name,
    'verification_status', 'active',
    'joined', true,
    'attached_to_stage_roster', true
  );
end;
$$;

revoke all on function public.vuka_join_driver_stage_by_invite_code(text)
  from public, anon;
grant execute on function public.vuka_join_driver_stage_by_invite_code(text)
  to authenticated;

-- Ensure the Lead roster can read its stage's driver rows under RLS.
-- Existing policies are left intact; this adds a narrowly scoped read policy.
alter table public.vuka_driver_profiles enable row level security;

drop policy if exists vuka_driver_profiles_read_chairman_stage on public.vuka_driver_profiles;
create policy vuka_driver_profiles_read_chairman_stage
on public.vuka_driver_profiles
for select
to authenticated
using (
  stage_id in (
    select id from public.vuka_stages where chairman_id = auth.uid()
  )
  or user_id = auth.uid()
);

notify pgrst, 'reload schema';

commit;
