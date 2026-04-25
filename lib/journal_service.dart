import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:supabase/supabase.dart';

import 'supabase_client.dart';

const _moodVocabulary = [
  'happy',
  'sad',
  'anxious',
  'calm',
  'mixed',
  'angry',
  'hopeful',
];

/// Generates journal summaries with initial/final mood and stores them
/// in [journal_entries] — using Groq's free LLM API.
class JournalService {
  final String _apiKey;

  // Groq: free Llama 3.3 70B — 14,400 req/day free tier
  static const _model    = 'llama-3.3-70b-versatile';
  static const _endpoint = 'https://api.groq.com/openai/v1/chat/completions';

  JournalService({required String apiKey}) : _apiKey = apiKey;

  SupabaseClient get _db => SupabaseClientSingleton.instance;

  Future<Map<String, dynamic>> generateAndSave({
    required String userId,
    required DateTime date,
    required List<Map<String, dynamic>> messages,
    bool isAutoSaved = false,
  }) async {
    if (messages.isEmpty) {
      return {'skipped': true, 'reason': 'No messages to analyse.'};
    }

    final transcript = _buildTranscript(messages);

    final prompt = '''
You are a mood analyst reviewing a conversation between a user and Pip, a caring penguin companion.

CONVERSATION TRANSCRIPT:
$transcript

Analyse the emotional journey from start to finish. Respond with ONLY a valid JSON object — no markdown, no extra text:
{
  "summary_text": "<2-3 sentence narrative of the user's emotional journey today>",
  "initial_mood": "<how the user felt at the VERY START — exactly one of: ${_moodVocabulary.join(', ')}>",
  "final_mood": "<how the user felt by the END — exactly one of: ${_moodVocabulary.join(', ')}>",
  "mood_improved": <true if final_mood reflects a more positive state than initial_mood, otherwise false>
}
''';

    Map<String, dynamic> parsed;
    try {
      final response = await http.post(
        Uri.parse(_endpoint),
        headers: {
          'Authorization': 'Bearer $_apiKey',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'model': _model,
          'messages': [
            {'role': 'user', 'content': prompt},
          ],
          'temperature': 0.4,
          'max_tokens': 512,
        }),
      );

      if (response.statusCode != 200) {
        throw Exception(
          'Groq error ${response.statusCode}: ${response.body}',
        );
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final raw =
          (data['choices'] as List).first['message']['content'] as String? ??
          '';
      final cleaned = raw
          .replaceAll(RegExp(r'```json\s*'), '')
          .replaceAll(RegExp(r'```\s*'), '')
          .trim();

      parsed = jsonDecode(cleaned) as Map<String, dynamic>;
    } catch (e) {
      stderr.writeln('[JournalService] Groq/parse error: $e');
      rethrow;
    }

    final initialMood  = _validateMood(parsed['initial_mood'] as String?);
    final finalMood    = _validateMood(parsed['final_mood'] as String?);
    final summaryText  = parsed['summary_text'] as String? ?? '';
    final moodImproved = parsed['mood_improved'] as bool? ?? false;

    await _db.from('journal_entries').insert({
      'user_id':      userId,
      'summary_text': summaryText,
      'initial_mood': initialMood,
      'final_mood':   finalMood,
      'is_auto_saved': isAutoSaved,
      'created_at':
          DateTime.utc(date.year, date.month, date.day).toIso8601String(),
    });

    stdout.writeln(
      '[Journal] 📓 Saved for $userId — $initialMood → $finalMood '
      '(improved: $moodImproved, auto: $isAutoSaved)',
    );

    return {
      'summary_text':  summaryText,
      'initial_mood':  initialMood,
      'final_mood':    finalMood,
      'mood_improved': moodImproved,
    };
  }

  String _validateMood(String? mood) =>
      _moodVocabulary.contains(mood) ? mood! : 'mixed';

  String _buildTranscript(List<Map<String, dynamic>> messages) {
    final buf = StringBuffer();
    for (final m in messages) {
      final role = m['role'] == 'user' ? 'User' : 'Pip';
      buf.writeln('$role: ${m['content'] ?? ''}');
    }
    return buf.toString().trim();
  }
}
