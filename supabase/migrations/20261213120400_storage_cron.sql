-- Storage: one private bucket for request photos and technician documents.
-- Path: `<owner uid>/<media uuid>`. Size and type limits are enforced by the bucket itself;
-- `api('registerMedia')` checks them again before a file can be used.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('media', 'media', false, 10485760, array['image/jpeg', 'image/png', 'application/pdf'])
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

-- Readable by its owner, administrators, and people who may see a request it is attached to.
create or replace function private.can_read_media_object(p_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_parts text[] := string_to_array(p_name, '/');
  v_id uuid;
begin
  if auth.uid() is null or cardinality(v_parts) <> 2 then return false; end if;
  v_id := private.to_uuid(v_parts[2]);
  if v_id is null then return false; end if;
  if v_parts[1] = auth.uid()::text then return true; end if;
  return exists (select 1 from public.media m where m.id = v_id and m.owner_id::text = v_parts[1])
     and private.can_read_media(v_id, auth.uid());
end;
$$;

-- The owner may delete a file until it is attached to a request or an application.
create or replace function private.can_delete_media_object(p_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_parts text[] := string_to_array(p_name, '/');
begin
  if auth.uid() is null or cardinality(v_parts) <> 2 or v_parts[1] <> auth.uid()::text then
    return false;
  end if;
  return not exists (
    select 1 from public.media m where m.id = private.to_uuid(v_parts[2]) and m.attached);
end;
$$;

revoke all on function private.can_read_media_object(text) from public, anon;
revoke all on function private.can_delete_media_object(text) from public, anon;
grant execute on function private.can_read_media_object(text) to authenticated;
grant execute on function private.can_delete_media_object(text) to authenticated;

create policy "media: upload to own folder"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'media'
  and (storage.foldername(name))[1] = (select auth.uid()::text)
  and storage.filename(name) ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and cardinality(storage.foldername(name)) = 1
);

create policy "media: read if permitted"
on storage.objects for select to authenticated
using (bucket_id = 'media' and private.can_read_media_object(name));

create policy "media: owner deletes unattached"
on storage.objects for delete to authenticated
using (bucket_id = 'media' and private.can_delete_media_object(name));

-- No UPDATE policy: an uploaded file is never replaced.

-- Offer expiry: every minute, lapsed offers expire and requests nobody accepted go to operations.
create extension if not exists pg_cron;

select cron.schedule('sianetak-sweep-offers', '* * * * *', $$select private.sweep_offers()$$);
