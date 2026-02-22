import 'dart:convert';

import 'package:http/http.dart' as http;

class SubjectTaggerResult {
  final List<String> subjects;
  final bool explicitOverride;
  SubjectTaggerResult(this.subjects, {this.explicitOverride = false});
}

abstract class SubjectTagger {
  Future<SubjectTaggerResult> tag(String utterance);
}

class OpenAiSubjectTagger implements SubjectTagger {
  final String apiKey;
  OpenAiSubjectTagger(this.apiKey);
  @override
  Future<SubjectTaggerResult> tag(String utterance) async {
    // If user says: "tag this as X" -> explicit override
    final override = _extractOverride(utterance);
    if (override != null) return SubjectTaggerResult([override], explicitOverride: true);

    final uri = Uri.parse('https://api.openai.com/v1/chat/completions');
    final body = jsonEncode({
      'model': 'gpt-4o-mini',
      'temperature': 0.0,
      'messages': [
        {
          'role': 'system',
          'content': 'Return 1-3 short subject tags (kebab-case), JSON array only.'
        },
        {
          'role': 'user',
          'content': utterance
        }
      ]
    });
    final resp = await http.post(uri, headers: {
      'Authorization': 'Bearer $apiKey',
      'Content-Type': 'application/json',
    }, body: body);
    if (resp.statusCode != 200) {
      return LocalHeuristicTagger().tag(utterance);
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final msg = data['choices'][0]['message']['content'] as String;
    try {
      final arr = (jsonDecode(msg) as List).cast<String>();
      return SubjectTaggerResult(arr.take(3).toList());
    } catch (_) {
      return LocalHeuristicTagger().tag(utterance);
    }
  }

  String? _extractOverride(String text) {
    final m = RegExp(r'tag this as\s+([\w\- ]{2,40})', caseSensitive: false).firstMatch(text);
    if (m != null) {
      return m.group(1)!.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_');
    }
    return null;
  }
}

class LocalHeuristicTagger implements SubjectTagger {
  @override
  Future<SubjectTaggerResult> tag(String utterance) async {
    final override = RegExp(r'tag this as\s+([\w\- ]{2,40})', caseSensitive: false).firstMatch(utterance);
    if (override != null) {
      final v = override.group(1)!.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_');
      return SubjectTaggerResult([v], explicitOverride: true);
    }
    // naive keyword mapping
    final s = utterance.toLowerCase();
    final tags = <String>{};
    if (s.contains('coffee')) tags.add('coffee_preference');
    if (s.contains('gym') || s.contains('fitness')) tags.add('gym_membership');
    if (tags.isEmpty) {
      final first = s.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).take(1).map((e) => e.replaceAll(RegExp(r'[^a-z0-9_]'), '')).firstOrNull;
      tags.add(first == null || first.isEmpty ? 'general' : first);
    }
    return SubjectTaggerResult(tags.take(3).toList());
  }
}

extension FirstOrNull<E> on Iterable<E> {
  E? get firstOrNull => isEmpty ? null : first;
}

SubjectTagger defaultTagger({String? openAiApiKey}) {
  final key = openAiApiKey?.trim();
  if (key != null && key.isNotEmpty) return OpenAiSubjectTagger(key);
  return LocalHeuristicTagger();
}
