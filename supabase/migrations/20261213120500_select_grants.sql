-- New Supabase projects no longer grant table access to the API roles by default. Signed-in
-- clients get SELECT only (rows are still limited by the RLS policies), which Realtime needs to
-- deliver changes. No table is readable without signing in, and none is writable at all.
grant select on
  public.profiles,
  public.areas,
  public.categories,
  public.services,
  public.technician_applications,
  public.addresses,
  public.media,
  public.requests,
  public.offers,
  public.messages,
  public.notifications
to authenticated;
