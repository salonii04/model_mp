import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

class AuthException implements Exception {
  final String message;
  AuthException(this.message);
  @override
  String toString() => 'AuthException: $message';
}

/// Verifies Supabase Auth tokens by calling /auth/v1/user.
/// Works with both legacy HS256 and new ES256 signed tokens — no crypto needed.
class AuthService {
  final String _supabaseUrl;
  final String _serviceRoleKey;
  final http.Client _http;

  AuthService({
    required String supabaseUrl,
    required String serviceRoleKey,
    http.Client? httpClient,
  })  : _supabaseUrl = supabaseUrl,
        _serviceRoleKey = serviceRoleKey,
        _http = httpClient ?? http.Client();

  /// Verifies [token] and returns the Supabase user UUID.
  /// Throws [AuthException] on invalid / expired tokens.
  Future<String> verifyToken(String token) async {
    if (token.isEmpty) throw AuthException('No token provided.');

    late http.Response resp;
    try {
      resp = await _http.get(
        Uri.parse('$_supabaseUrl/auth/v1/user'),
        headers: {
          'Authorization': 'Bearer $token',
          'apikey': _serviceRoleKey,
        },
      );
    } catch (e) {
      throw AuthException('Could not reach Supabase Auth: $e');
    }

    if (resp.statusCode == 401 || resp.statusCode == 403) {
      String reason = 'Invalid or expired token.';
      try {
        final body = jsonDecode(resp.body) as Map<String, dynamic>;
        reason = body['msg'] as String? ??
            body['message'] as String? ??
            reason;
      } catch (_) {}
      throw AuthException(reason);
    }

    if (resp.statusCode != 200) {
      throw AuthException(
        'Supabase Auth returned ${resp.statusCode}: ${resp.body}',
      );
    }

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final uid = data['id'] as String?;
    if (uid == null || uid.isEmpty) {
      throw AuthException('User ID missing from auth response.');
    }
    stdout.writeln('[Auth] ✅ Verified user: $uid');
    return uid;
  }
}
