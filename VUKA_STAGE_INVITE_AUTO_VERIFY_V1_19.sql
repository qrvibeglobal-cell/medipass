-- ============================================================================
-- VUKA VER.1.0.19 — STAGE INVITE AUTO-VERIFICATION
-- A valid private Chairman invite code links the authenticated driver to the
-- stage roster and sets verification_status='active'. This is a stage-invite
-- verification rule, not a government identity check.
-- Requires the existing VUKA profiles, stages and driver profile tables.
-- Safe to re-run.
-- ============================================================================
begin;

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
  v_current_stage_id uuid;
  v_stage_id uuid;
  v_stage_name text;
  v_status text;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_invite_code is null or length(trim(p_invite_code)) not between 6 and 40 then
    raise exception 'Enter a valid stage invite code';
  end if;
  if not exists (select 1 from public.vuka_profiles where user_id=v_uid and role='driver') then
    raise exception 'A VUKA driver account is required';
  end if;

  select driver_id, stage_id into v_driver_id, v_current_stage_id
  from public.vuka_driver_profiles where user_id=v_uid for update;
  if v_driver_id is null then raise exception 'Complete driver registration before joining a stage'; end if;

  select id, stage_name into v_stage_id, v_stage_name
  from public.vuka_stages
  where upper(trim(invite_code))=upper(trim(p_invite_code))
  limit 1;
  if v_stage_id is null then raise exception 'Stage invite code was not found'; end if;
  if v_current_stage_id is not null and v_current_stage_id<>v_stage_id then
    raise exception 'This driver is already linked to another stage';
  end if;

  update public.vuka_driver_profiles
  set stage_id=v_stage_id,
      stage_name=v_stage_name,
      verification_status='active',
      updated_at=now()
  where user_id=v_uid
  returning verification_status into v_status;

  return jsonb_build_object(
    'driver_id',v_driver_id,
    'stage_id',v_stage_id,
    'stage_name',v_stage_name,
    'verification_status',v_status,
    'joined',true
  );
end;
$$;

revoke all on function public.vuka_join_driver_stage_by_invite_code(text) from public, anon;
grant execute on function public.vuka_join_driver_stage_by_invite_code(text) to authenticated;

notify pgrst, 'reload schema';
commit;
