import 'dart:convert';
import 'dart:io';

import 'package:dotenv/dotenv.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

import '../lib/auth_service.dart';
import '../lib/chat_repository.dart';
import '../lib/journal_service.dart';
import '../lib/session_service.dart';
import '../lib/supabase_client.dart';
import '../lib/user_repository.dart';
import '../lib/service.dart';

// ---------------------------------------------------------------------------
// Globals
// ---------------------------------------------------------------------------

final _pipSessions = <String, GeminiService>{};

late final AuthService _auth;
late final UserRepository _userRepo;
late final ChatRepository _chatRepo;
late final SessionService _sessionService;

// ---------------------------------------------------------------------------
// Bootstrap
// ---------------------------------------------------------------------------

Future<void> main() async {
  final env = DotEnv(includePlatformEnvironment: true)..load();

  final openRouterKey = env['OPENROUTER_API_KEY'] ?? '';
  final groqKey       = env['GROQ_API_KEY'] ?? '';
  final supabaseUrl   = env['SUPABASE_URL'] ?? '';
  final supabaseKey   = env['SUPABASE_SERVICE_ROLE_KEY'] ?? '';

  if (openRouterKey.isEmpty || groqKey.isEmpty || supabaseUrl.isEmpty || supabaseKey.isEmpty) {
    stderr.writeln(
      '[ERROR] Missing env vars. Required in .env:\n'
      '  OPENROUTER_API_KEY, GROQ_API_KEY, SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY',
    );
    exit(1);
  }

  SupabaseClientSingleton.init(
    supabaseUrl: supabaseUrl,
    serviceRoleKey: supabaseKey,
  );
  stdout.writeln('[Boot] ✅ Supabase connected.');

  _auth = AuthService(
    supabaseUrl: supabaseUrl,
    serviceRoleKey: supabaseKey,
  );
  _userRepo = UserRepository();
  _chatRepo = ChatRepository();
  final journalService = JournalService(apiKey: groqKey);
  _sessionService = SessionService(
    chatRepo: _chatRepo,
    journalService: journalService,
    userRepo: _userRepo,
    sessions: _pipSessions,
    apiKey: openRouterKey,
  );

  // ---------------------------------------------------------------------------
  // Routes  (user_id always comes from the JWT, never from the request body)
  // ---------------------------------------------------------------------------

  final router = Router();

  // ── GET /health ───────────────────────────────────── no auth ──────────────
  router.get('/health', (_) => _ok({'status': 'ok', 'companion': 'Pip 🐧'}));

  // ── POST /user/onboard ────────────────────────────────────────────────────
  // Body: { "traits": { "mood": "anxious", "style": "reflective" } }
  // Stores user row + traits in DB. Safe to call multiple times (upsert).
  router.post('/user/onboard', _guard((req, uid) async {
    final body = await _body(req);
    final traits =
        (body?['traits'] as Map?)?.cast<String, dynamic>() ?? {};

    try {
      final existing = await _userRepo.getUser(uid);
      if (existing == null) await _userRepo.createUser(uid);
      await _userRepo.upsertTraits(uid, traits);
      return _ok({'user_id': uid, 'created': existing == null});
    } catch (e) {
      stderr.writeln('[ERROR] /user/onboard → $e');
      return _err('Onboard failed: $e', 500);
    }
  }));

  // ── GET /sessions/today ───────────────────────────────────────────────────
  // Cleans up any abandoned sessions from previous days (auto-journals them),
  // then returns today's sessions list.
  router.get('/sessions/today', _guard((req, uid) async {
    final cleaned = await _sessionService.cleanupAbandonedSessions(uid);
    final sessions = await _chatRepo.getTodaySessions(uid);
    return _ok({'sessions': sessions, 'abandoned_cleaned': cleaned});
  }));

  // ── POST /session/start ───────────────────────────────────────────────────
  // Creates a new chat_session row in DB. Awards +50 seeds on first session today.
  // Returns: { "session_id": "...", "seeds_gained": 0|50 }
  router.post('/session/start', _guard((req, uid) async {
    final result = await _sessionService.startSession(uid);
    return _ok(result);
  }));

  // ── GET /chat/history ─────────────────────────────────────────────────────
  // Query: ?session_id=<uuid>
  // Returns all messages for a session (for resuming conversations).
  router.get('/chat/history', _guard((req, uid) async {
    final sessionId =
        req.url.queryParameters['session_id']?.trim() ?? '';
    if (sessionId.isEmpty) {
      return _err('"session_id" query param required.', 400);
    }
    final messages = await _chatRepo.getAllMessagesForSession(sessionId);
    return _ok({'messages': messages});
  }));

  // ── POST /chat ────────────────────────────────────────────────────────────
  // Body: { "session_id": "...", "message": "..." }
  // Saves user message → gets Pip's reply → saves reply → returns reply.
  // Both messages are persisted to chat_messages in DB.
  router.post('/chat', _guard((req, uid) async {
    final body      = await _body(req);
    final sessionId = (body?['session_id'] as String?)?.trim() ?? '';
    final message   = (body?['message']    as String?)?.trim() ?? '';

    if (sessionId.isEmpty || message.isEmpty) {
      return _err('"session_id" and "message" are required.', 400);
    }

    try {
      final traits = await _userRepo.getTraits(uid);
      final pip    = await _sessionService.getOrCreatePip(
        sessionId, uid,
        userTraits: traits.isNotEmpty
            ? Map<String, dynamic>.from(traits)
            : null,
      );

      await _chatRepo.saveMessage(
          sessionId: sessionId, role: 'user', content: message);

      final reply = await pip.sendMessage(message);

      await _chatRepo.saveMessage(
          sessionId: sessionId, role: 'assistant', content: reply);

      return _ok({'reply': reply});
    } catch (e) {
      stderr.writeln('[ERROR] /chat → $e');
      return _err('Pip had trouble thinking: $e', 500);
    }
  }));

  // ── POST /session/end ─────────────────────────────────────────────────────
  // Body: { "session_id": "..." }
  // Runs Groq mood analysis on the full conversation, saves a journal_entry
  // row to DB (summary_text, initial_mood, final_mood), then deletes raw chat.
  // Returns: { "summary_text", "initial_mood", "final_mood", "mood_improved", "seeds_gained" }
  router.post('/session/end', _guard((req, uid) async {
    final body      = await _body(req);
    final sessionId = (body?['session_id'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) {
      return _err('"session_id" is required.', 400);
    }
    try {
      final result = await _sessionService.endSession(sessionId, uid);
      return _ok(result);
    } catch (e) {
      stderr.writeln('[ERROR] /session/end → $e');
      return _err('Failed to end session: $e', 500);
    }
  }));

  // ── 404 ───────────────────────────────────────────────────────────────────
  router.all('/<ignored|.*>', (_) => _err('Route not found.', 404));

  // ---------------------------------------------------------------------------
  // Start
  // ---------------------------------------------------------------------------

  final handler = Pipeline()
      .addMiddleware(_cors())
      .addMiddleware(logRequests())
      .addHandler(router.call);

  final port   = int.tryParse(Platform.environment['PORT'] ?? '8080') ?? 8080;
  final server = await shelf_io.serve(handler, InternetAddress.anyIPv4, port);

  stdout.writeln('\n[Server] 🐧 Pip is live on http://0.0.0.0:${server.port}');
  stdout.writeln('──────────────────────────────────────────');
  stdout.writeln('  GET  /health           no auth');
  stdout.writeln('  POST /user/onboard     → DB: users + user_traits');
  stdout.writeln('  GET  /sessions/today   → DB: chat_sessions');
  stdout.writeln('  POST /session/start    → DB: chat_sessions');
  stdout.writeln('  GET  /chat/history     → DB: chat_messages');
  stdout.writeln('  POST /chat             → DB: chat_messages (user + Pip)');
  stdout.writeln('  POST /session/end      → DB: journal_entries (mood + summary)');
  stdout.writeln('  All routes (except /health) require:');
  stdout.writeln('  Authorization: Bearer <supabase_access_token>');
  stdout.writeln('──────────────────────────────────────────');
  stdout.writeln('[Config] 🤖 Chat    → OpenRouter  (Gemma 4 31B + fallbacks)');
  stdout.writeln('[Config] 📓 Journal → Groq        (llama-3.3-70b-versatile)');
}

// ---------------------------------------------------------------------------
// Auth guard
// ---------------------------------------------------------------------------

typedef _Handler = Future<Response> Function(Request req, String uid);

Handler _guard(_Handler inner) {
  return (Request req) async {
    final header = req.headers['authorization'] ?? '';
    if (!header.startsWith('Bearer ')) {
      return _err('Missing Authorization: Bearer <token> header.', 401);
    }
    final token = header.substring(7).trim();
    try {
      final uid = await _auth.verifyToken(token);
      return inner(req, uid);
    } on AuthException catch (e) {
      return _err(e.message, 401);
    } catch (e) {
      stderr.writeln('[Auth] $e');
      return _err('Auth error.', 500);
    }
  };
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

Future<Map<String, dynamic>?> _body(Request req) async {
  try {
    return jsonDecode(await req.readAsString()) as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}

Response _ok(Map<String, dynamic> data) => Response.ok(
      jsonEncode(data),
      headers: {HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8'},
    );

Response _err(String message, int status) => Response(
      status,
      body: jsonEncode({'error': message}),
      headers: {HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8'},
    );

Middleware _cors() {
  const h = {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    'Access-Control-Allow-Headers': 'Content-Type, Authorization',
  };
  return (inner) => (req) async {
        if (req.method == 'OPTIONS') return Response.ok('', headers: h);
        return (await inner(req)).change(headers: h);
      };
}