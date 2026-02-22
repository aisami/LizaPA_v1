import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'consolidator.dart';
import 'db.dart';
import 'embeddings.dart';
import 'exporter.dart';
import 'models.dart';
import 'retrieval.dart';

class MemoryService {
  final MemoryDb db;
  final EmbeddingsProvider embeddings;
  final String dataDir;

  MemoryService._(this.db, this.embeddings, this.dataDir);

  static Future<MemoryService> open({
    required String dataDir,
    EmbeddingsProvider? embeddings,
    String? openAiApiKey,
  }) async {
    Directory(dataDir).createSync(recursive: true);
    final dbPath = p.join(dataDir, 'memory.sqlite');
    final provider = embeddings ?? defaultEmbeddingsProvider(openAiApiKey: openAiApiKey);
    return MemoryService._(MemoryDb(dbPath), provider, dataDir);
  }

  void dispose() => db.dispose();

  String get dataDirectory => dataDir;

  Future<void> startAuthorizedSession({
    required String sessionId,
    required DateTime startedAt,
    required bool authorizedByUser,
    List<String> subjects = const [],
  }) async {
    db.raw.execute(
      'INSERT OR REPLACE INTO sessions(id, started_at, ended_at, subjects, summary, turn_count) VALUES (?,?,?,?,?,?)',
      [sessionId, startedAt.toIso8601String(), null, jsonEncode(subjects), null, 0],
    );
    db.raw.execute(
      'INSERT OR REPLACE INTO session_consent(session_id, authorized_by_user, authorized_at, revoked_at) VALUES (?,?,?,?)',
      [sessionId, authorizedByUser ? 1 : 0, startedAt.toIso8601String(), null],
    );
  }

  Future<void> revokeSessionConsent({
    required String sessionId,
    DateTime? revokedAt,
  }) async {
    final ts = (revokedAt ?? DateTime.now().toUtc()).toIso8601String();
    db.raw.execute('UPDATE session_consent SET revoked_at=? WHERE session_id=?', [ts, sessionId]);
  }

  Future<void> finalizeSession({
    required String sessionId,
    DateTime? endedAt,
    String? summary,
  }) async {
    final end = (endedAt ?? DateTime.now().toUtc()).toIso8601String();
    db.raw.execute('UPDATE sessions SET ended_at=?, summary=COALESCE(?, summary) WHERE id=?', [end, summary, sessionId]);
  }

  Future<void> enrollSpeaker({
    required String id,
    required String displayName,
    bool isUser = false,
    EnrollmentStatus enrollmentStatus = EnrollmentStatus.enrolled,
    DateTime? now,
  }) async {
    final ts = now ?? DateTime.now().toUtc();
    db.raw.execute(
      'INSERT OR REPLACE INTO speakers(id, display_name, is_user, enrollment_status, created_at, updated_at) VALUES (?,?,?,?,?,?)',
      [
        id,
        displayName,
        isUser ? 1 : 0,
        enrollmentStatus.name,
        ts.toIso8601String(),
        ts.toIso8601String(),
      ],
    );
  }

  Future<void> appendConversationSegment({
    required String id,
    required String sessionId,
    String? speakerId,
    required String speakerLabel,
    required String languageCode,
    required int startMs,
    required int endMs,
    required String text,
    required double asrConf,
    required double diarConf,
    String? audioBlobRef,
    DateTime? createdAt,
    bool computeEmbedding = true,
  }) async {
    final consent = _sessionAuthorized(sessionId);
    if (!consent) {
      throw StateError('Session $sessionId is not authorized for capture.');
    }
    final ts = createdAt ?? DateTime.now().toUtc();
    List<double>? emb;
    if (computeEmbedding) emb = await embeddings.embed(text);
    db.raw.execute(
      'INSERT OR REPLACE INTO conversation_segments(id, session_id, speaker_id, speaker_label, language_code, start_ms, end_ms, text, asr_conf, diar_conf, embedding, audio_blob_ref, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [
        id,
        sessionId,
        speakerId,
        speakerLabel,
        languageCode,
        startMs,
        endMs,
        text,
        asrConf,
        diarConf,
        emb == null ? null : jsonEncode(emb),
        audioBlobRef,
        ts.toIso8601String(),
      ],
    );
    _touchSession(sessionId, ts);
  }

  Future<void> attachAudioAsset({
    required String id,
    required String sessionId,
    required String storageUri,
    required String encryptionKeyId,
    required int durationMs,
    required DateTime retentionUntil,
    DateTime? createdAt,
  }) async {
    final ts = createdAt ?? DateTime.now().toUtc();
    db.raw.execute(
      'INSERT OR REPLACE INTO audio_assets(id, session_id, storage_uri, encryption_key_id, duration_ms, created_at, retention_until) VALUES (?,?,?,?,?,?,?)',
      [
        id,
        sessionId,
        storageUri,
        encryptionKeyId,
        durationMs,
        ts.toIso8601String(),
        retentionUntil.toIso8601String(),
      ],
    );
  }

  Future<void> writeUtterance({
    required String id,
    required String sessionId,
    required Role role,
    required String text,
    required DateTime ts,
    required List<String> subjects,
    required double asrConf,
    double? affect,
    double? salience,
    bool computeEmbedding = true,
  }) async {
    List<double>? emb;
    if (computeEmbedding) emb = await embeddings.embed(text);
    db.raw.execute(
      'INSERT OR REPLACE INTO utterances(id, session_id, role, text, ts, subjects, asr_conf, affect, salience, embedding) VALUES (?,?,?,?,?,?,?,?,?,?)',
      [
        id,
        sessionId,
        role.name,
        text,
        ts.toIso8601String(),
        jsonEncode(subjects),
        asrConf,
        affect,
        salience,
        emb == null ? null : jsonEncode(emb),
      ],
    );

    _touchSession(sessionId, ts);
    for (final s in subjects) {
      _touchSubject(s, ts);
    }
  }

  Future<List<RetrievalItem>> searchContext({
    required String query,
    List<String> preferredSubjects = const [],
    int k = 12,
  }) async {
    final emb = await embeddings.embed(query);
    return Retriever(db.raw).search(
      RetrievalParams(
        query: query,
        queryEmbedding: emb,
        preferredSubjects: preferredSubjects,
        k: k,
      ),
    );
  }

  Future<List<RetrievalItem>> searchContextScoped({
    required String query,
    String? sessionId,
    List<String> speakerIds = const [],
    List<String> languages = const [],
    int k = 12,
  }) async {
    final qEmb = await embeddings.embed(query);
    final out = <RetrievalItem>[];
    out.addAll(_searchSegments(
      query: query,
      queryEmbedding: qEmb,
      sessionId: sessionId,
      speakerIds: speakerIds,
      languages: languages,
      k: k * 2,
    ));

    if (out.length < k) {
      final legacy = await searchContext(query: query, preferredSubjects: const [], k: k);
      out.addAll(legacy);
    }
    out.sort((a, b) => b.score.compareTo(a.score));

    final dedup = <String, RetrievalItem>{};
    for (final it in out) {
      dedup.putIfAbsent(it.id, () => it);
      if (dedup.length >= k) break;
    }
    return dedup.values.toList();
  }

  List<RetrievalItem> _searchSegments({
    required String query,
    required List<double> queryEmbedding,
    String? sessionId,
    List<String> speakerIds = const [],
    List<String> languages = const [],
    int k = 24,
  }) {
    final where = <String>["conversation_segments_fts MATCH ?"];
    final args = <Object?>[query];

    if (sessionId != null && sessionId.isNotEmpty) {
      where.add('s.session_id = ?');
      args.add(sessionId);
    }
    if (speakerIds.isNotEmpty) {
      where.add('s.speaker_id IN (${List.filled(speakerIds.length, '?').join(',')})');
      args.addAll(speakerIds);
    }
    if (languages.isNotEmpty) {
      where.add('s.language_code IN (${List.filled(languages.length, '?').join(',')})');
      args.addAll(languages);
    }
    args.add(k);

    final rows = db.raw.select(
      '''
      SELECT s.id, s.session_id, s.speaker_id, sp.display_name, s.speaker_label, s.language_code,
             s.text, s.created_at, s.embedding, s.asr_conf, s.diar_conf
      FROM conversation_segments s
      JOIN conversation_segments_fts f ON s.rowid = f.rowid
      LEFT JOIN speakers sp ON s.speaker_id = sp.id
      WHERE ${where.join(' AND ')}
      LIMIT ?
      ''',
      args,
    );

    final out = <RetrievalItem>[];
    for (final r in rows) {
      final ts = DateTime.parse(r['created_at'] as String);
      final segmentEmb = _decodeEmbedding(r['embedding']);
      final sim = segmentEmb == null ? 0.0 : cosine(segmentEmb, queryEmbedding);
      final ageDays = DateTime.now().toUtc().difference(ts).inHours / 24.0;
      final recency = 1.0 / (1.0 + ageDays / 7.0);
      final asrConf = (r['asr_conf'] as num?)?.toDouble() ?? 0.0;
      final diarConf = (r['diar_conf'] as num?)?.toDouble() ?? 0.0;
      final scopeBoost = (sessionId != null && sessionId == (r['session_id'] as String)) ? 0.25 : 0.0;
      final score = 0.45 * sim + 0.20 * recency + 0.20 * asrConf + 0.15 * diarConf + scopeBoost;

      out.add(
        RetrievalItem(
          id: r['id'] as String,
          type: 'segment',
          sourceType: 'conversation_segment',
          subject: (r['speaker_label'] as String).isEmpty ? 'conversation' : r['speaker_label'] as String,
          text: r['text'] as String,
          ts: ts,
          score: score,
          sessionId: r['session_id'] as String,
          speakerId: r['speaker_id'] as String?,
          speakerName: r['display_name'] as String?,
          languageCode: r['language_code'] as String?,
        ),
      );
    }
    return out;
  }

  List<double>? _decodeEmbedding(Object? encoded) {
    if (encoded == null) return null;
    try {
      return (jsonDecode(encoded as String) as List).cast<num>().map((e) => e.toDouble()).toList();
    } catch (_) {
      return null;
    }
  }

  bool _sessionAuthorized(String sessionId) {
    final row = db.raw.select(
      'SELECT authorized_by_user, revoked_at FROM session_consent WHERE session_id=?',
      [sessionId],
    ).firstOrNull;
    if (row == null) return false;
    final auth = (row['authorized_by_user'] as num?)?.toInt() == 1;
    final revoked = row['revoked_at'] != null;
    return auth && !revoked;
  }

  void _touchSession(String id, DateTime ts) {
    final row = db.raw.select('SELECT id, turn_count FROM sessions WHERE id=?', [id]).firstOrNull;
    if (row == null) {
      db.raw.execute(
        'INSERT INTO sessions(id, started_at, ended_at, subjects, summary, turn_count) VALUES (?,?,?,?,?,?)',
        [id, ts.toIso8601String(), null, jsonEncode(<String>[]), null, 1],
      );
    } else {
      db.raw.execute(
        'UPDATE sessions SET ended_at=?, turn_count=? WHERE id=?',
        [ts.toIso8601String(), (row['turn_count'] as int) + 1, id],
      );
    }
  }

  void _touchSubject(String name, DateTime ts) {
    final row = db.raw.select('SELECT id FROM subjects WHERE id=?', [name]).firstOrNull;
    if (row == null) {
      db.raw.execute(
        'INSERT INTO subjects(id, name, description, created_at, last_active_at, pins) VALUES (?,?,?,?,?,?)',
        [name, name, null, ts.toIso8601String(), ts.toIso8601String(), jsonEncode(<String>[])],
      );
    } else {
      db.raw.execute('UPDATE subjects SET last_active_at=? WHERE id=?', [ts.toIso8601String(), name]);
    }
  }

  void consolidateNightly() {
    Consolidator(db.raw).consolidateNightly(DateTime.now().toUtc());
  }

  Future<void> applyRetentionPolicy({
    DateTime? nowUtc,
    Duration shortTermTtl = const Duration(days: 7),
    Duration mediumTermTtl = const Duration(days: 90),
    Duration longTermTtl = const Duration(days: 365),
  }) async {
    final now = nowUtc ?? DateTime.now().toUtc();
    final shortCutoff = now.subtract(shortTermTtl).toIso8601String();
    final mediumCutoff = now.subtract(mediumTermTtl).toIso8601String();
    final longCutoff = now.subtract(longTermTtl).toIso8601String();

    db.raw.execute('DELETE FROM conversation_segments WHERE created_at < ?', [shortCutoff]);
    db.raw.execute("DELETE FROM mem_notes WHERE period='mediumTerm' AND ts < ?", [mediumCutoff]);
    db.raw.execute("DELETE FROM mem_notes WHERE period='longTerm' AND ts < ?", [longCutoff]);
    db.raw.execute('DELETE FROM audio_assets WHERE retention_until <= ?', [now.toIso8601String()]);
  }

  Future<void> exportTextFiles() async {
    await MemoryExporter(db.raw, dataDir).exportAll();
  }

  void forgetSubject(String subjectId) {
    final rows = db.raw.select('SELECT id, subjects FROM utterances');
    final del = db.raw.prepare('DELETE FROM utterances WHERE id=?');
    try {
      for (final r in rows) {
        final subs = (jsonDecode(r['subjects'] as String) as List).cast<String>();
        if (subs.contains(subjectId)) {
          del.execute([r['id']]);
        }
      }
    } finally {
      del.dispose();
    }
    db.raw.execute('DELETE FROM mem_notes WHERE subject_id=?', [subjectId]);
    db.raw.execute('DELETE FROM subjects WHERE id=?', [subjectId]);
  }

  void wipeAll() {
    db.raw.execute('DELETE FROM conversation_segments');
    db.raw.execute('DELETE FROM audio_assets');
    db.raw.execute('DELETE FROM session_consent');
    db.raw.execute('DELETE FROM speakers');
    db.raw.execute('DELETE FROM utterances');
    db.raw.execute('DELETE FROM mem_notes');
    db.raw.execute('DELETE FROM sessions');
    db.raw.execute('DELETE FROM subjects');
    try {
      final short = File(p.join(dataDir, 'short_memory.txt'));
      final med = File(p.join(dataDir, 'medium_memory.txt'));
      final longf = File(p.join(dataDir, 'long_memory.txt'));
      if (short.existsSync()) short.deleteSync();
      if (med.existsSync()) med.deleteSync();
      if (longf.existsSync()) longf.deleteSync();
    } catch (_) {}
  }
}

extension FirstOrNull<E> on List<E> {
  E? get firstOrNull => isEmpty ? null : first;
}
