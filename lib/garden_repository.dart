import 'package:supabase/supabase.dart';

import 'supabase_client.dart';
import 'user_repository.dart';

class GardenException implements Exception {
  final String message;
  GardenException(this.message);
  @override
  String toString() => 'GardenException: $message';
}

/// Garden operations using the [shop_catalog] and [user_garden_items] tables.
class GardenRepository {
  final UserRepository _userRepo;

  GardenRepository({required UserRepository userRepo})
      : _userRepo = userRepo;

  SupabaseClient get _db => SupabaseClientSingleton.instance;

  // ── Catalog ───────────────────────────────────────────────────────────────

  /// Returns all active items from [shop_catalog].
  Future<List<Map<String, dynamic>>> getCatalog() async {
    final rows = await _db
        .from('shop_catalog')
        .select('flower_id, display_name, seed_cost, asset_url')
        .eq('is_active', true)
        .order('seed_cost');
    return List<Map<String, dynamic>>.from(rows as List);
  }

  // ── Garden ────────────────────────────────────────────────────────────────

  /// Returns all items planted in [userId]'s garden.
  Future<List<Map<String, dynamic>>> getUserGarden(String userId) async {
    final rows = await _db
        .from('user_garden_items')
        .select(
          'id, item_id, pos_x, pos_y, planted_at, '
          'shop_catalog(display_name, asset_url)',
        )
        .eq('user_id', userId)
        .order('planted_at');
    return List<Map<String, dynamic>>.from(rows as List);
  }

  // ── Purchase ──────────────────────────────────────────────────────────────

  /// Looks up [flowerId] in [shop_catalog], deducts seeds, plants the item.
  /// [posX] / [posY] default to 0 — Flutter app should supply real positions.
  /// Returns the seed cost paid.
  Future<int> buyItem(
    String userId,
    String flowerId, {
    double posX = 0,
    double posY = 0,
  }) async {
    // Validate item exists and is active.
    final item = await _db
        .from('shop_catalog')
        .select('seed_cost, display_name, is_active')
        .eq('flower_id', flowerId)
        .maybeSingle();

    if (item == null) {
      throw GardenException('Item not found: $flowerId');
    }
    if (item['is_active'] == false) {
      throw GardenException('"${item['display_name']}" is not available.');
    }

    final cost = item['seed_cost'] as int;

    // Deduct seeds (throws InsufficientSeedsException if short).
    try {
      await _userRepo.deductSeeds(userId, cost);
    } on InsufficientSeedsException catch (e) {
      throw GardenException(e.message);
    }

    // Plant the item.
    await _db.from('user_garden_items').insert({
      'user_id': userId,
      'item_id': flowerId,
      'pos_x': posX,
      'pos_y': posY,
    });

    return cost;
  }
}
