-- Row Level Security: read-only, row-scoped. No INSERT/UPDATE/DELETE policy exists on any table,
-- so with the publishable key a client can only change data through `public.api`.

create or replace function private.is_admin(p_uid uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.profiles where id = p_uid and role = 'admin' and not disabled)
$$;

-- Whether p_uid may see request p_request: its customer, its technician, a technician holding
-- a pending offer for it, or an administrator.
create or replace function private.can_see_request(p_request uuid, p_uid uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.is_admin(p_uid)
      or exists (
        select 1 from public.requests r
        where r.id = p_request and (r.customer_id = p_uid or r.technician_id = p_uid))
      or exists (
        select 1 from public.offers o
        where o.request_id = p_request and o.technician_id = p_uid and o.status = 'pending')
$$;

revoke all on function private.is_admin(uuid) from public;
revoke all on function private.can_see_request(uuid, uuid) from public;
grant usage on schema private to authenticated;
grant execute on function private.is_admin(uuid) to authenticated;
grant execute on function private.can_see_request(uuid, uuid) to authenticated;

alter table public.profiles enable row level security;
alter table public.areas enable row level security;
alter table public.categories enable row level security;
alter table public.services enable row level security;
alter table public.technician_applications enable row level security;
alter table public.addresses enable row level security;
alter table public.media enable row level security;
alter table public.requests enable row level security;
alter table public.offers enable row level security;
alter table public.messages enable row level security;
alter table public.notifications enable row level security;
alter table public.idempotency_keys enable row level security;

-- Nothing is writable directly; reads are limited further by the policies below.
revoke insert, update, delete, truncate on all tables in schema public from anon, authenticated;
revoke all on all tables in schema public from anon;
alter default privileges in schema public revoke insert, update, delete, truncate on tables from anon, authenticated;

create policy "own profile, or admin" on public.profiles
  for select to authenticated
  using (id = (select auth.uid()) or private.is_admin((select auth.uid())));

create policy "active catalog" on public.areas
  for select to authenticated using (active);
create policy "active catalog" on public.categories
  for select to authenticated using (active);
create policy "active catalog" on public.services
  for select to authenticated using (active);

create policy "own application, or admin" on public.technician_applications
  for select to authenticated
  using (user_id = (select auth.uid()) or private.is_admin((select auth.uid())));

create policy "own addresses" on public.addresses
  for select to authenticated using (user_id = (select auth.uid()));

create policy "own media, or admin" on public.media
  for select to authenticated
  using (owner_id = (select auth.uid()) or private.is_admin((select auth.uid())));

create policy "participants, offered technicians, or admin" on public.requests
  for select to authenticated
  using (
    customer_id = (select auth.uid())
    or technician_id = (select auth.uid())
    or private.can_see_request(id, (select auth.uid())));

create policy "own offers, or admin" on public.offers
  for select to authenticated
  using (technician_id = (select auth.uid()) or private.is_admin((select auth.uid())));

create policy "chat participants, or admin" on public.messages
  for select to authenticated
  using (exists (
    select 1 from public.requests r
    where r.id = request_id
      and r.technician_id is not null
      and (r.customer_id = (select auth.uid()) or r.technician_id = (select auth.uid())))
    or private.is_admin((select auth.uid())));

create policy "own notifications" on public.notifications
  for select to authenticated using (user_id = (select auth.uid()));

-- idempotency_keys: no policy (server only).

-- Realtime: the app listens for changes it may see (RLS applies to every event).
alter publication supabase_realtime add table
  public.profiles,
  public.technician_applications,
  public.requests,
  public.offers,
  public.messages,
  public.notifications;
