-- The app's server API: `select public.api(op, args)` (supabase.rpc('api', ...)).
--
-- Every operation runs in one transaction as the database owner, after checking the caller's
-- account and acting role from the verified JWT (auth.uid()). Answers use the JSON shapes the
-- Flutter models parse. Failures raise a stable error code (see private.fail).

-- ---------------------------------------------------------------------------------------------
-- Business rules (approved by the product owner; same values the local app used).

create or replace function private.rule(p_key text)
returns int
language sql
immutable
set search_path = ''
as $$
  select case p_key
    when 'offer_minutes' then 15
    when 'commission_percent' then 10
    when 'max_photos' then 5
    when 'max_photo_bytes' then 5 * 1024 * 1024
    when 'max_open_requests' then 5
    when 'schedule_lead_minutes' then 120
    when 'schedule_days_ahead' then 7
    when 'max_documents' then 5
  end
$$;

-- ---------------------------------------------------------------------------------------------
-- The caller

create type private.viewer as (id uuid, role text, account_role text);

create or replace function private.viewer(p_roles text[] default null)
returns private.viewer
language plpgsql
stable
set search_path = ''
as $$
declare
  v_p public.profiles;
  v private.viewer;
begin
  if auth.uid() is null then perform private.fail('UNAUTHENTICATED', 401); end if;
  select * into v_p from public.profiles where id = auth.uid();
  if not found then perform private.fail('UNAUTHENTICATED', 401); end if;
  if v_p.disabled then perform private.fail('ACCOUNT_DISABLED', 403); end if;
  v.id := v_p.id;
  v.account_role := v_p.role;
  v.role := case
    when v_p.role in ('customer', 'technician') and v_p.acting_as in ('customer', 'technician')
      then v_p.acting_as
    else v_p.role
  end;
  if p_roles is not null and not (v.role = any (p_roles)) then
    perform private.fail('FORBIDDEN', 403);
  end if;
  return v;
end;
$$;

-- A technician an administrator approved (and has not suspended).
create or replace function private.approved_technician()
returns private.viewer
language plpgsql
stable
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['technician']);
begin
  if not exists (
    select 1 from public.technician_applications where user_id = v.id and status = 'approved'
  ) then
    perform private.fail('TECHNICIAN_NOT_APPROVED', 403);
  end if;
  return v;
end;
$$;

create or replace function private.valid_name(p_name text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v text := btrim(coalesce(p_name, ''));
begin
  if char_length(v) not between 2 and 80 then perform private.fail('VALIDATION_FAILED'); end if;
  return v;
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- JSON views

create or replace function private.user_json(v private.viewer)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
      'id', p.id, 'phone', p.phone, 'email', p.email, 'name', p.name,
      'role', v.role, 'accountRole', v.account_role,
      'roles', case when v.account_role in ('customer', 'technician')
                 then '["customer","technician"]'::jsonb
                 else jsonb_build_array(v.account_role) end)
    || case when v.role = 'technician'
         then jsonb_build_object('technicianStatus', coalesce(
           (select a.status from public.technician_applications a where a.user_id = p.id),
           'not_submitted'))
         else '{}'::jsonb end
  from public.profiles p
  where p.id = v.id
$$;

create or replace function private.area_json(p_id text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object('id', a.id, 'slug', a.slug, 'name', a.name)
  from public.areas a where a.id = p_id
$$;

create or replace function private.category_json(c public.categories)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id', c.id, 'slug', c.slug, 'name', c.name, 'description', c.description,
    'iconKey', c.icon_key,
    'serviceCount', (select count(*) from public.services s where s.category_id = c.id and s.active))
$$;

create or replace function private.service_summary(s public.services)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object('id', s.id, 'slug', s.slug, 'name', s.name, 'pricing', s.pricing)
$$;

create or replace function private.summary_json(r public.requests)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
      'id', r.id, 'reference', r.reference, 'status', r.status,
      'service', jsonb_build_object(
        'id', s.id, 'slug', s.slug, 'name', s.name,
        'category', jsonb_build_object('name', c.name)),
      'area', private.area_json(r.area_id),
      'schedule', r.schedule,
      'photoCount', coalesce(cardinality(r.photo_ids), 0),
      'submittedAt', private.iso(r.submitted_at))
    || case when r.problem ->> 'status' = 'open' then '{"problemOpen":true}'::jsonb else '{}'::jsonb end
  from public.services s
  join public.categories c on c.id = s.category_id
  where s.id = r.service_id
$$;

create or replace function private.rating_of(p_technician uuid, out avg double precision, out n int)
language sql
stable
set search_path = ''
as $$
  select avg((rating ->> 'stars')::int)::double precision, count(*)::int
  from public.requests
  where technician_id = p_technician and rating is not null
$$;

create or replace function private.person_json(p_id uuid, p_with_rating boolean default false)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
      'id', p.id,
      'name', coalesce(a.full_name, p.name, ''),
      'phone', p.phone,
      'ratingCount', case when p_with_rating then st.n else 0 end)
    || case when p_with_rating and st.n > 0 then jsonb_build_object('rating', st.avg) else '{}'::jsonb end
  from public.profiles p
  left join public.technician_applications a on a.user_id = p.id
  cross join lateral private.rating_of(p.id) st
  where p.id = p_id
$$;

create or replace function private.offer_json(o public.offers)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object('id', o.id, 'status', o.status, 'expiresAt', private.iso(o.expires_at))
$$;

create or replace function private.pending_offer(p_request uuid, p_technician uuid)
returns public.offers
language sql
stable
set search_path = ''
as $$
  select * from public.offers
  where request_id = p_request and technician_id = p_technician and status = 'pending'
$$;

-- Full request as [v] may see it. An offered (not yet assigned) technician sees the area, but
-- not the exact address or the customer.
create or replace function private.detail_json(r public.requests, v private.viewer)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_offer public.offers;
  v_hidden boolean;
  v_out jsonb;
begin
  if v.role = 'technician' then
    v_offer := private.pending_offer(r.id, v.id);
  end if;
  v_hidden := v_offer.id is not null and r.technician_id is distinct from v.id;
  v_out := private.summary_json(r) || jsonb_build_object(
    'description', r.description,
    'photos', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id) order by x.n), '[]'::jsonb)
               from unnest(r.photo_ids) with ordinality as x(id, n)),
    'location', jsonb_build_object(
        'area', private.area_json(r.area_id),
        'details', case when v_hidden then '' else r.details end,
        'landmark', case when v_hidden then null else r.landmark end)
      || case when not v_hidden and r.lat is not null
           then jsonb_build_object('coordinates',
                  jsonb_build_object('latitude', r.lat, 'longitude', r.lng))
           else '{}'::jsonb end,
    'pricing', (select s.pricing from public.services s where s.id = r.service_id),
    'fees', '{"inspectionFee":null}'::jsonb,
    'timeline', r.timeline,
    'quote', r.quote,
    'payment', r.payment,
    'rating', r.rating,
    'cancelReason', r.cancel_reason,
    'problem', r.problem);
  if v.role <> 'customer' and not v_hidden then
    v_out := v_out || jsonb_build_object('customer', private.person_json(r.customer_id));
  end if;
  if r.technician_id is not null then
    v_out := v_out || jsonb_build_object('technician', private.person_json(r.technician_id, true));
  end if;
  if v_offer.id is not null then
    v_out := v_out || jsonb_build_object('offer', private.offer_json(v_offer));
  end if;
  return v_out;
end;
$$;

create or replace function private.can_see(r public.requests, v private.viewer)
returns boolean
language sql
stable
set search_path = ''
as $$
  select case v.role
    when 'admin' then true
    when 'customer' then r.customer_id = v.id
    when 'technician' then r.technician_id = v.id or private.pending_offer(r.id, v.id) is not null
    else false
  end
$$;

-- The request [p_id] if [v] may see it (locked for update when [p_lock]).
create or replace function private.require_request(p_id text, v private.viewer, p_lock boolean default false)
returns public.requests
language plpgsql
set search_path = ''
as $$
declare
  r public.requests;
begin
  if p_lock then
    select * into r from public.requests where id = private.to_uuid(p_id) for update;
  else
    select * into r from public.requests where id = private.to_uuid(p_id);
  end if;
  if r.id is null or not private.can_see(r, v) then
    perform private.fail('REQUEST_NOT_FOUND', 404);
  end if;
  return r;
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Writes shared by operations

create or replace function private.set_status(p_request uuid, p_status text, p_note text default null)
returns public.requests
language sql
set search_path = ''
as $$
  update public.requests
  set status = p_status,
      timeline = timeline || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
        'status', p_status, 'at', private.iso(now()), 'note', p_note)))
  where id = p_request
  returning *
$$;

-- Which role a notice is for, so a two-role account sees each notice in the role it concerns.
create or replace function private.notify(
  p_user uuid, p_type text, p_request uuid default null, p_application uuid default null)
returns void
language sql
set search_path = ''
as $$
  insert into public.notifications (user_id, audience, type, request_id, reference, application_id)
  select p_user,
         case
           when p.role = 'admin' then 'admin'
           when r.customer_id = p_user then 'customer'
           else 'technician'
         end,
         p_type, p_request, r.reference, p_application
  from public.profiles p
  left join public.requests r on r.id = p_request
  where p.id = p_user
$$;

create or replace function private.notify_admins(
  p_type text, p_request uuid default null, p_application uuid default null)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_admin uuid;
begin
  for v_admin in select id from public.profiles where role = 'admin' and not disabled loop
    perform private.notify(v_admin, p_type, p_request, p_application);
  end loop;
end;
$$;

-- Approved, available, enabled technicians who cover the request's category and area (never
-- the customer), best rated first (no rating counts as 4.0).
create or replace function private.eligible_technicians(r public.requests)
returns setof uuid
language sql
stable
set search_path = ''
as $$
  select a.user_id
  from public.technician_applications a
  join public.profiles p on p.id = a.user_id and not p.disabled
  join public.services s on s.id = r.service_id
  where a.status = 'approved'
    and a.available
    and a.user_id <> r.customer_id
    and s.category_id = any (a.specialty_ids)
    and r.area_id = any (a.area_ids)
  order by coalesce((private.rating_of(a.user_id)).avg, 4.0) desc, a.submitted_at
$$;

-- Real-time matching: every eligible technician gets an offer at once (they see it live); the
-- first to accept wins (op_respond_to_offer). With nobody eligible it goes to operations.
create or replace function private.dispatch(p_request uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  r public.requests;
  v_tech uuid;
  v_any boolean := false;
begin
  select * into r from public.requests where id = p_request;
  for v_tech in select private.eligible_technicians(r) loop
    insert into public.offers (request_id, technician_id, expires_at)
    values (r.id, v_tech, now() + make_interval(mins => private.rule('offer_minutes')));
    perform private.notify(v_tech, 'new_offer', r.id);
    v_any := true;
  end loop;
  if not v_any then
    perform private.set_status(r.id, 'unmatched');
    perform private.notify_admins('request_unmatched', r.id);
  end if;
end;
$$;

create or replace function private.close_offers(p_request uuid, p_status text)
returns void
language sql
set search_path = ''
as $$
  update public.offers set status = p_status where request_id = p_request and status = 'pending'
$$;

-- A submitted request with no pending offer left goes to operations as `unmatched`.
create or replace function private.fall_back_if_no_offers(p_request uuid)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from public.requests where id = p_request and status = 'submitted')
     and not exists (select 1 from public.offers where request_id = p_request and status = 'pending') then
    perform private.set_status(p_request, 'unmatched');
    perform private.notify_admins('request_unmatched', p_request);
  end if;
end;
$$;

-- Hands back a technician's pending offers (going unavailable, or suspended).
create or replace function private.withdraw_offers(p_technician uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_request uuid;
begin
  for v_request in
    select request_id from public.offers where technician_id = p_technician and status = 'pending'
    order by request_id
  loop
    perform 1 from public.requests where id = v_request for update;
    update public.offers set status = 'declined'
    where request_id = v_request and technician_id = p_technician and status = 'pending';
    perform private.fall_back_if_no_offers(v_request);
  end loop;
end;
$$;

-- Expires lapsed offers; a request whose offers all lapsed falls back to operations. Runs every
-- minute (pg_cron) and cheaply before reads, so nothing waits on a stale offer.
create or replace function private.sweep_offers()
returns int
language plpgsql
set search_path = ''
as $$
declare
  v_request uuid;
  v_count int := 0;
  v_n int;
begin
  for v_request in
    select distinct request_id from public.offers where status = 'pending' and expires_at <= now()
  loop
    -- Lock the request first (the same order every operation uses); skip if busy.
    perform 1 from public.requests where id = v_request for update skip locked;
    if not found then continue; end if;
    update public.offers set status = 'expired'
    where request_id = v_request and status = 'pending' and expires_at <= now();
    get diagnostics v_n = row_count;
    v_count := v_count + v_n;
    perform private.fall_back_if_no_offers(v_request);
  end loop;
  return v_count;
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Accounts

create or replace function private.op_me()
returns jsonb language sql set search_path = '' as $$ select private.user_json(private.viewer()) $$;

create or replace function private.op_update_name(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer();
begin
  update public.profiles set name = private.valid_name(args ->> 'name'), updated_at = now()
  where id = v.id;
  return private.user_json(v);
end;
$$;

create or replace function private.op_switch_role(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer();
  v_role text := args ->> 'role';
begin
  if v.account_role not in ('customer', 'technician') or v_role is null
     or v_role not in ('customer', 'technician') then
    perform private.fail('FORBIDDEN', 403);
  end if;
  update public.profiles
  set acting_as = nullif(v_role, v.account_role), updated_at = now()
  where id = v.id;
  return private.user_json(private.viewer());
end;
$$;

create or replace function private.op_list_users(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
begin
  perform private.viewer(array['admin']);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', p.id, 'name', p.name, 'phone', p.phone, 'email', p.email, 'role', p.role,
      'disabled', p.disabled, 'createdAt', private.iso(p.created_at)) order by p.created_at desc)
    from public.profiles p
    where p.role = coalesce(args ->> 'role', 'customer')), '[]'::jsonb);
end;
$$;

-- Disables or re-enables an account: refused by the API at once, and blocked from signing in
-- or refreshing its session in Supabase Auth.
create or replace function private.op_set_user_disabled(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['admin']);
  v_id uuid := private.to_uuid(args ->> 'userId');
  v_disabled boolean := coalesce((args ->> 'disabled')::boolean, false);
  v_role text;
begin
  if v_id = v.id then perform private.fail('FORBIDDEN', 403); end if;
  select role into v_role from public.profiles where id = v_id;
  if v_role is null then perform private.fail('NOT_FOUND', 404); end if;
  if v_role = 'admin' then perform private.fail('FORBIDDEN', 403); end if;
  update public.profiles set disabled = v_disabled, updated_at = now() where id = v_id;
  update auth.users
  set banned_until = case when v_disabled then 'infinity'::timestamptz else null end
  where id = v_id;
  if v_disabled then
    delete from auth.sessions where user_id = v_id;
    perform private.withdraw_offers(v_id);
  end if;
  return jsonb_build_object('id', v_id, 'disabled', v_disabled);
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Catalog

create or replace function private.op_categories()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(private.category_json(c) order by c.sort_order, c.slug), '[]'::jsonb)
  from public.categories c where c.active
$$;

create or replace function private.op_category(args jsonb)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  c public.categories;
begin
  select * into c from public.categories where slug = args ->> 'slug' and active;
  if c.id is null then perform private.fail('CATEGORY_NOT_FOUND', 404); end if;
  return private.category_json(c) || jsonb_build_object('services', (
    select coalesce(jsonb_agg(private.service_summary(s) order by s.slug), '[]'::jsonb)
    from public.services s where s.category_id = c.id and s.active));
end;
$$;

create or replace function private.op_service(args jsonb)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  s public.services;
  c public.categories;
begin
  select * into s from public.services where slug = args ->> 'slug' and active;
  if s.id is null then perform private.fail('SERVICE_NOT_FOUND', 404); end if;
  select * into c from public.categories where id = s.category_id;
  return private.service_summary(s) || jsonb_build_object(
    'description', s.description,
    'category', jsonb_build_object('slug', c.slug, 'name', c.name));
end;
$$;

create or replace function private.op_areas()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(private.area_json(a.id) order by a.sort_order, a.slug), '[]'::jsonb)
  from public.areas a where a.active
$$;

create or replace function private.op_admin_catalog()
returns jsonb
language plpgsql
set search_path = ''
as $$
begin
  perform private.viewer(array['admin']);
  return jsonb_build_object(
    'categories', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', c.id, 'slug', c.slug, 'name', c.name, 'description', c.description,
        'iconKey', c.icon_key, 'sortOrder', c.sort_order, 'active', c.active)
        order by c.sort_order, c.slug), '[]'::jsonb) from public.categories c),
    'services', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', s.id, 'slug', s.slug, 'categoryId', s.category_id, 'name', s.name,
        'description', s.description, 'pricing', s.pricing, 'active', s.active)
        order by s.slug), '[]'::jsonb) from public.services s));
end;
$$;

create or replace function private.valid_text(p jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_ar text := btrim(coalesce(p ->> 'ar', ''));
  v_en text := btrim(coalesce(p ->> 'en', ''));
begin
  if v_ar = '' or v_en = '' or char_length(v_ar) > 120 or char_length(v_en) > 120 then
    perform private.fail('VALIDATION_FAILED');
  end if;
  return jsonb_build_object('ar', v_ar, 'en', v_en);
end;
$$;

create or replace function private.valid_slug(p text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v text := btrim(coalesce(p, ''));
begin
  if v !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or char_length(v) > 60 then
    perform private.fail('VALIDATION_FAILED');
  end if;
  return v;
end;
$$;

create or replace function private.op_save_category(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_id text := nullif(args ->> 'id', '');
  v_slug text := private.valid_slug(args ->> 'slug');
  v_name jsonb := private.valid_text(args -> 'name');
  v_desc jsonb := private.valid_text(args -> 'description');
begin
  perform private.viewer(array['admin']);
  if exists (select 1 from public.categories where slug = v_slug and id is distinct from v_id) then
    perform private.fail('SLUG_TAKEN', 409);
  end if;
  if v_id is null then
    v_id := 'cat-' || v_slug;
    insert into public.categories (id, slug, name, description, icon_key, sort_order, active)
    values (v_id, v_slug, v_name, v_desc, coalesce(args ->> 'iconKey', v_slug),
            coalesce((args ->> 'sortOrder')::int, 99), coalesce((args ->> 'active')::boolean, true));
  else
    update public.categories
    set slug = v_slug, name = v_name, description = v_desc,
        icon_key = coalesce(args ->> 'iconKey', icon_key),
        sort_order = coalesce((args ->> 'sortOrder')::int, sort_order),
        active = coalesce((args ->> 'active')::boolean, true), updated_at = now()
    where id = v_id;
    if not found then perform private.fail('CATEGORY_NOT_FOUND', 404); end if;
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;

create or replace function private.op_save_service(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_id text := nullif(args ->> 'id', '');
  v_slug text := private.valid_slug(args ->> 'slug');
  v_name jsonb := private.valid_text(args -> 'name');
  v_desc jsonb := private.valid_text(args -> 'description');
  v_category text := args ->> 'categoryId';
  v_min int := (args ->> 'minEgp')::int;
  v_max int := (args ->> 'maxEgp')::int;
  v_pricing jsonb;
begin
  perform private.viewer(array['admin']);
  if not exists (select 1 from public.categories where id = v_category) then
    perform private.fail('CATEGORY_NOT_FOUND', 404);
  end if;
  if (v_min is null) <> (v_max is null) or (v_min is not null and (v_min <= 0 or v_max < v_min)) then
    perform private.fail('VALIDATION_FAILED');
  end if;
  v_pricing := case when v_min is null
    then '{"type":"inspection_required","currency":"EGP"}'::jsonb
    else jsonb_build_object('type', 'indicative', 'minMinor', v_min * 100,
                            'maxMinor', v_max * 100, 'currency', 'EGP') end;
  if exists (select 1 from public.services where slug = v_slug and id is distinct from v_id) then
    perform private.fail('SLUG_TAKEN', 409);
  end if;
  if v_id is null then
    v_id := 'svc-' || v_slug;
    insert into public.services (id, slug, category_id, name, description, pricing, active)
    values (v_id, v_slug, v_category, v_name, v_desc, v_pricing,
            coalesce((args ->> 'active')::boolean, true));
  else
    update public.services
    set slug = v_slug, category_id = v_category, name = v_name, description = v_desc,
        pricing = v_pricing, active = coalesce((args ->> 'active')::boolean, true),
        updated_at = now()
    where id = v_id;
    if not found then perform private.fail('SERVICE_NOT_FOUND', 404); end if;
  end if;
  return jsonb_build_object('id', v_id);
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Customer requests

-- Bookable windows (Cairo time) from today through the horizon, after the lead time.
create or replace function private.slots()
returns jsonb
language sql
stable
set search_path = ''
as $$
  with today as (select (now() at time zone 'Africa/Cairo')::date as d),
  windows(from_min, to_min) as (values (540, 720), (720, 900), (900, 1080), (1080, 1260)),
  s as (
    select ((t.d + n) + make_interval(mins => w.from_min)) at time zone 'Africa/Cairo' as f,
           ((t.d + n) + make_interval(mins => w.to_min)) at time zone 'Africa/Cairo' as e
    from today t
    cross join generate_series(0, private.rule('schedule_days_ahead')) n
    cross join windows w)
  select coalesce(jsonb_agg(jsonb_build_object('from', private.iso(f), 'to', private.iso(e)) order by f),
                  '[]'::jsonb)
  from s
  where f >= now() + make_interval(mins => private.rule('schedule_lead_minutes'))
$$;

create or replace function private.op_request_options()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'description', jsonb_build_object('minLength', 10, 'maxLength', 1000),
    'photos', jsonb_build_object('max', private.rule('max_photos'),
                                 'maxBytes', private.rule('max_photo_bytes'),
                                 'uploadsAvailable', true),
    'schedule', jsonb_build_object('asapAvailable', true, 'slots', private.slots()),
    'fees', jsonb_build_object('inspectionFee', null),
    'areas', private.op_areas())
$$;

create or replace function private.address_json(a public.addresses)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
      'id', a.id, 'label', a.label, 'area', private.area_json(a.area_id),
      'details', a.details, 'landmark', a.landmark)
    || case when a.lat is not null
         then jsonb_build_object('location', jsonb_build_object('latitude', a.lat, 'longitude', a.lng))
         else '{}'::jsonb end
$$;

create or replace function private.op_addresses()
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['customer']);
begin
  return coalesce((
    select jsonb_agg(private.address_json(a) order by a.created_at)
    from public.addresses a
    join public.areas ar on ar.id = a.area_id and ar.active
    where a.user_id = v.id), '[]'::jsonb);
end;
$$;

create or replace function private.op_delete_address(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['customer']);
begin
  delete from public.addresses where id = private.to_uuid(args ->> 'id') and user_id = v.id;
  if not found then perform private.fail('ADDRESS_NOT_FOUND', 404); end if;
  return null;
end;
$$;

create or replace function private.new_reference()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_alphabet constant text := '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  v_code text;
  v_ref text;
begin
  loop
    v_code := '';
    for i in 1..5 loop
      v_code := v_code || substr(v_alphabet, 1 + floor(random() * 32)::int, 1);
    end loop;
    v_ref := 'SN-' || to_char(now() at time zone 'Africa/Cairo', 'YYMMDD') || '-' || v_code;
    exit when not exists (select 1 from public.requests where reference = v_ref);
  end loop;
  return v_ref;
end;
$$;

-- Creates the request and offers it to every eligible technician, in one transaction.
-- Idempotent per (account, key): a retry returns the original request.
create or replace function private.op_submit_request(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['customer']);
  v_body jsonb := coalesce(args -> 'body', '{}'::jsonb);
  v_key text := args ->> 'idempotencyKey';
  v_existing uuid;
  v_service public.services;
  v_description text := btrim(coalesce(v_body ->> 'description', ''));
  v_photo_ids uuid[] := '{}';
  v_item jsonb;
  v_photo uuid;
  v_addr jsonb;
  v_area text;
  v_details text;
  v_landmark text;
  v_label text;
  v_lat double precision;
  v_lng double precision;
  v_schedule jsonb := coalesce(v_body -> 'schedule', '{}'::jsonb);
  v_from timestamptz;
  v_to timestamptz;
  r public.requests;
begin
  if v_key is null or char_length(v_key) not between 1 and 100 then
    perform private.fail('VALIDATION_FAILED');
  end if;
  -- One submission at a time per customer, so the open-request limit and idempotency hold.
  perform pg_advisory_xact_lock(hashtext('sianetak:submit:' || v.id::text));
  select request_id into v_existing from public.idempotency_keys where user_id = v.id and key = v_key;
  if v_existing is not null then
    select * into r from public.requests where id = v_existing;
    return private.detail_json(r, v);
  end if;

  select * into v_service from public.services where id = v_body ->> 'serviceId' and active;
  if v_service.id is null then perform private.fail('SERVICE_NOT_AVAILABLE', 422); end if;
  if char_length(v_description) not between 10 and 1000 then perform private.fail('VALIDATION_FAILED'); end if;

  if (select count(*) from public.requests
      where customer_id = v.id and status not in ('completed', 'cancelled'))
     >= private.rule('max_open_requests') then
    perform private.fail('TOO_MANY_OPEN_REQUESTS', 409);
  end if;

  if jsonb_typeof(v_body -> 'photoIds') = 'array' then
    if jsonb_array_length(v_body -> 'photoIds') > private.rule('max_photos') then
      perform private.fail('MEDIA_TOO_MANY', 422);
    end if;
    for v_item in select value from jsonb_array_elements(v_body -> 'photoIds') loop
      v_photo := private.to_uuid(v_item #>> '{}');
      if v_photo is null or v_photo = any (v_photo_ids) or not exists (
        select 1 from public.media
        where id = v_photo and owner_id = v.id and not attached and purpose = 'request_photo'
      ) then
        perform private.fail('MEDIA_INVALID', 422);
      end if;
      v_photo_ids := v_photo_ids || v_photo;
    end loop;
  end if;

  if v_body ? 'addressId' then
    select area_id, details, landmark, label, lat, lng
      into v_area, v_details, v_landmark, v_label, v_lat, v_lng
    from public.addresses
    where id = private.to_uuid(v_body ->> 'addressId') and user_id = v.id;
    if v_area is null then perform private.fail('ADDRESS_NOT_FOUND', 404); end if;
  elsif jsonb_typeof(v_body -> 'address') = 'object' then
    v_addr := v_body -> 'address';
    v_area := v_addr ->> 'areaId';
    v_details := btrim(coalesce(v_addr ->> 'details', ''));
    v_landmark := nullif(btrim(coalesce(v_addr ->> 'landmark', '')), '');
    v_label := nullif(btrim(coalesce(v_addr ->> 'label', '')), '');
    v_lat := (v_addr ->> 'latitude')::double precision;
    v_lng := (v_addr ->> 'longitude')::double precision;
    if char_length(v_details) not between 5 and 500 then perform private.fail('VALIDATION_FAILED'); end if;
    if (v_lat is null) <> (v_lng is null) or abs(v_lat) > 90 or abs(v_lng) > 180 then
      perform private.fail('VALIDATION_FAILED');
    end if;
  else
    perform private.fail('LOCATION_REQUIRED');
  end if;
  if not exists (select 1 from public.areas where id = v_area and active) then
    perform private.fail('AREA_NOT_AVAILABLE', 422);
  end if;

  if v_schedule ->> 'type' = 'scheduled' then
    begin
      v_from := (v_schedule ->> 'from')::timestamptz;
      v_to := (v_schedule ->> 'to')::timestamptz;
    exception when others then
      perform private.fail('INVALID_SCHEDULE');
    end;
    if v_from is null or v_to is null or v_from < now() or v_to <= v_from then
      perform private.fail('INVALID_SCHEDULE');
    end if;
    v_schedule := jsonb_build_object('type', 'scheduled', 'from', private.iso(v_from), 'to', private.iso(v_to));
  elsif v_schedule ->> 'type' = 'asap' then
    v_schedule := '{"type":"asap"}'::jsonb;
  else
    perform private.fail('VALIDATION_FAILED');
  end if;

  if v_addr is not null and coalesce((v_body ->> 'saveAddress')::boolean, false) then
    insert into public.addresses (user_id, label, area_id, details, landmark, lat, lng)
    values (v.id, v_label, v_area, v_details, v_landmark, v_lat, v_lng);
  end if;
  update public.media set attached = true where id = any (v_photo_ids);

  insert into public.requests (
    reference, customer_id, service_id, description, photo_ids, area_id, details, landmark,
    lat, lng, schedule, timeline)
  values (
    private.new_reference(), v.id, v_service.id, v_description, v_photo_ids, v_area, v_details,
    v_landmark, v_lat, v_lng, v_schedule,
    jsonb_build_array(jsonb_build_object('status', 'submitted', 'at', private.iso(now()))))
  returning * into r;
  insert into public.idempotency_keys (user_id, key, request_id) values (v.id, v_key, r.id);

  perform private.dispatch(r.id);
  select * into r from public.requests where id = r.id;
  return private.detail_json(r, v);
end;
$$;

create or replace function private.op_list_requests(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['customer']);
  v_start int := coalesce(nullif(args ->> 'cursor', '')::int, 0);
  v_items jsonb;
  v_total int;
begin
  perform private.sweep_offers();
  select count(*) into v_total from public.requests where customer_id = v.id;
  select coalesce(jsonb_agg(private.summary_json(r) order by r.submitted_at desc), '[]'::jsonb)
    into v_items
  from (select * from public.requests where customer_id = v.id
        order by submitted_at desc offset v_start limit 20) r;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_start + 20 < v_total then (v_start + 20)::text end);
end;
$$;

create or replace function private.op_get_request(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer();
begin
  perform private.sweep_offers();
  return private.detail_json(private.require_request(args ->> 'id', v), v);
end;
$$;

create or replace function private.op_cancel_request(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['customer', 'admin']);
  r public.requests := private.require_request(args ->> 'id', v, true);
  v_reason text := btrim(coalesce(args ->> 'reason', ''));
begin
  if r.status not in ('submitted', 'unmatched', 'assigned', 'en_route', 'arrived', 'quoted', 'quote_rejected') then
    perform private.fail('REQUEST_STATE_CONFLICT', 409);
  end if;
  if char_length(v_reason) not between 1 and 500 then perform private.fail('VALIDATION_FAILED'); end if;
  update public.requests set cancel_reason = v_reason where id = r.id;
  r := private.set_status(r.id, 'cancelled', case when v.role = 'admin' then 'admin' else 'customer' end);
  perform private.close_offers(r.id, 'taken');
  if r.technician_id is not null then
    perform private.notify(r.technician_id, 'request_cancelled', r.id);
  end if;
  if v.role = 'admin' then
    perform private.notify(r.customer_id, 'request_cancelled', r.id);
  end if;
  return private.detail_json(r, v);
end;
$$;

create or replace function private.op_decide_quote(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['customer']);
  r public.requests := private.require_request(args ->> 'id', v, true);
  v_approve boolean := coalesce((args ->> 'approve')::boolean, false);
begin
  if r.status <> 'quoted' or r.quote is null then perform private.fail('REQUEST_STATE_CONFLICT', 409); end if;
  update public.requests
  set quote = quote || jsonb_build_object('status', case when v_approve then 'approved' else 'rejected' end)
  where id = r.id;
  r := private.set_status(r.id, case when v_approve then 'in_progress' else 'quote_rejected' end);
  perform private.notify(r.technician_id, case when v_approve then 'quote_approved' else 'quote_rejected' end, r.id);
  return private.detail_json(r, v);
end;
$$;

create or replace function private.op_rate(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['customer']);
  r public.requests := private.require_request(args ->> 'id', v, true);
  v_stars int;
  v_comment text := nullif(btrim(coalesce(args ->> 'comment', '')), '');
begin
  begin
    v_stars := (args ->> 'stars')::int;
  exception when others then
    perform private.fail('VALIDATION_FAILED');
  end;
  if r.status <> 'completed' or r.rating is not null then perform private.fail('REQUEST_STATE_CONFLICT', 409); end if;
  if v_stars is null or v_stars not between 1 and 5 or char_length(coalesce(v_comment, '')) > 500 then
    perform private.fail('VALIDATION_FAILED');
  end if;
  update public.requests
  set rating = jsonb_strip_nulls(jsonb_build_object('stars', v_stars, 'comment', v_comment, 'at', private.iso(now())))
  where id = r.id
  returning * into r;
  perform private.notify(r.technician_id, 'rated', r.id);
  return private.detail_json(r, v);
end;
$$;

create or replace function private.op_report_problem(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['customer']);
  r public.requests := private.require_request(args ->> 'id', v, true);
  v_text text := btrim(coalesce(args ->> 'text', ''));
begin
  if r.status <> 'completed' or r.problem is not null then perform private.fail('REQUEST_STATE_CONFLICT', 409); end if;
  if char_length(v_text) not between 10 and 500 then perform private.fail('VALIDATION_FAILED'); end if;
  update public.requests
  set problem = jsonb_build_object('text', v_text, 'status', 'open', 'at', private.iso(now()))
  where id = r.id
  returning * into r;
  perform private.notify_admins('problem_reported', r.id);
  perform private.notify(r.technician_id, 'problem_reported', r.id);
  return private.detail_json(r, v);
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Technician: offers and jobs

create or replace function private.op_offers()
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer;
begin
  perform private.sweep_offers();
  v := private.approved_technician();
  return coalesce((
    select jsonb_agg(private.summary_json(r) || jsonb_build_object('offer', private.offer_json(o))
                     order by o.expires_at)
    from public.offers o
    join public.requests r on r.id = o.request_id
    where o.technician_id = v.id and o.status = 'pending' and o.expires_at > now()), '[]'::jsonb);
end;
$$;

-- Accepting is atomic: the request row is locked, so when several technicians accept at the
-- same moment exactly one wins and every other gets OFFER_TAKEN. (A unique index also refuses
-- a second accepted offer, and the status trigger refuses a second assignment.)
create or replace function private.op_respond_to_offer(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.approved_technician();
  v_offer_id uuid := private.to_uuid(args ->> 'offerId');
  v_accept boolean := coalesce((args ->> 'accept')::boolean, false);
  v_request uuid;
  o public.offers;
  r public.requests;
begin
  select request_id into v_request from public.offers where id = v_offer_id and technician_id = v.id;
  if v_request is null then perform private.fail('NOT_FOUND', 404); end if;
  select * into r from public.requests where id = v_request for update;
  select * into o from public.offers where id = v_offer_id for update;
  if o.status <> 'pending' then
    perform private.fail(case when o.status = 'expired' then 'OFFER_EXPIRED' else 'OFFER_TAKEN' end, 409);
  end if;
  if o.expires_at <= now() then perform private.fail('OFFER_EXPIRED', 409); end if;
  if not v_accept then
    update public.offers set status = 'declined' where id = o.id;
    perform private.fall_back_if_no_offers(r.id);
    select * into r from public.requests where id = r.id;
    return private.summary_json(r);
  end if;
  if not (select available from public.technician_applications where user_id = v.id) then
    perform private.fail('TECHNICIAN_UNAVAILABLE', 409);
  end if;
  if r.status <> 'submitted' or r.technician_id is not null then
    perform private.fail('OFFER_TAKEN', 409);
  end if;
  update public.offers set status = 'accepted' where id = o.id;
  update public.offers set status = 'taken' where request_id = r.id and status = 'pending';
  update public.requests
  set technician_id = v.id, status = 'assigned',
      timeline = timeline || jsonb_build_array(jsonb_build_object('status', 'assigned', 'at', private.iso(now())))
  where id = r.id
  returning * into r;
  perform private.notify(r.customer_id, 'assigned', r.id);
  return private.detail_json(r, v);
end;
$$;

create or replace function private.op_availability()
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.approved_technician();
begin
  return to_jsonb((select available from public.technician_applications where user_id = v.id));
end;
$$;

create or replace function private.op_set_availability(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.approved_technician();
  v_available boolean := coalesce((args ->> 'available')::boolean, true);
begin
  update public.technician_applications set available = v_available where user_id = v.id;
  if not v_available then perform private.withdraw_offers(v.id); end if;
  return to_jsonb(v_available);
end;
$$;

create or replace function private.op_jobs(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer;
  v_active boolean := coalesce((args ->> 'active')::boolean, true);
begin
  perform private.sweep_offers();
  v := private.approved_technician();
  return jsonb_build_object('nextCursor', null, 'items', coalesce((
    select jsonb_agg(private.summary_json(r) order by r.submitted_at desc)
    from (select * from public.requests
          where technician_id = v.id
            and (status in ('completed', 'cancelled')) <> v_active
          order by submitted_at desc limit 100) r), '[]'::jsonb));
end;
$$;

-- On the way, then arrived, then (after the quote is approved) completed.
create or replace function private.op_advance_job(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.approved_technician();
  r public.requests := private.require_request(args ->> 'id', v, true);
  v_to text := args ->> 'to';
  v_amount bigint;
begin
  if r.technician_id is distinct from v.id or not (
       (v_to = 'en_route' and r.status = 'assigned')
    or (v_to = 'arrived' and r.status = 'en_route')
    or (v_to = 'completed' and r.status = 'in_progress')) then
    perform private.fail('REQUEST_STATE_CONFLICT', 409);
  end if;
  if v_to = 'completed' then
    v_amount := (r.quote ->> 'amountMinor')::bigint;
    update public.requests
    set payment = jsonb_build_object(
      'amountMinor', v_amount,
      'commissionMinor', round(v_amount * private.rule('commission_percent') / 100.0)::bigint,
      'at', private.iso(now()))
    where id = r.id;
  end if;
  r := private.set_status(r.id, v_to);
  perform private.notify(r.customer_id, v_to, r.id);
  return private.detail_json(r, v);
end;
$$;

create or replace function private.op_send_quote(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.approved_technician();
  r public.requests := private.require_request(args ->> 'id', v, true);
  v_amount bigint;
  v_note text := nullif(btrim(coalesce(args ->> 'note', '')), '');
begin
  begin
    v_amount := (args ->> 'amountMinor')::bigint;
  exception when others then
    perform private.fail('VALIDATION_FAILED');
  end;
  if r.technician_id is distinct from v.id or r.status not in ('arrived', 'quote_rejected') then
    perform private.fail('REQUEST_STATE_CONFLICT', 409);
  end if;
  if v_amount is null or v_amount <= 0 or v_amount > 10000000 or char_length(coalesce(v_note, '')) > 500 then
    perform private.fail('VALIDATION_FAILED');
  end if;
  update public.requests
  set quote = jsonb_strip_nulls(jsonb_build_object(
    'amountMinor', v_amount, 'note', v_note, 'status', 'pending', 'at', private.iso(now())))
  where id = r.id;
  r := private.set_status(r.id, 'quoted');
  perform private.notify(r.customer_id, 'quoted', r.id);
  return private.detail_json(r, v);
end;
$$;

create or replace function private.op_earnings()
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.approved_technician();
  st record;
  rt record;
begin
  select count(*)::int as jobs,
         coalesce(sum((payment ->> 'amountMinor')::bigint), 0) as collected,
         coalesce(sum((payment ->> 'commissionMinor')::bigint), 0) as commission
    into st
  from public.requests where technician_id = v.id and payment is not null;
  select * into rt from private.rating_of(v.id);
  return jsonb_build_object(
    'jobs', st.jobs, 'collectedMinor', st.collected, 'commissionMinor', st.commission,
    'rating', rt.avg, 'ratingCount', rt.n);
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Chat (order-bound: the customer and the assigned technician write, administrators read)

create or replace function private.chat_visible(r public.requests, v private.viewer)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select v.role = 'admin'
      or (r.technician_id is not null and (r.customer_id = v.id or r.technician_id = v.id))
$$;

create or replace function private.op_messages(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer();
  r public.requests := private.require_request(args ->> 'id', v);
begin
  if not private.chat_visible(r, v) then perform private.fail('FORBIDDEN', 403); end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', m.id, 'text', m.text, 'at', private.iso(m.at), 'senderId', m.sender_id,
      'senderRole', case
        when m.sender_id = r.customer_id then 'customer'
        when m.sender_id = r.technician_id then 'technician'
        else (select p.role from public.profiles p where p.id = m.sender_id) end,
      'mine', m.sender_id = v.id) order by m.at, m.id)
    from public.messages m where m.request_id = r.id), '[]'::jsonb);
end;
$$;

create or replace function private.op_send_message(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['customer', 'technician']);
  r public.requests := private.require_request(args ->> 'id', v);
  v_text text := btrim(coalesce(args ->> 'text', ''));
  v_other uuid;
begin
  if not private.chat_visible(r, v) or r.status in ('completed', 'cancelled') then
    perform private.fail('FORBIDDEN', 403);
  end if;
  if char_length(v_text) not between 1 and 1000 then perform private.fail('VALIDATION_FAILED'); end if;
  insert into public.messages (request_id, sender_id, text) values (r.id, v.id, v_text);
  v_other := case when v.id = r.customer_id then r.technician_id else r.customer_id end;
  -- One unread chat notice per conversation is enough.
  if not exists (
    select 1 from public.notifications
    where user_id = v_other and type = 'message' and request_id = r.id and not read
  ) then
    perform private.notify(v_other, 'message', r.id);
  end if;
  return null;
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Notifications

create or replace function private.op_notifications()
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer();
begin
  perform private.sweep_offers();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', n.id, 'type', n.type, 'at', private.iso(n.at), 'read', n.read,
      'requestId', n.request_id, 'reference', n.reference, 'applicationId', n.application_id)
      order by n.at desc)
    from (select * from public.notifications
          where user_id = v.id and (audience is null or audience = v.role)
          order by at desc limit 100) n), '[]'::jsonb);
end;
$$;

create or replace function private.op_mark_notifications_read()
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer();
begin
  update public.notifications set read = true
  where user_id = v.id and not read and (audience is null or audience = v.role);
  return null;
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Media: the app uploads to Storage at `<uid>/<media id>` (Storage policies: own folder only;
-- the bucket limits size and type), then registers the file here. Only registered files can be
-- attached to a request or an application.

create or replace function private.can_read_media(p_media uuid, p_uid uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.media m
    where m.id = p_media
      and (m.owner_id = p_uid
        or private.is_admin(p_uid)
        or exists (
          select 1 from public.requests r
          where m.id = any (r.photo_ids) and private.can_see_request(r.id, p_uid))))
$$;

revoke all on function private.can_read_media(uuid, uuid) from public;
grant execute on function private.can_read_media(uuid, uuid) to authenticated;

create or replace function private.op_register_media(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer();
  v_id uuid := private.to_uuid(args ->> 'id');
  v_purpose text := args ->> 'purpose';
  v_type text;
  v_size bigint;
  v_limit bigint;
  m public.media;
begin
  if v_id is null or v_purpose is null or v_purpose not in ('request_photo', 'technician_document') then
    perform private.fail('VALIDATION_FAILED');
  end if;
  if (v_purpose = 'request_photo' and v.role <> 'customer')
     or (v_purpose = 'technician_document' and v.role <> 'technician') then
    perform private.fail('FORBIDDEN', 403);
  end if;
  select * into m from public.media where id = v_id;
  if m.id is not null then
    if m.owner_id <> v.id then perform private.fail('MEDIA_INVALID', 422); end if;
    return jsonb_build_object('id', m.id, 'contentType', m.content_type, 'byteSize', m.byte_size);
  end if;
  select o.metadata ->> 'mimetype', (o.metadata ->> 'size')::bigint into v_type, v_size
  from storage.objects o
  where o.bucket_id = 'media' and o.name = v.id::text || '/' || v_id::text;
  if v_size is null then perform private.fail('MEDIA_NOT_FOUND', 404); end if;
  if v_type is null or v_type not in ('image/jpeg', 'image/png', 'application/pdf')
     or (v_purpose = 'request_photo' and v_type not like 'image/%') then
    perform private.fail('UNSUPPORTED_FILE_TYPE', 415);
  end if;
  v_limit := private.rule('max_photo_bytes') * (case when v_type like 'image/%' then 1 else 2 end);
  if v_size > v_limit then
    perform private.fail('FILE_TOO_LARGE', 413);
  end if;
  insert into public.media (id, owner_id, purpose, content_type, byte_size)
  values (v_id, v.id, v_purpose, v_type, v_size);
  return jsonb_build_object('id', v_id, 'contentType', v_type, 'byteSize', v_size);
end;
$$;

-- Forgets an unattached upload; answers the Storage path for the app to delete the file.
create or replace function private.op_remove_media(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer();
  v_id uuid := private.to_uuid(args ->> 'id');
begin
  delete from public.media where id = v_id and owner_id = v.id and not attached;
  return case when v_id is null then null
              else jsonb_build_object('path', v.id::text || '/' || v_id::text) end;
end;
$$;

-- Where to download a file the caller may read (Storage policies check the same rule).
create or replace function private.op_media_path(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer();
  m public.media;
begin
  select * into m from public.media where id = private.to_uuid(args ->> 'id');
  if m.id is null or not private.can_read_media(m.id, v.id) then
    perform private.fail('MEDIA_NOT_FOUND', 404);
  end if;
  return jsonb_build_object('path', m.owner_id::text || '/' || m.id::text, 'contentType', m.content_type);
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Technician applications

create or replace function private.application_json(a public.technician_applications)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id', a.user_id, 'status', a.status, 'fullName', a.full_name,
    'yearsOfExperience', a.years_of_experience, 'bio', a.bio,
    'specialties', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'slug', c.slug, 'name', c.name) order by x.n), '[]'::jsonb)
                    from unnest(a.specialty_ids) with ordinality x(id, n)
                    join public.categories c on c.id = x.id),
    'serviceAreas', (select coalesce(jsonb_agg(private.area_json(ar.id) order by x.n), '[]'::jsonb)
                     from unnest(a.area_ids) with ordinality x(id, n)
                     join public.areas ar on ar.id = x.id),
    'documents', (select coalesce(jsonb_agg(jsonb_build_object(
                     'id', m.id, 'kind', d.value ->> 'kind', 'contentType', m.content_type,
                     'byteSize', m.byte_size) order by d.n), '[]'::jsonb)
                  from jsonb_array_elements(a.documents) with ordinality d(value, n)
                  join public.media m on m.id = private.to_uuid(d.value ->> 'mediaId')),
    'submittedAt', private.iso(a.submitted_at),
    'reviewedAt', private.iso(a.reviewed_at),
    'decisionReason', a.decision_reason,
    'canResubmit', a.status = 'rejected',
    'eligibleForWork', a.status = 'approved')
$$;

create or replace function private.op_own_application()
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['technician']);
  a public.technician_applications;
begin
  select * into a from public.technician_applications where user_id = v.id;
  return jsonb_build_object(
    'application', case when a.user_id is null then null else private.application_json(a) end,
    'requirements', jsonb_build_object('minDocuments', 0, 'maxDocuments', private.rule('max_documents'),
                                       'uploadsAvailable', true));
end;
$$;

create or replace function private.op_submit_application(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['technician']);
  v_body jsonb := coalesce(args -> 'body', args);
  v_name text := btrim(coalesce(v_body ->> 'fullName', ''));
  v_specialties text[];
  v_areas text[];
  v_docs jsonb := '[]'::jsonb;
  v_doc jsonb;
  v_media uuid;
  v_years int;
  v_bio text := nullif(left(btrim(coalesce(v_body ->> 'bio', '')), 500), '');
  a public.technician_applications;
  v_now text := private.iso(now());
begin
  select coalesce(array_agg(x), '{}') into v_specialties
  from jsonb_array_elements_text(coalesce(v_body -> 'specialtyCategoryIds', '[]')) x;
  select coalesce(array_agg(x), '{}') into v_areas
  from jsonb_array_elements_text(coalesce(v_body -> 'serviceAreaIds', '[]')) x;
  begin
    v_years := (v_body ->> 'yearsOfExperience')::int;
  exception when others then
    perform private.fail('VALIDATION_FAILED');
  end;
  if char_length(v_name) not between 3 and 80 or cardinality(v_specialties) = 0
     or cardinality(v_areas) = 0 or (v_years is not null and v_years not between 0 and 60) then
    perform private.fail('VALIDATION_FAILED');
  end if;
  if exists (select 1 from unnest(v_specialties) s
             where not exists (select 1 from public.categories c where c.id = s and c.active)) then
    perform private.fail('CATEGORY_NOT_AVAILABLE', 422);
  end if;
  if exists (select 1 from unnest(v_areas) s
             where not exists (select 1 from public.areas ar where ar.id = s and ar.active)) then
    perform private.fail('AREA_NOT_AVAILABLE', 422);
  end if;
  if jsonb_array_length(coalesce(v_body -> 'documents', '[]')) > private.rule('max_documents') then
    perform private.fail('MEDIA_TOO_MANY', 422);
  end if;
  for v_doc in select value from jsonb_array_elements(coalesce(v_body -> 'documents', '[]')) loop
    v_media := private.to_uuid(v_doc ->> 'mediaId');
    if v_media is null or not exists (
      select 1 from public.media
      where id = v_media and owner_id = v.id and purpose = 'technician_document'
    ) then
      perform private.fail('MEDIA_INVALID', 422);
    end if;
    v_docs := v_docs || jsonb_build_array(jsonb_build_object(
      'mediaId', v_media, 'kind', coalesce(v_doc ->> 'kind', 'other')));
  end loop;

  select * into a from public.technician_applications where user_id = v.id for update;
  if a.user_id is not null and a.status <> 'rejected' then
    perform private.fail('APPLICATION_ALREADY_SUBMITTED', 409);
  end if;
  if a.user_id is null then
    insert into public.technician_applications (
      user_id, status, full_name, years_of_experience, bio, specialty_ids, area_ids, documents,
      history)
    values (v.id, 'pending_review', v_name, v_years, v_bio, v_specialties, v_areas, v_docs,
            jsonb_build_array(jsonb_build_object('action', 'submitted', 'at', v_now)))
    returning * into a;
  else
    update public.technician_applications
    set status = 'pending_review', full_name = v_name, years_of_experience = v_years, bio = v_bio,
        specialty_ids = v_specialties, area_ids = v_areas, documents = v_docs,
        submitted_at = now(), reviewed_at = null, decision_reason = null,
        history = history || jsonb_build_array(jsonb_build_object('action', 'resubmitted', 'at', v_now))
    where user_id = v.id
    returning * into a;
  end if;
  update public.media set attached = true
  where owner_id = v.id and id in (select private.to_uuid(d ->> 'mediaId') from jsonb_array_elements(v_docs) d);
  perform private.notify_admins('application_submitted', null, v.id);
  return jsonb_build_object('application', private.application_json(a));
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Administration

create or replace function private.op_list_applications(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
begin
  perform private.viewer(array['admin']);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', a.user_id, 'status', a.status, 'fullName', a.full_name,
      'specialtyCount', cardinality(a.specialty_ids), 'areaCount', cardinality(a.area_ids),
      'documentCount', jsonb_array_length(a.documents), 'submittedAt', private.iso(a.submitted_at))
      order by a.submitted_at desc)
    from public.technician_applications a
    where a.status = args ->> 'status'), '[]'::jsonb);
end;
$$;

create or replace function private.review_json(a public.technician_applications)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select private.application_json(a) || jsonb_build_object(
    'applicant', jsonb_build_object('phone', p.phone, 'accountName', p.name, 'email', p.email),
    'history', a.history)
  from public.profiles p where p.id = a.user_id
$$;

create or replace function private.op_get_application(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  a public.technician_applications;
begin
  perform private.viewer(array['admin']);
  select * into a from public.technician_applications where user_id = private.to_uuid(args ->> 'id');
  if a.user_id is null then perform private.fail('APPLICATION_NOT_FOUND', 404); end if;
  return private.review_json(a);
end;
$$;

-- Verify (approve), reject or suspend a technician. Reasons are required to reject or suspend.
create or replace function private.op_decide_application(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['admin']);
  v_action text := args ->> 'action';
  v_reason text := nullif(btrim(coalesce(args ->> 'reason', '')), '');
  v_to text;
  a public.technician_applications;
begin
  select * into a from public.technician_applications
  where user_id = private.to_uuid(args ->> 'id') for update;
  if a.user_id is null then perform private.fail('APPLICATION_NOT_FOUND', 404); end if;
  if a.user_id = v.id then perform private.fail('CANNOT_REVIEW_OWN_APPLICATION', 403); end if;
  v_to := case
    when v_action = 'approve' and a.status in ('pending_review', 'suspended') then 'approved'
    when v_action = 'reject' and a.status = 'pending_review' then 'rejected'
    when v_action = 'suspend' and a.status = 'approved' then 'suspended'
  end;
  if v_to is null then perform private.fail('APPLICATION_STATE_CONFLICT', 409); end if;
  if v_action <> 'approve' and (v_reason is null or char_length(v_reason) > 500) then
    perform private.fail('VALIDATION_FAILED');
  end if;
  update public.technician_applications
  set status = v_to, reviewed_at = now(),
      decision_reason = case when v_action = 'approve' then null else v_reason end,
      history = history || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
        'action', v_to, 'at', private.iso(now()), 'reason', v_reason)))
  where user_id = a.user_id
  returning * into a;
  if v_to = 'suspended' then perform private.withdraw_offers(a.user_id); end if;
  perform private.notify(a.user_id, 'application_' || v_to, null, a.user_id);
  return private.review_json(a);
end;
$$;

create or replace function private.op_admin_overview()
returns jsonb
language plpgsql
set search_path = ''
as $$
begin
  perform private.sweep_offers();
  perform private.viewer(array['admin']);
  return jsonb_build_object(
    'statusCounts', coalesce((select jsonb_object_agg(status, n)
                              from (select status, count(*) n from public.requests group by status) s),
                             '{}'::jsonb),
    'pendingApplications', (select count(*) from public.technician_applications where status = 'pending_review'),
    'approvedTechnicians', (select count(*) from public.technician_applications where status = 'approved'),
    'commissionMinor', (select coalesce(sum((payment ->> 'commissionMinor')::bigint), 0)
                        from public.requests where payment is not null),
    'openProblems', (select count(*) from public.requests where problem ->> 'status' = 'open'));
end;
$$;

create or replace function private.op_admin_requests(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_statuses text[];
  v_problems boolean := coalesce((args ->> 'openProblems')::boolean, false);
begin
  perform private.sweep_offers();
  perform private.viewer(array['admin']);
  select coalesce(array_agg(x), '{}') into v_statuses
  from jsonb_array_elements_text(coalesce(args -> 'statuses', '[]')) x;
  return coalesce((
    select jsonb_agg(private.summary_json(r) order by r.submitted_at desc)
    from (select * from public.requests
          where (cardinality(v_statuses) = 0 or status = any (v_statuses))
            and (not v_problems or problem ->> 'status' = 'open')
          order by submitted_at desc limit 500) r), '[]'::jsonb);
end;
$$;

create or replace function private.op_resolve_problem(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['admin']);
  r public.requests := private.require_request(args ->> 'requestId', v, true);
  v_text text := btrim(coalesce(args ->> 'resolution', ''));
begin
  if r.problem ->> 'status' is distinct from 'open' then perform private.fail('REQUEST_STATE_CONFLICT', 409); end if;
  if char_length(v_text) not between 2 and 500 then perform private.fail('VALIDATION_FAILED'); end if;
  update public.requests
  set problem = problem || jsonb_build_object('status', 'resolved', 'resolution', v_text,
                                              'resolvedAt', private.iso(now()))
  where id = r.id
  returning * into r;
  perform private.notify(r.customer_id, 'problem_resolved', r.id);
  perform private.notify(r.technician_id, 'problem_resolved', r.id);
  return private.detail_json(r, v);
end;
$$;

create or replace function private.op_assignable_technicians(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['admin']);
  r public.requests := private.require_request(args ->> 'requestId', v);
begin
  return coalesce((
    select jsonb_agg(private.person_json(t.id, true) order by t.n)
    from private.eligible_technicians(r) with ordinality t(id, n)), '[]'::jsonb);
end;
$$;

-- Operations fallback: give a request nobody accepted to an eligible technician.
create or replace function private.op_assign(args jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v private.viewer := private.viewer(array['admin']);
  r public.requests := private.require_request(args ->> 'requestId', v, true);
  v_tech uuid := private.to_uuid(args ->> 'technicianId');
begin
  if r.status not in ('submitted', 'unmatched') then perform private.fail('REQUEST_STATE_CONFLICT', 409); end if;
  if v_tech is null or not exists (select 1 from private.eligible_technicians(r) t where t = v_tech) then
    perform private.fail('TECHNICIAN_NOT_ELIGIBLE', 422);
  end if;
  perform private.close_offers(r.id, 'taken');
  update public.requests
  set technician_id = v_tech, status = 'assigned',
      timeline = timeline || jsonb_build_array(jsonb_build_object(
        'status', 'assigned', 'at', private.iso(now()), 'note', 'admin'))
  where id = r.id
  returning * into r;
  perform private.notify(v_tech, 'assigned_by_admin', r.id);
  perform private.notify(r.customer_id, 'assigned', r.id);
  return private.detail_json(r, v);
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- The single entry point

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

-- Only `public.api` (and the three RLS/Storage policy helpers) can be executed by clients.
revoke execute on all functions in schema private from public, anon, authenticated;
grant execute on function private.is_admin(uuid) to authenticated;
grant execute on function private.can_see_request(uuid, uuid) to authenticated;
grant execute on function private.can_read_media(uuid, uuid) to authenticated;
