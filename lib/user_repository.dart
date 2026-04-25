import 'package:supabase/supabase.dart';

import 'supabase_client.dart';

/// All operations on the [users] and [user_traits] tables.
class UserRepository {
  SupabaseClient get _db => SupabaseClientSingleton.instance;

  // ── Users ─────────────────────────────────────────────────────────────────

  Future<Map<String, dynamic>?> getUser(String userId) async {
    return await _db
        .from('users')
        .select('id, seeds, last_checkin, streak, created_at')
        .eq('id', userId)
        .maybeSingle();
  }

  Future<void> createUser(String userId) async {
    await _db.from('users').upsert(
      {'id': userId, 'seeds': 0, 'streak': 0},
      onConflict: 'id',
      ignoreDuplicates: true,
    );
  }

  /// Adds [amount] seeds to [userId]. Returns the new total.
  Future<int> addSeeds(String userId, int amount) async {
    final user = await getUser(userId);
    final current = (user?['seeds'] as int?) ?? 0;
    final updated = current + amount;
    await _db.from('users').update({'seeds': updated}).eq('id', userId);
    return updated;
  }

  /// Deducts [amount] seeds. Throws if insufficient.
  Future<int> deductSeeds(String userId, int amount) async {
    final user = await getUser(userId);
    final current = (user?['seeds'] as int?) ?? 0;
    if (current < amount) {
      throw InsufficientSeedsException(
        'Need $amount seeds, you have $current.',
      );
    }
    final updated = current - amount;
    await _db.from('users').update({'seeds': updated}).eq('id', userId);
    return updated;
  }

  /// Awards +50 seeds for the first check-in today.
  /// Also increments streak if checked in on consecutive days.
  /// Returns seeds gained (50 or 0).
  Future<int> dailyCheckin(String userId) async {
    await createUser(userId);
    final user = await getUser(userId);

    final now = DateTime.now().toUtc();
    final lastCheckinRaw = user?['last_checkin'] as String?;

    if (lastCheckinRaw != null) {
      final lastCheckin = DateTime.parse(lastCheckinRaw).toUtc();
      final sameDay = lastCheckin.year == now.year &&
          lastCheckin.month == now.month &&
          lastCheckin.day == now.day;
      if (sameDay) return 0; // Already checked in today.
    }

    // Calculate new streak.
    int newStreak = 1;
    final currentStreak = (user?['streak'] as int?) ?? 0;
    if (lastCheckinRaw != null) {
      final last = DateTime.parse(lastCheckinRaw).toUtc();
      final yesterday = now.subtract(const Duration(days: 1));
      final wasYesterday = last.year == yesterday.year &&
          last.month == yesterday.month &&
          last.day == yesterday.day;
      newStreak = wasYesterday ? currentStreak + 1 : 1;
    }

    final currentSeeds = (user?['seeds'] as int?) ?? 0;
    await _db.from('users').update({
      'seeds': currentSeeds + 50,
      'last_checkin': now.toIso8601String(),
      'streak': newStreak,
    }).eq('id', userId);

    return 50;
  }

  // ── Traits ────────────────────────────────────────────────────────────────

  /// Upserts all traits as individual key-value rows.
  Future<void> upsertTraits(String userId, Map<String, dynamic> traits) async {
    // Delete existing traits then re-insert.
    await _db.from('user_traits').delete().eq('user_id', userId);
    if (traits.isEmpty) return;

    final rows = traits.entries
        .map((e) => {
              'user_id': userId,
              'trait_key': e.key,
              'trait_value': e.value.toString(),
            })
        .toList();
    await _db.from('user_traits').insert(rows);
  }

  /// Returns traits as a flat Map<key, value>.
  Future<Map<String, String>> getTraits(String userId) async {
    final rows = await _db
        .from('user_traits')
        .select('trait_key, trait_value')
        .eq('user_id', userId);
    final result = <String, String>{};
    for (final row in (rows as List)) {
      final key = row['trait_key'] as String?;
      final value = row['trait_value'] as String?;
      if (key != null && value != null) result[key] = value;
    }
    return result;
  }
}

class InsufficientSeedsException implements Exception {
  final String message;
  InsufficientSeedsException(this.message);
  @override
  String toString() => 'InsufficientSeedsException: $message';
}
