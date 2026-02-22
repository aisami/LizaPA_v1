import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'models.dart';

class Consolidator {
  final Database db;
  Consolidator(this.db);

  void consolidateNightly(DateTime nowUtc) {
    _promoteShortToMedium(nowUtc);
    _promoteMediumToLong(nowUtc);
  }

  void _promoteShortToMedium(DateTime nowUtc) {
    final cutoff = nowUtc.subtract(const Duration(days: 7));
    // Group utterances and conversation segments older than 7 days.
    final utter = db.select(
      'SELECT id, text, ts, subjects, salience FROM utterances WHERE ts <= ? ORDER BY ts ASC',
      [cutoff.toIso8601String()],
    );
    final segs = db.select(
      'SELECT id, text, created_at, speaker_label, asr_conf, diar_conf FROM conversation_segments WHERE created_at <= ? ORDER BY created_at ASC',
      [cutoff.toIso8601String()],
    );

    final bySubject = <String, List<Map<String, Object?>>>{};
    for (final r in utter) {
      final subs = (jsonDecode(r['subjects'] as String) as List).cast<String>();
      final key = subs.isNotEmpty ? subs.first : 'general';
      bySubject.putIfAbsent(key, () => []).add(r);
    }
    for (final r in segs) {
      final label = ((r['speaker_label'] as String?) ?? 'unknown').trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_');
      final key = 'speaker_$label';
      bySubject.putIfAbsent(key, () => []).add({
        'id': r['id'],
        'text': r['text'],
        'ts': r['created_at'],
        'salience': (((r['asr_conf'] as num?)?.toDouble() ?? 0.5) + ((r['diar_conf'] as num?)?.toDouble() ?? 0.5)) / 2.0,
      });
    }

    final stmt = db.prepare(
        'INSERT OR REPLACE INTO mem_notes(id, subject_id, period, text, ts, source_ids, salience, centroid_embedding) VALUES (?,?,?,?,?,?,?,?)');
    try {
      bySubject.forEach((subjectId, rows) {
        if (rows.isEmpty) return;
        final ids = rows.map((r) => r['id'] as String).toList();
        final text = _distillBullets(rows.map((r) => r['text'] as String).toList());
        final avgSalience = rows
                .map((r) => (r['salience'] as num?)?.toDouble() ?? 0.3)
                .fold<double>(0.0, (a, b) => a + b) /
            rows.length;
        final ts = DateTime.parse(rows.last['ts'] as String);
        final noteId = 'm_${subjectId}_${ts.millisecondsSinceEpoch}';
        stmt.execute([
          noteId,
          subjectId,
          Period.mediumTerm.name,
          text,
          ts.toIso8601String(),
          jsonEncode(ids),
          avgSalience,
          null,
        ]);
        // delete promoted utterances from short-term storage if needed or keep history; we keep but they are >7d.
      });
    } finally {
      stmt.dispose();
    }
  }

  void _promoteMediumToLong(DateTime nowUtc) {
    final cutoff = nowUtc.subtract(const Duration(days: 90));
    final notes = db.select(
        "SELECT id, subject_id, text, ts, salience FROM mem_notes WHERE period='mediumTerm' AND ts <= ? ORDER BY subject_id, ts ASC",
        [cutoff.toIso8601String()]);
    if (notes.isEmpty) return;

    final bySubject = <String, List<Map<String, Object?>>>{};
    for (final r in notes) {
      final s = r['subject_id'] as String;
      bySubject.putIfAbsent(s, () => []).add(r);
    }

    final insert = db.prepare(
        'INSERT OR REPLACE INTO mem_notes(id, subject_id, period, text, ts, source_ids, salience, centroid_embedding) VALUES (?,?,?,?,?,?,?,?)');
    final del = db.prepare('DELETE FROM mem_notes WHERE id=?');
    try {
      bySubject.forEach((subjectId, rows) {
        final summary = _summarizeLong(rows.map((r) => r['text'] as String).toList());
        final avgSalience = rows
                .map((r) => (r['salience'] as num?)?.toDouble() ?? 0.5)
                .fold<double>(0.0, (a, b) => a + b) /
            rows.length;
        final ts = DateTime.parse(rows.last['ts'] as String);
        final noteId = 'l_${subjectId}_${ts.millisecondsSinceEpoch}';
        insert.execute([
          noteId,
          subjectId,
          Period.longTerm.name,
          summary,
          ts.toIso8601String(),
          jsonEncode(rows.map((r) => r['id']).toList()),
          avgSalience,
          null,
        ]);
        for (final r in rows) {
          del.execute([r['id']]);
        }
      });
    } finally {
      insert.dispose();
      del.dispose();
    }
  }

  String _distillBullets(List<String> texts) {
    final bullets = <String>[];
    for (final t in texts) {
      final s = t.trim();
      if (s.isEmpty) continue;
      final cut = s.length > 160 ? '${s.substring(0, 157)}...' : s;
      bullets.add('- $cut');
      if (bullets.length >= 6) break; // keep concise
    }
    return bullets.join('\n');
  }

  String _summarizeLong(List<String> texts) {
    final distinct = <String>{};
    for (final t in texts) {
      final s = t.trim();
      if (s.isEmpty) continue;
      distinct.add(s);
      if (distinct.length >= 8) break;
    }
    return 'Summary:\n' + distinct.map((e) => '- $e').join('\n');
  }
}
