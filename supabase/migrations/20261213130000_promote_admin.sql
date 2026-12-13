-- Admins promote an existing account (found by email) to administrator, the same flow the
-- Firebase build uses. The first administrator is set once in the dashboard (Table Editor →
-- profiles → role = admin); see docs/SUPABASE_BACKEND.md.

create or replace function private.op_promote_admin(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['admin']);
  v_email text := lower(btrim(coalesce(args ->> 'email', '')));
  p public.profiles;
begin
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    perform private.fail('INVALID_EMAIL', 422);
  end if;
  select * into p from public.profiles where lower(email) = v_email for update;
  if not found then perform private.fail('USER_NOT_FOUND', 404); end if;
  if p.role = 'admin' then perform private.fail('ALREADY_ADMIN', 409); end if;
  update public.profiles
  set role = 'admin', acting_as = null, created_by = coalesce(created_by, v.id), updated_at = now()
  where id = p.id;
  return jsonb_build_object('id', p.id, 'email', v_email);
end;
$$;

create or replace function public.api(op text, args jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  args := coalesce(args, '{}'::jsonb);
  -- The only operations open before signing in.
  if op = 'hasAdmin' then
    return to_jsonb(exists (select 1 from public.profiles where role = 'admin'));
  elsif op = 'phoneAvailable' then
    return to_jsonb(not exists (
      select 1 from public.profiles where phone = private.normalize_phone(args ->> 'phone')));
  end if;
  if auth.uid() is null then perform private.fail('UNAUTHENTICATED', 401); end if;
  return case op
    -- accounts
    when 'me' then private.op_me()
    when 'updateName' then private.op_update_name(args)
    when 'switchRole' then private.op_switch_role(args)
    when 'listUsers' then private.op_list_users(args)
    when 'setUserDisabled' then private.op_set_user_disabled(args)
    when 'promoteAdmin' then private.op_promote_admin(args)
    -- catalog
    when 'categories' then private.op_categories()
    when 'category' then private.op_category(args)
    when 'service' then private.op_service(args)
    when 'areas' then private.op_areas()
    when 'adminCatalog' then private.op_admin_catalog()
    when 'saveCategory' then private.op_save_category(args)
    when 'saveService' then private.op_save_service(args)
    when 'seedCatalog' then private.op_seed_catalog()
    -- customer requests
    when 'requestOptions' then private.op_request_options()
    when 'addresses' then private.op_addresses()
    when 'deleteAddress' then private.op_delete_address(args)
    when 'submitRequest' then private.op_submit_request(args)
    when 'listRequests' then private.op_list_requests(args)
    when 'getRequest' then private.op_get_request(args)
    when 'cancelRequest' then private.op_cancel_request(args)
    when 'decideQuote' then private.op_decide_quote(args)
    when 'rate' then private.op_rate(args)
    when 'reportProblem' then private.op_report_problem(args)
    -- technician
    when 'ownApplication' then private.op_own_application()
    when 'submitApplication' then private.op_submit_application(args)
    when 'offers' then private.op_offers()
    when 'respondToOffer' then private.op_respond_to_offer(args)
    when 'availability' then private.op_availability()
    when 'setAvailability' then private.op_set_availability(args)
    when 'jobs' then private.op_jobs(args)
    when 'advanceJob' then private.op_advance_job(args)
    when 'sendQuote' then private.op_send_quote(args)
    when 'earnings' then private.op_earnings()
    -- chat, notifications, media
    when 'messages' then private.op_messages(args)
    when 'sendMessage' then private.op_send_message(args)
    when 'notifications' then private.op_notifications()
    when 'markNotificationsRead' then private.op_mark_notifications_read()
    when 'registerMedia' then private.op_register_media(args)
    when 'removeMedia' then private.op_remove_media(args)
    when 'mediaPath' then private.op_media_path(args)
    -- administration
    when 'listApplications' then private.op_list_applications(args)
    when 'getApplication' then private.op_get_application(args)
    when 'decideApplication' then private.op_decide_application(args)
    when 'adminOverview' then private.op_admin_overview()
    when 'adminRequests' then private.op_admin_requests(args)
    when 'resolveProblem' then private.op_resolve_problem(args)
    when 'assignableTechnicians' then private.op_assignable_technicians(args)
    when 'assign' then private.op_assign(args)
    else private.fail('UNKNOWN_OPERATION', 404)
  end;
end;
$$;

revoke all on function public.api(text, jsonb) from public;
grant execute on function public.api(text, jsonb) to anon, authenticated;

revoke execute on function private.op_promote_admin(jsonb) from public, anon, authenticated;
