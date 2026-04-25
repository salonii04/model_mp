import 'package:supabase/supabase.dart';

import 'supabase_client.dart';

/// All Supabase operations on [chat_sessions] and [chat_messages].
class ChatRepository {
  SupabaseClient get _db => SupabaseClientSingleton.instance;

  // ── Sessions ──────────────────────────────────────────────────────────────

  /// Creates a new session for [userId] stamped with today's date.
  Future<String> createSession(String userId) async {
    final row = await _db
        .from('chat_sessions')
        .insert({
          'user_id': userId,
          'session_date': _todayStr(),
        })
        .select('id')
        .single();
    return row['id'] as String;
  }

  /// Sessions that belong to [userId] and predate today — candidates for
  /// the morning cleanup / auto-save flow.
  Future<List<Map<String, dynamic>>> getAbandonedSessions(
    String userId,
  ) async {
    final rows = await _db
        .from('chat_sessions')
        .select('id, session_date, created_at')
        .eq('user_id', userId)
        .lt('session_date', _todayStr());
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// Sessions for [userId] that were created today.
  Future<List<Map<String, dynamic>>> getTodaySessions(String userId) async {
    final rows = await _db
        .from('chat_sessions')
        .select('id, session_date, created_at')
        .eq('user_id', userId)
        .eq('session_date', _todayStr())
        .order('created_at');
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// Hard-deletes [sessionId] (cascades to [chat_messages] via FK).
  Future<void> deleteSession(String sessionId) async {
    await _db.from('chat_sessions').delete().eq('id', sessionId);
  }

  // ── Messages ──────────────────────────────────────────────────────────────

  Future<void> saveMessage({
    required String sessionId,
    required String role, // 'user' | 'assistant'
    required String content,
  }) async {
    await _db.from('chat_messages').insert({
      'session_id': sessionId,
      'role': role,
      'content': content,
    });
  }

  /// All messages for a session, ordered oldest-first.
  Future<List<Map<String, dynamic>>> getAllMessagesForSession(
    String sessionId,
  ) async {
    final rows = await _db
        .from('chat_messages')
        .select('role, content, created_at')
        .eq('session_id', sessionId)
        .order('created_at');
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// Today's messages across all of [userId]'s sessions —
  /// used to seed Pip's in-memory context on server restart.
  Future<List<Map<String, String>>> getTodayMessagesForSeeding(
    String userId,
  ) async {
    final sessions = await _db
        .from('chat_sessions')
        .select('id')
        .eq('user_id', userId)
        .eq('session_date', _todayStr());

    if ((sessions as List).isEmpty) return [];

    final ids = sessions.map((s) => s['id'] as String).toList();
    final messages = await _db
        .from('chat_messages')
        .select('role, content')
        .inFilter('session_id', ids)
        .order('created_at');

    return (messages as List)
        .map((m) => {
              'role': m['role'] as String,
              'content': m['content'] as String,
            })
        .toList();
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  static String _todayStr() {
    final n = DateTime.now().toUtc();
    return '${n.year.toString().padLeft(4, '0')}-'
        '${n.month.toString().padLeft(2, '0')}-'
        '${n.day.toString().padLeft(2, '0')}';
  }
}
