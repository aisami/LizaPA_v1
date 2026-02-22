import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

class SessionFinalizeSegment {
  final String id;
  final String? speakerId;
  final String speakerLabel;
  final String languageCode;
  final int startMs;
  final int endMs;
  final String text;
  final double asrConf;
  final double diarConf;

  SessionFinalizeSegment({
    required this.id,
    this.speakerId,
    required this.speakerLabel,
    required this.languageCode,
    required this.startMs,
    required this.endMs,
    required this.text,
    required this.asrConf,
    required this.diarConf,
  });

  factory SessionFinalizeSegment.fromJson(Map<String, dynamic> json) {
    return SessionFinalizeSegment(
      id: json['id'] as String,
      speakerId: json['speaker_id'] as String?,
      speakerLabel: (json['speaker_label'] as String?) ?? 'unknown',
      languageCode: (json['language_code'] as String?) ?? 'und',
      startMs: (json['start_ms'] as num?)?.toInt() ?? 0,
      endMs: (json['end_ms'] as num?)?.toInt() ?? 0,
      text: (json['text'] as String?) ?? '',
      asrConf: (json['asr_conf'] as num?)?.toDouble() ?? 0,
      diarConf: (json['diar_conf'] as num?)?.toDouble() ?? 0,
    );
  }
}

class QueryResponse {
  final String answerText;
  final String? answerAudioUrl;
  final List<String> sourceIds;

  QueryResponse({
    required this.answerText,
    required this.sourceIds,
    this.answerAudioUrl,
  });

  factory QueryResponse.fromJson(Map<String, dynamic> json) {
    final src = (json['source_ids'] as List?)?.cast<String>() ?? const <String>[];
    return QueryResponse(
      answerText: (json['answer_text'] as String?) ?? '',
      answerAudioUrl: json['answer_audio_url'] as String?,
      sourceIds: src,
    );
  }
}

class LizaApiClient {
  final String baseUrl;
  final http.Client _http;

  LizaApiClient({
    required this.baseUrl,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Future<String> createSession({
    required String sessionId,
    required bool authorizedByUser,
    required DateTime startedAt,
  }) async {
    final body = jsonEncode({
      'session_id': sessionId,
      'authorized_by_user': authorizedByUser,
      'started_at': startedAt.toIso8601String(),
    });
    final resp = await _http.post(
      _uri('/v1/sessions'),
      headers: {'Content-Type': 'application/json'},
      body: body,
    );
    if (resp.statusCode >= 300) {
      throw Exception('createSession failed ${resp.statusCode}: ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (data['session_id'] as String?) ?? sessionId;
  }

  Future<void> uploadAudioChunk({
    required String sessionId,
    required Uint8List bytes,
    required int index,
    String? pseudoTranscript,
  }) async {
    final body = jsonEncode({
      'chunk_index': index,
      'audio_b64': base64Encode(bytes),
      if (pseudoTranscript != null && pseudoTranscript.trim().isNotEmpty) 'pseudo_transcript': pseudoTranscript.trim(),
    });
    final resp = await _http.post(
      _uri('/v1/sessions/$sessionId/audio-chunks'),
      headers: {'Content-Type': 'application/json'},
      body: body,
    );
    if (resp.statusCode >= 300) {
      throw Exception('uploadAudioChunk failed ${resp.statusCode}: ${resp.body}');
    }
  }

  Future<List<SessionFinalizeSegment>> finalizeSession({
    required String sessionId,
    bool revoked = false,
  }) async {
    final resp = await _http.post(
      _uri('/v1/sessions/$sessionId/finalize'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'revoked': revoked}),
    );
    if (resp.statusCode >= 300) {
      throw Exception('finalizeSession failed ${resp.statusCode}: ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final raw = (data['segments'] as List?) ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .map(SessionFinalizeSegment.fromJson)
        .toList();
  }

  Future<void> enrollSpeaker({
    required String speakerId,
    required String displayName,
    required bool isUser,
    required Uint8List sampleAudio,
  }) async {
    final body = jsonEncode({
      'speaker_id': speakerId,
      'display_name': displayName,
      'is_user': isUser,
      'sample_audio_b64': base64Encode(sampleAudio),
    });
    final resp = await _http.post(
      _uri('/v1/speakers/enroll'),
      headers: {'Content-Type': 'application/json'},
      body: body,
    );
    if (resp.statusCode >= 300) {
      throw Exception('enrollSpeaker failed ${resp.statusCode}: ${resp.body}');
    }
  }

  Future<QueryResponse> query({
    required String queryText,
    String? sessionId,
    List<String> speakerIds = const [],
    List<String> languages = const [],
  }) async {
    final body = jsonEncode({
      'query': queryText,
      'session_id': sessionId,
      'speaker_ids': speakerIds,
      'languages': languages,
    });
    final resp = await _http.post(
      _uri('/v1/query'),
      headers: {'Content-Type': 'application/json'},
      body: body,
    );
    if (resp.statusCode >= 300) {
      throw Exception('query failed ${resp.statusCode}: ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return QueryResponse.fromJson(data);
  }
}
