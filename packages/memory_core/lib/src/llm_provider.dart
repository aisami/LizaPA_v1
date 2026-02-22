import 'dart:convert';

import 'package:http/http.dart' as http;

abstract class LlmProvider {
  Future<String> chat({required String systemPrompt, required String contextText, required String userText});
  Stream<String> streamChat({required String systemPrompt, required String contextText, required String userText});
}

class OpenAiLlmProvider implements LlmProvider {
  final String apiKey;
  final String model;
  OpenAiLlmProvider({required this.apiKey, this.model = 'gpt-4o-mini'});

  @override
  Future<String> chat({required String systemPrompt, required String contextText, required String userText}) async {
    final uri = Uri.parse('https://api.openai.com/v1/chat/completions');
    final body = jsonEncode({
      'model': model,
      'temperature': 0.3,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': 'Context:\n$contextText'},
        {'role': 'user', 'content': userText}
      ]
    });
    final resp = await http.post(uri, headers: {
      'Authorization': 'Bearer $apiKey',
      'Content-Type': 'application/json',
    }, body: body).timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) {
      throw Exception('LLM error ${resp.statusCode}: ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return data['choices'][0]['message']['content'] as String;
  }

  @override
  Stream<String> streamChat({required String systemPrompt, required String contextText, required String userText}) async* {
    final uri = Uri.parse('https://api.openai.com/v1/chat/completions');
    final body = jsonEncode({
      'model': model,
      'temperature': 0.3,
      'stream': true,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': 'Context:\n$contextText'},
        {'role': 'user', 'content': userText}
      ]
    });
    final req = http.Request('POST', uri);
    req.headers.addAll({'Authorization': 'Bearer $apiKey', 'Content-Type': 'application/json'});
    req.body = body;
    final resp = await req.send();
    if (resp.statusCode != 200) {
      throw Exception('LLM stream error ${resp.statusCode}');
    }
    await for (final chunk in resp.stream.transform(utf8.decoder)) {
      for (final line in chunk.split('\n')) {
        if (line.isEmpty || !line.startsWith('data:')) continue;
        final data = line.substring(5).trim();
        if (data == '[DONE]') return;
        try {
          final obj = jsonDecode(data) as Map<String, dynamic>;
          final delta = obj['choices'][0]['delta'];
          final content = delta?['content'] as String?;
          if (content != null && content.isNotEmpty) yield content;
        } catch (_) {}
      }
    }
  }
}

class GrokLlmProvider implements LlmProvider {
  final String apiKey;
  final String model;
  final String baseUrl;
  GrokLlmProvider({
    required this.apiKey,
    this.model = 'grok-2-latest',
    this.baseUrl = 'https://api.x.ai',
  });

  @override
  Future<String> chat({required String systemPrompt, required String contextText, required String userText}) async {
    final uri = Uri.parse('$baseUrl/v1/chat/completions');
    final body = jsonEncode({
      'model': model,
      'temperature': 0.3,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': 'Context:\n$contextText'},
        {'role': 'user', 'content': userText}
      ]
    });
    final resp = await http.post(
      uri,
      headers: {
        'Authorization': 'Bearer $apiKey',
        'Content-Type': 'application/json',
      },
      body: body,
    ).timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) {
      throw Exception('Grok error ${resp.statusCode}: ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return data['choices'][0]['message']['content'] as String;
  }

  @override
  Stream<String> streamChat({required String systemPrompt, required String contextText, required String userText}) async* {
    final uri = Uri.parse('$baseUrl/v1/chat/completions');
    final body = jsonEncode({
      'model': model,
      'temperature': 0.3,
      'stream': true,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': 'Context:\n$contextText'},
        {'role': 'user', 'content': userText}
      ]
    });
    final req = http.Request('POST', uri);
    req.headers.addAll({
      'Authorization': 'Bearer $apiKey',
      'Content-Type': 'application/json',
    });
    req.body = body;
    final resp = await req.send();
    if (resp.statusCode != 200) {
      throw Exception('Grok stream error ${resp.statusCode}');
    }
    await for (final chunk in resp.stream.transform(utf8.decoder)) {
      for (final line in chunk.split('\n')) {
        if (line.isEmpty || !line.startsWith('data:')) continue;
        final data = line.substring(5).trim();
        if (data == '[DONE]') return;
        try {
          final obj = jsonDecode(data) as Map<String, dynamic>;
          final delta = obj['choices'][0]['delta'];
          final content = delta?['content'] as String?;
          if (content != null && content.isNotEmpty) yield content;
        } catch (_) {}
      }
    }
  }
}

class LlamaLlmProvider implements LlmProvider {
  // llama.cpp server with --api flag (OpenAI-compatible endpoints)
  final String baseUrl;
  final String model;
  LlamaLlmProvider({required this.baseUrl, this.model = 'gpt-oss-20b'});

  @override
  Future<String> chat({required String systemPrompt, required String contextText, required String userText}) async {
    final uri = Uri.parse('$baseUrl/v1/chat/completions');
    final body = jsonEncode({
      'model': model,
      'temperature': 0.3,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': 'Context:\n$contextText'},
        {'role': 'user', 'content': userText}
      ]
    });
    final resp = await http.post(uri, headers: {
      'Content-Type': 'application/json',
    }, body: body).timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) {
      throw Exception('LLM error ${resp.statusCode}: ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return data['choices'][0]['message']['content'] as String;
  }

  @override
  Stream<String> streamChat({required String systemPrompt, required String contextText, required String userText}) async* {
    final uri = Uri.parse('$baseUrl/v1/chat/completions');
    final body = jsonEncode({
      'model': model,
      'temperature': 0.2,
      'stream': true,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': 'Context:\n$contextText'},
        {'role': 'user', 'content': userText}
      ]
    });
    final req = http.Request('POST', uri);
    req.headers.addAll({'Content-Type': 'application/json'});
    req.body = body;
    final resp = await req.send();
    if (resp.statusCode != 200) {
      throw Exception('LLM stream error ${resp.statusCode}');
    }
    await for (final chunk in resp.stream.transform(utf8.decoder)) {
      for (final line in chunk.split('\n')) {
        if (line.isEmpty || !line.startsWith('data:')) continue;
        final data = line.substring(5).trim();
        if (data == '[DONE]') return;
        try {
          final obj = jsonDecode(data) as Map<String, dynamic>;
          final delta = obj['choices'][0]['delta'];
          final content = delta?['content'] as String?;
          if (content != null && content.isNotEmpty) yield content;
        } catch (_) {}
      }
    }
  }
}

LlmProvider? defaultLlmProviderFromConfig({
  String? grokApiKey,
  String? grokModel,
  String? grokBaseUrl,
  String? llamaBase,
  String? llamaModel,
  String? openAiApiKey,
}) {
  final grokKey = grokApiKey?.trim();
  if (grokKey != null && grokKey.isNotEmpty) {
    return GrokLlmProvider(
      apiKey: grokKey,
      model: (grokModel == null || grokModel.trim().isEmpty) ? 'grok-2-latest' : grokModel.trim(),
      baseUrl: (grokBaseUrl == null || grokBaseUrl.trim().isEmpty) ? 'https://api.x.ai' : grokBaseUrl.trim(),
    );
  }
  final lBase = llamaBase?.trim();
  if (lBase != null && lBase.isNotEmpty) {
    final model = (llamaModel == null || llamaModel.trim().isEmpty) ? 'gpt-oss-20b' : llamaModel.trim();
    return LlamaLlmProvider(baseUrl: lBase, model: model);
  }
  final openai = openAiApiKey?.trim();
  if (openai != null && openai.isNotEmpty) return OpenAiLlmProvider(apiKey: openai);
  return null;
}
