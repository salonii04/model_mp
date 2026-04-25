import 'dart:convert';
import 'dart:io';

import 'service.dart';
import 'chat_repository.dart';
import 'journal_service.dart';
import 'user_repository.dart';

/// Manages the full session lifecycle:
/// - Phase 2A: Morning cleanup of abandoned sessions
/// - Phase 2A: Session start + daily check-in XP
/// - Phase 2B: Get/create Pip's in-memory chat instance
/// - Phase 2C: Session end — harvest, reward, shredder
class SessionService {
  final ChatRepository _chatRepo;
  final JournalService _journalService;
  final UserRepository _userRepo;

  /// Shared map of live Pip instances keyed by session_id.
  final Map<String, GeminiService> _sessions;
  final String _apiKey;

  SessionService({
    required ChatRepository chatRepo,
    required JournalService journalService,
    required UserRepository userRepo,
    required Map<String, GeminiService> sessions,
    required String apiKey,
  })  : _chatRepo = chatRepo,
        _journalService = journalService,
        _userRepo = userRepo,
        _sessions = sessions,
        _apiKey = apiKey;

  // ── Phase 2A : Morning Cleanup ────────────────────────────────────────────

  /// Finds every session for [userId] that pre-dates today.
  /// For each one: auto-saves a journal entry, then hard-deletes it.
  /// Returns the number of sessions cleaned.
  Future<int> cleanupAbandonedSessions(String userId) async {
    final abandoned = await _chatRepo.getAbandonedSessions(userId);
    int count = 0;

    for (final session in abandoned) {
      final sessionId = session['id'] as String;
      final rawDate =
          (session['session_date'] ?? session['created_at']) as String;
      final date = DateTime.tryParse(rawDate) ?? DateTime.now().toUtc();

      try {
        final messages =
            await _chatRepo.getAllMessagesForSession(sessionId);
        if (messages.isNotEmpty) {
          await _journalService.generateAndSave(
            userId: userId,
            date: date,
            messages: messages,
            isAutoSaved: true,
          );
        }
        await _chatRepo.deleteSession(sessionId);
        _sessions.remove(sessionId);
        count++;
        stdout.writeln('[Cleanup] 🧹 Auto-saved & deleted session $sessionId');
      } catch (e) {
        stderr.writeln('[Cleanup] Error on session $sessionId: $e');
      }
    }
    return count;
  }

  // ── Phase 2A : Session Start ──────────────────────────────────────────────

  /// Creates a new session and awards daily check-in seeds (+50 if first today).
  /// Returns { session_id, seeds_gained }.
  Future<Map<String, dynamic>> startSession(String userId) async {
    final seedsGained = await _userRepo.dailyCheckin(userId);
    final sessionId = await _chatRepo.createSession(userId);
    stdout.writeln(
      '[Session] ▶ Started $sessionId for $userId | Seeds gained: $seedsGained',
    );
    return {'session_id': sessionId, 'seeds_gained': seedsGained};
  }

  // ── Phase 2B : Get / Create Pip ──────────────────────────────────────────

  /// Returns the live [GeminiService] for [sessionId], booting a fresh one
  /// if needed (including seeding today's history from Supabase).
  ///
  /// Pass [userTraits] so they are injected into Pip's system prompt.
  Future<GeminiService> getOrCreatePip(
    String sessionId,
    String userId, {
    Map<String, dynamic>? userTraits,
  }) async {
    if (_sessions.containsKey(sessionId)) {
      return _sessions[sessionId]!;
    }

    final pip = GeminiService();
    await pip.init(
      apiKey: _apiKey,
      userContext: userTraits != null ? jsonEncode(userTraits) : null,
    );

    // Re-seed today's conversation so context survives a server restart.
    final prior = await _chatRepo.getTodayMessagesForSeeding(userId);
    if (prior.isNotEmpty) {
      pip.seedHistory(prior);
      stdout.writeln(
        '[Session] 💾 Seeded ${prior.length} messages for session $sessionId',
      );
    }

    _sessions[sessionId] = pip;
    stdout.writeln('[Session] 🐧 New Pip for session $sessionId ($userId)');
    return pip;
  }

  // ── Phase 2C : Session End — Harvest + Reward + Shredder ─────────────────

  /// 1. Fetches all messages and runs AI sentiment analysis.
  /// 2. Saves a journal entry.
  /// 3. Awards +100 XP if mood improved.
  /// 4. THE SHREDDER: hard-deletes the session and all its messages.
  ///
  /// Returns { xp_gained, summary_text, start_mood, end_mood, mood_improved }.
  Future<Map<String, dynamic>> endSession(
    String sessionId,
    String userId,
  ) async {
    final messages = await _chatRepo.getAllMessagesForSession(sessionId);

    Map<String, dynamic> journalData;
    if (messages.isEmpty) {
      journalData = {
        'summary_text': 'No messages in this session.',
        'start_mood': 'mixed',
        'end_mood': 'mixed',
        'mood_improved': false,
      };
    } else {
      // 1. Harvest — AI analysis + journal insert.
      journalData = await _journalService.generateAndSave(
        userId: userId,
        date: DateTime.now().toUtc(),
        messages: messages,
        isAutoSaved: false,
      );
    }

    // 2. Reward — +100 seeds if mood improved.
    int seedsGained = 0;
    if (journalData['mood_improved'] == true) {
      await _userRepo.addSeeds(userId, 100);
      seedsGained = 100;
      stdout.writeln('[Session] 🌟 Mood improved! +100 seeds awarded to $userId');
    }

    // 3. The Shredder — delete raw chat data (privacy).
    await _chatRepo.deleteSession(sessionId); // FK cascade wipes messages
    _sessions.remove(sessionId);
    stdout.writeln('[Session] 🗑️  Shredded session $sessionId');

    return {
      'seeds_gained': seedsGained,
      'summary_text': journalData['summary_text'],
      'initial_mood': journalData['initial_mood'],
      'final_mood': journalData['final_mood'],
      'mood_improved': journalData['mood_improved'],
    };
  }
}
