import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'models.dart';

class RetrievalParams {
  final String query;
  final List<double>? queryEmbedding;
  final List<String> preferredSubjects;
  final int k;
  RetrievalParams({
    required this.query,
    this.queryEmbedding,
    this.preferredSubjects = const [],
    this.k = 12,
  });
}

class Retriever {
  final Database db;
  Retriever(this.db);

  List<RetrievalItem> search(RetrievalParams p) {
    final items = <RetrievalItem>[];

    // 1) FTS search on utterances and notes
    final ftsUtter = db.select(
        "SELECT u.id, u.text, u.ts, u.subjects FROM utterances u JOIN utterances_fts f ON (u.rowid=f.rowid) WHERE utterances_fts MATCH ? LIMIT 50",
        [p.query]);
    for (final r in ftsUtter) {
      final subs = (jsonDecode(r['subjects'] as String) as List).cast<String>();
      items.add(RetrievalItem(
        id: r['id'] as String,
        type: 'utterance',
        sourceType: 'utterance',
        subject: subs.isNotEmpty ? subs.first : 'general',
        text: r['text'] as String,
        ts: DateTime.parse(r['ts'] as String),
        score: 0,
      ));
    }

    final ftsNotes = db.select(
        "SELECT n.id, n.text, n.ts, n.subject_id, n.period FROM mem_notes n JOIN mem_notes_fts f ON (n.rowid=f.rowid) WHERE mem_notes_fts MATCH ? LIMIT 50",
        [p.query]);
    for (final r in ftsNotes) {
      items.add(RetrievalItem(
        id: r['id'] as String,
        type: 'note',
        sourceType: 'memory_note',
        subject: r['subject_id'] as String,
        text: r['text'] as String,
        ts: DateTime.parse(r['ts'] as String),
        period: _periodFromName(r['period'] as String),
        score: 0,
      ));
    }

    final ftsSegments = db.select(
      '''
      SELECT s.id, s.text, s.created_at, s.session_id, s.speaker_id, s.speaker_label, s.language_code, sp.display_name
      FROM conversation_segments s
      JOIN conversation_segments_fts f ON (s.rowid=f.rowid)
      LEFT JOIN speakers sp ON s.speaker_id = sp.id
      WHERE conversation_segments_fts MATCH ?
      LIMIT 50
      ''',
      [p.query],
    );
    for (final r in ftsSegments) {
      items.add(
        RetrievalItem(
          id: r['id'] as String,
          type: 'segment',
          sourceType: 'conversation_segment',
          subject: (r['speaker_label'] as String?) ?? 'conversation',
          text: r['text'] as String,
          ts: DateTime.parse(r['created_at'] as String),
          score: 0,
          sessionId: r['session_id'] as String?,
          speakerId: r['speaker_id'] as String?,
          speakerName: r['display_name'] as String?,
          languageCode: r['language_code'] as String?,
        ),
      );
    }

    // 2) Vector re-score if embedding available
    if (p.queryEmbedding != null) {
      for (var i = 0; i < items.length; i++) {
        final it = items[i];
        double sim = 0.0;
        if (it.type == 'utterance') {
          final row = db.select('SELECT embedding, salience FROM utterances WHERE id=?', [it.id]).firstOrNull;
          if (row != null && row['embedding'] != null) {
            final emb = (jsonDecode(row['embedding'] as String) as List).cast<num>().map((e) => e.toDouble()).toList();
            sim = cosine(emb, p.queryEmbedding!);
          }
        } else {
          final row = db.select('SELECT centroid_embedding, salience FROM mem_notes WHERE id=?', [it.id]).firstOrNull;
          if (row != null && row['centroid_embedding'] != null) {
            final emb = (jsonDecode(row['centroid_embedding'] as String) as List).cast<num>().map((e) => e.toDouble()).toList();
            sim = cosine(emb, p.queryEmbedding!);
          }
        }
        // 3) Recency + salience weighting
        final ageDays = DateTime.now().difference(it.ts).inHours / 24.0;
        final recency = 1.0 / (1.0 + ageDays / 7.0); // 1 at 0d, ~0.5 at 7d
        final salience = _salienceForItem(db, it);
        final subjectBoost = p.preferredSubjects.contains(it.subject) ? 0.15 : 0.0;
        final speakerBoost = (it.speakerId != null && p.preferredSubjects.contains(it.speakerId)) ? 0.15 : 0.0;

        final score = 0.45 * sim + 0.25 * recency + 0.20 * salience + subjectBoost + speakerBoost;
        items[i] = RetrievalItem(
          id: it.id,
          type: it.type,
          sourceType: it.sourceType,
          subject: it.subject,
          text: it.text,
          ts: it.ts,
          period: it.period,
          score: score,
          sessionId: it.sessionId,
          speakerId: it.speakerId,
          speakerName: it.speakerName,
          languageCode: it.languageCode,
        );
      }
    }

    // 4) De-dup and choose top-k
    final byId = <String, RetrievalItem>{};
    for (final it in items) {
      final prev = byId[it.id];
      if (prev == null || it.score > prev.score) {
        byId[it.id] = it;
      }
    }
    final ranked = byId.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    return ranked.take(p.k).toList();
  }

  double _salienceForItem(Database db, RetrievalItem it) {
    if (it.type == 'utterance') {
      final row = db.select('SELECT salience FROM utterances WHERE id=?', [it.id]).firstOrNull;
      return (row?['salience'] as num?)?.toDouble() ?? 0.2;
    } else if (it.type == 'segment') {
      final row = db.select('SELECT asr_conf, diar_conf FROM conversation_segments WHERE id=?', [it.id]).firstOrNull;
      final asr = (row?['asr_conf'] as num?)?.toDouble() ?? 0.5;
      final diar = (row?['diar_conf'] as num?)?.toDouble() ?? 0.5;
      return (asr + diar) / 2.0;
    } else {
      final row = db.select('SELECT salience FROM mem_notes WHERE id=?', [it.id]).firstOrNull;
      return (row?['salience'] as num?)?.toDouble() ?? 0.5;
    }
  }

  Period _periodFromName(String name) {
    switch (name) {
      case 'shortTerm':
        return Period.shortTerm;
      case 'mediumTerm':
        return Period.mediumTerm;
      case 'longTerm':
      default:
        return Period.longTerm;
    }
  }
}

extension FirstOrNull<E> on List<E> {
  E? get firstOrNull => isEmpty ? null : first;
}
