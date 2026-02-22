import 'dart:convert';

import 'package:http/http.dart' as http;

abstract class EmbeddingsProvider {
  Future<List<double>> embed(String text);
}

class OpenAiEmbeddings implements EmbeddingsProvider {
  final String apiKey;
  final String model;
  OpenAiEmbeddings({required this.apiKey, this.model = 'text-embedding-3-small'});

  @override
  Future<List<double>> embed(String text) async {
    final uri = Uri.parse('https://api.openai.com/v1/embeddings');
    final resp = await http.post(
      uri,
      headers: {
        'Authorization': 'Bearer $apiKey',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'input': text,
        'model': model,
      }),
    );
    if (resp.statusCode != 200) {
      throw Exception('Embeddings HTTP ${resp.statusCode}: ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final vec = (data['data'][0]['embedding'] as List).cast<num>().map((e) => e.toDouble()).toList();
    return vec;
  }
}

class LocalHashEmbeddings implements EmbeddingsProvider {
  // Very lightweight hashing-based embedding fallback.
  final int dim;
  LocalHashEmbeddings({this.dim = 128});

  @override
  Future<List<double>> embed(String text) async {
    final tokens = _basicTokens(text);
    final vec = List<double>.filled(dim, 0);
    for (final t in tokens) {
      final h = _hash(t) % dim;
      vec[h] += 1.0;
    }
    // L2 normalize
    double norm = 0.0;
    for (final v in vec) norm += v * v;
    norm = norm == 0 ? 1.0 : Math.sqrt(norm);
    for (var i = 0; i < vec.length; i++) vec[i] /= norm;
    return vec;
  }

  List<String> _basicTokens(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
      .split(RegExp(r'\s+'))
      .where((e) => e.isNotEmpty)
      .toList();

  int _hash(String s) {
    int h = 0;
    for (int i = 0; i < s.length; i++) {
      h = 31 * h + s.codeUnitAt(i);
    }
    return h & 0x7fffffff;
  }
}

class Math {
  static double sqrt(double x) {
    if (x <= 0) return 0;
    double z = x;
    double guess = x / 2.0;
    for (int i = 0; i < 6; i++) {
      if (guess == 0) return 0;
      guess = (guess + z / guess) / 2.0;
    }
    return guess;
  }
}

EmbeddingsProvider defaultEmbeddingsProvider({String? openAiApiKey}) {
  final key = openAiApiKey?.trim();
  if (key != null && key.isNotEmpty) return OpenAiEmbeddings(apiKey: key);
  return LocalHashEmbeddings();
}
