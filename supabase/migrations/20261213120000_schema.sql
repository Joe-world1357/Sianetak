-- Sianetak on Supabase: tables, constraints, server-side state machines and the account trigger.
--
-- Design: clients never write tables directly. Every change goes through `public.api(op, args)`
-- (see the next migration), a SECURITY DEFINER function that checks who is calling, validates
-- the input and applies the business rules in one transaction. Row Level Security below only
-- grants SELECT, and only on rows the caller may see; it exists so Realtime can deliver live
-- changes safely and as defence in depth. There are no INSERT/UPDATE/DELETE policies at all.

create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to supabase_auth_admin;

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------------------------------------
-- Errors: a stable code in MESSAGE, an HTTP-like status in HINT, extra JSON in DETAIL.

create or replace function private.fail(p_code text, p_status int default 400, p_details jsonb default '{}')
returns jsonb
language plpgsql
set search_path = ''
as $$
begin
  raise exception using
    errcode = 'P0001',
    message = p_code,
    hint = p_status::text,
    detail = coalesce(p_details, '{}'::jsonb)::text;
end;
$$;

create or replace function private.iso(p_at timestamptz)
returns text
language sql
immutable
set search_path = ''
as $$ select to_char(p_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') $$;

create or replace function private.to_uuid(p_text text)
returns uuid
language plpgsql
immutable
set search_path = ''
as $$
begin
  return p_text::uuid;
exception when others then
  return null;
end;
$$;

-- Egyptian mobile numbers, as the app normalises them: +201XXXXXXXXX or null.
create or replace function private.normalize_phone(p_raw text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when m is null then null else '+20' || m[1] end
  from (
    select regexp_match(
      regexp_replace(
        translate(coalesce(p_raw, ''), '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789'),
        '[\s\-().+]', '', 'g'),
      '^(?:0020|20|0)?(1[0125][0-9]{8})$') as m
  ) x
$$;

-- ---------------------------------------------------------------------------------------------
-- Tables

create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  name text not null check (char_length(name) between 2 and 80),
  phone text not null unique check (phone ~ '^\+201[0125][0-9]{8}$'),
  email text,
  role text not null check (role in ('customer', 'technician', 'admin')),
  -- Customer and technician accounts can act in either role (one account, one phone).
  acting_as text check (acting_as in ('customer', 'technician')),
  disabled boolean not null default false,
  created_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index profiles_role_idx on public.profiles (role);

create table public.areas (
  id text primary key,
  slug text not null unique,
  name jsonb not null,
  sort_order int not null default 0,
  active boolean not null default true
);

create table public.categories (
  id text primary key,
  slug text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  name jsonb not null,
  description jsonb not null,
  icon_key text not null,
  sort_order int not null default 99,
  active boolean not null default true,
  updated_at timestamptz not null default now()
);

create table public.services (
  id text primary key,
  slug text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  category_id text not null references public.categories (id),
  name jsonb not null,
  description jsonb not null,
  pricing jsonb not null,
  active boolean not null default true,
  updated_at timestamptz not null default now()
);
create index services_category_idx on public.services (category_id);

create table public.technician_applications (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  status text not null check (status in ('pending_review', 'approved', 'rejected', 'suspended')),
  full_name text not null,
  years_of_experience int check (years_of_experience between 0 and 60),
  bio text,
  specialty_ids text[] not null,
  area_ids text[] not null,
  documents jsonb not null default '[]',
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  decision_reason text,
  history jsonb not null default '[]',
  available boolean not null default true,
  updated_at timestamptz not null default now()
);
create index technician_applications_status_idx on public.technician_applications (status);

create table public.addresses (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  label text,
  area_id text not null references public.areas (id),
  details text not null,
  landmark text,
  lat double precision,
  lng double precision,
  created_at timestamptz not null default now()
);
create index addresses_user_idx on public.addresses (user_id);

-- Files live in the private Storage bucket `media` at `<owner id>/<media id>`.
create table public.media (
  id uuid primary key,
  owner_id uuid not null references public.profiles (id) on delete cascade,
  purpose text not null check (purpose in ('request_photo', 'technician_document')),
  content_type text not null,
  byte_size bigint not null,
  attached boolean not null default false,
  created_at timestamptz not null default now()
);
create index media_owner_idx on public.media (owner_id);

create table public.requests (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique,
  customer_id uuid not null references public.profiles (id),
  service_id text not null references public.services (id),
  description text not null,
  photo_ids uuid[] not null default '{}',
  area_id text not null references public.areas (id),
  details text not null,
  landmark text,
  lat double precision,
  lng double precision,
  schedule jsonb not null,
  status text not null default 'submitted' check (status in (
    'submitted', 'unmatched', 'assigned', 'en_route', 'arrived', 'quoted', 'quote_rejected',
    'in_progress', 'completed', 'cancelled')),
  technician_id uuid references public.profiles (id),
  timeline jsonb not null default '[]',
  quote jsonb,
  payment jsonb,
  rating jsonb,
  cancel_reason text,
  problem jsonb,
  submitted_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index requests_customer_idx on public.requests (customer_id, submitted_at desc);
create index requests_technician_idx on public.requests (technician_id, submitted_at desc);
create index requests_status_idx on public.requests (status);

create table public.offers (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null references public.requests (id) on delete cascade,
  technician_id uuid not null references public.profiles (id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending', 'accepted', 'declined', 'expired', 'taken')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  updated_at timestamptz not null default now(),
  unique (request_id, technician_id)
);
create index offers_technician_idx on public.offers (technician_id, status);
create index offers_pending_idx on public.offers (expires_at) where status = 'pending';

create table public.messages (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null references public.requests (id) on delete cascade,
  sender_id uuid not null references public.profiles (id) on delete cascade,
  text text not null check (char_length(text) between 1 and 1000),
  at timestamptz not null default now()
);
create index messages_request_idx on public.messages (request_id, at);

create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  audience text check (audience in ('customer', 'technician', 'admin')),
  type text not null,
  request_id uuid references public.requests (id) on delete cascade,
  reference text,
  application_id uuid,
  at timestamptz not null default now(),
  read boolean not null default false
);
create index notifications_user_idx on public.notifications (user_id, at desc);

create table public.idempotency_keys (
  user_id uuid not null references public.profiles (id) on delete cascade,
  key text not null,
  request_id uuid not null references public.requests (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, key)
);

-- ---------------------------------------------------------------------------------------------
-- State machines, enforced on the table itself, so no code path (not even a future one) can
-- skip a step.

create or replace function private.enforce_request_transition()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_allowed text[];
begin
  if tg_op = 'INSERT' then
    if new.status <> 'submitted' or new.technician_id is not null then
      perform private.fail('REQUEST_STATE_CONFLICT', 409);
    end if;
    return new;
  end if;

  if new.customer_id <> old.customer_id or new.reference <> old.reference
     or new.service_id <> old.service_id or new.submitted_at <> old.submitted_at then
    perform private.fail('REQUEST_STATE_CONFLICT', 409);
  end if;

  -- A technician is set exactly once, by the move to `assigned`.
  if new.technician_id is distinct from old.technician_id then
    if old.technician_id is not null or new.technician_id is null
       or new.status <> 'assigned' or old.status not in ('submitted', 'unmatched') then
      perform private.fail('REQUEST_STATE_CONFLICT', 409);
    end if;
  end if;

  if new.status <> old.status then
    v_allowed := case old.status
      when 'submitted' then array['unmatched', 'assigned', 'cancelled']
      when 'unmatched' then array['assigned', 'cancelled']
      when 'assigned' then array['en_route', 'cancelled']
      when 'en_route' then array['arrived', 'cancelled']
      when 'arrived' then array['quoted', 'cancelled']
      when 'quoted' then array['in_progress', 'quote_rejected', 'cancelled']
      when 'quote_rejected' then array['quoted', 'cancelled']
      when 'in_progress' then array['completed']
      else array[]::text[]
    end;
    if not (new.status = any (v_allowed)) then
      perform private.fail('REQUEST_STATE_CONFLICT', 409);
    end if;
    if new.status = 'assigned' and new.technician_id is null then
      perform private.fail('REQUEST_STATE_CONFLICT', 409);
    end if;
    if new.status = 'completed' and new.payment is null then
      perform private.fail('REQUEST_STATE_CONFLICT', 409);
    end if;
  end if;

  new.updated_at := now();
  return new;
end;
$$;

create trigger requests_transition
before insert or update on public.requests
for each row execute function private.enforce_request_transition();

create or replace function private.enforce_offer_transition()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'pending' then perform private.fail('OFFER_STATE_CONFLICT', 409); end if;
    return new;
  end if;
  if new.request_id <> old.request_id or new.technician_id <> old.technician_id then
    perform private.fail('OFFER_STATE_CONFLICT', 409);
  end if;
  if new.status <> old.status and old.status <> 'pending' then
    perform private.fail('OFFER_STATE_CONFLICT', 409);
  end if;
  new.updated_at := now();
  return new;
end;
$$;

create trigger offers_transition
before insert or update on public.offers
for each row execute function private.enforce_offer_transition();

-- Only one accepted offer per request, ever (the database refuses a second winner).
create unique index offers_one_winner on public.offers (request_id) where status = 'accepted';

create or replace function private.enforce_application_transition()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'pending_review' then
      perform private.fail('APPLICATION_STATE_CONFLICT', 409);
    end if;
    return new;
  end if;
  if new.status <> old.status and not (
       (old.status = 'pending_review' and new.status in ('approved', 'rejected'))
    or (old.status = 'approved' and new.status = 'suspended')
    or (old.status = 'suspended' and new.status = 'approved')
    or (old.status = 'rejected' and new.status = 'pending_review')) then
    perform private.fail('APPLICATION_STATE_CONFLICT', 409);
  end if;
  new.updated_at := now();
  return new;
end;
$$;

create trigger technician_applications_transition
before insert or update on public.technician_applications
for each row execute function private.enforce_application_transition();

-- ---------------------------------------------------------------------------------------------
-- Accounts: Supabase Auth (email + password) owns sign-in; this creates the profile.
-- Self sign-up can only be a customer or technician (from user metadata). Administrators come
-- from app_metadata.role (server side only, clients cannot write it) or are promoted by an
-- existing admin (`promoteAdmin`); the first one is set in the dashboard.

create or replace function private.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_meta jsonb := coalesce(new.raw_user_meta_data, '{}');
  v_app jsonb := coalesce(new.raw_app_meta_data, '{}');
  v_role text;
  v_name text := btrim(coalesce(v_meta ->> 'name', ''));
  v_phone text := private.normalize_phone(v_meta ->> 'phone');
  v_created_by uuid := private.to_uuid(v_app ->> 'created_by');
begin
  v_role := case
    when v_app ->> 'role' = 'admin' then 'admin'
    when v_meta ->> 'role' = 'technician' then 'technician'
    else 'customer'
  end;
  if char_length(v_name) not between 2 and 80 then perform private.fail('VALIDATION_FAILED'); end if;
  if v_phone is null then perform private.fail('INVALID_PHONE', 422); end if;
  if v_role = 'admin' and v_created_by is null then
    -- First-run setup: only while no administrator exists (serialised).
    perform pg_advisory_xact_lock(hashtext('sianetak:first-admin'));
    if exists (select 1 from public.profiles where role = 'admin') then
      perform private.fail('ADMIN_EXISTS', 409);
    end if;
  end if;
  if exists (select 1 from public.profiles where phone = v_phone) then
    perform private.fail('PHONE_TAKEN', 409);
  end if;
  insert into public.profiles (id, name, phone, email, role, created_by)
  values (new.id, v_name, v_phone, lower(new.email), v_role, v_created_by);
  return new;
end;
$$;

revoke all on function private.handle_new_user() from public;
grant execute on function private.handle_new_user() to supabase_auth_admin;

create trigger on_auth_user_created
after insert on auth.users
for each row execute function private.handle_new_user();

-- Keep the profile's email in step when someone changes it in Auth.
create or replace function private.handle_user_email_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.profiles set email = lower(new.email), updated_at = now() where id = new.id;
  return new;
end;
$$;

revoke all on function private.handle_user_email_change() from public;
grant execute on function private.handle_user_email_change() to supabase_auth_admin;

create trigger on_auth_user_email_changed
after update of email on auth.users
for each row when (old.email is distinct from new.email)
execute function private.handle_user_email_change();
