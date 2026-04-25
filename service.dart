import 'dart:io';

import 'package:google_generative_ai/google_generative_ai.dart';

/// Wraps Gemini 2.0 Flash with Pip's penguin personality.
/// One instance per chat session — maintains conversation history.
class GeminiService {
  late final GenerativeModel _model;
  late ChatSession _chat;
  bool _initialized = false;

  // ── Initialise ────────────────────────────────────────────────────────────

  /// Loads [instructionsPath] as Pip's system prompt, optionally enriched
  /// with [userContext] (personality quiz traits) so Pip knows who she is
  /// talking to from the very first message.
  Future<void> init({
    required String apiKey,
    String instructionsPath = 'instructions.txt',
    String? userContext,
  }) async {
    if (apiKey.isEmpty) {
      throw StateError('GEMINI_API_KEY is empty. Check your .env file.');
    }

    final file = File(instructionsPath);
    if (!file.existsSync()) {
      throw StateError(
        'instructions.txt not found at "$instructionsPath". '
        'Make sure the file exists in the project root.',
      );
    }

    var systemPrompt = await file.readAsString();

    // Inject personality-quiz context so Pip tailors her responses.
    if (userContext != null && userContext.isNotEmpty) {
      systemPrompt +=
          '\n\n## User Context (from personality quiz)\n$userContext';
    }

    _model = GenerativeModel(
      model: 'gemini-2.0-flash',
      apiKey: apiKey,
      systemInstruction: Content.system(systemPrompt),
      generationConfig: GenerationConfig(
        temperature: 0.85, // warm, natural
        maxOutputTokens: 512,
      ),
    );

    _chat = _model.startChat();
    _initialized = true;
  }

  // ── Seed history ─────────────────────────────────────────────────────────

  /// Replays [priorMessages] into the chat session so Pip remembers context
  /// after a server restart. Each item must have 'role' and 'content'.
  void seedHistory(List<Map<String, String>> priorMessages) {
    if (!_initialized) {
      throw StateError('Call init() before seedHistory().');
    }
    if (priorMessages.isEmpty) return;

    final history = priorMessages.map((m) {
      final role = m['role'] == 'assistant' ? 'model' : 'user';
      return Content(role, [TextPart(m['content'] ?? '')]);
    }).toList();

    _chat = _model.startChat(history: history);
  }

  // ── Send message ──────────────────────────────────────────────────────────

  Future<String> sendMessage(String userMessage) async {
    if (!_initialized) {
      throw StateError('Call init() before sendMessage().');
    }
    if (userMessage.trim().isEmpty) {
      return "I'm right here 🐧 Whenever you're ready, I'm all ears!";
    }

    try {
      final response = await _chat.sendMessage(
        Content.text(userMessage.trim()),
      );
      final text = response.text;
      if (text == null || text.isEmpty) {
        return "Hmm, I got a little confused 🐧 Could you say that again?";
      }
      return text;
    } on GenerativeAIException catch (e) {
      throw Exception('Gemini API error: ${e.message}');
    } catch (e) {
      throw Exception('Unexpected Gemini error: $e');
    }
  }
}