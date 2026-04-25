import 'package:supabase/supabase.dart';

/// Thin singleton wrapper around [SupabaseClient].
///
/// Call [SupabaseClientSingleton.init] once at server startup, then access
/// the client anywhere via [SupabaseClientSingleton.instance].
class SupabaseClientSingleton {
  SupabaseClientSingleton._();

  static SupabaseClient? _client;

  /// Initialises the client with the project URL and service-role key.
  /// Must be called before any DB operations.
  static void init({
    required String supabaseUrl,
    required String serviceRoleKey,
  }) {
    _client = SupabaseClient(supabaseUrl, serviceRoleKey);
  }

  /// The initialised [SupabaseClient] instance.
  static SupabaseClient get instance {
    if (_client == null) {
      throw StateError(
        'SupabaseClientSingleton.init() must be called before accessing instance.',
      );
    }
    return _client!;
  }
}
