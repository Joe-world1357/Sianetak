/// Where the app finds its Supabase project ("Sientak", ref `bdamcmnwgvzwpbrjxxot`).
///
/// The project URL and the *publishable* key are public by design: they only identify the
/// project, and every request is still checked by Row Level Security and `public.api` on the
/// server. They can be overridden at build time for another project:
///
///     flutter run --dart-define=SUPABASE_URL=https://<ref>.supabase.co \
///                 --dart-define=SUPABASE_PUBLISHABLE_KEY=sb_publishable_...
///
/// Never put the service-role (secret) key in the app.
abstract final class SupabaseConfig {
  static const url = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://bdamcmnwgvzwpbrjxxot.supabase.co',
  );
  static const publishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue: 'sb_publishable_9HT-Y5jkH-DLdH_tPsYZjA_GsvByBe2',
  );

  static bool get isConfigured => url.isNotEmpty && publishableKey.isNotEmpty;

  /// Storage bucket for request photos and technician documents.
  static const mediaBucket = 'media';

  /// Edge Function that creates administrator accounts (first-run setup, admin adds admin).
  static const adminFunction = 'admin-accounts';
}
