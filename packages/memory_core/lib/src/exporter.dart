import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

class MemoryExporter {
  final Database db;
  final String outDir;
  MemoryExporter(this.db, this.outDir);

  Future<void> exportAll() async {
    Directory(outDir).createSync(recursive: true);
    await _exportShort();
    await _exportMedium();
    await _exportLong();
  }

  Future<void> _exportShort() async {
    final file = File(p.join(outDir, 'short_memory.txt'));
    final sink = file.openWrite();
    final since = DateTime.now().subtract(const Duration(days: 7));

    final segs = db.select(
      '''
      SELECT s.id, s.session_id, s.speaker_label, s.language_code, s.text, s.start_ms, s.end_ms, s.created_at
      FROM conversation_segments s
      WHERE s.created_at >= ?
      ORDER BY s.created_at ASC
      ''',
      [since.toIso8601String()],
    );

    if (segs.isNotEmpty) {
      sink.writeln('# Conversation Segments (last 7 days)');
      String currentSession = '';
      for (final r in segs) {
        if (r['session_id'] != currentSession) {
          currentSession = r['session_id'] as String;
          sink.writeln('## Session ${r['session_id']}');
        }
        sink.writeln(
          '- [${r['created_at']}] [${r['language_code']}] ${r['speaker_label']} (${r['start_ms']}-${r['end_ms']} ms): ${r['text']}',
        );
      }
      sink.writeln('');
    }

    final res = db.select(
        'SELECT u.id, u.session_id, u.role, u.text, u.ts, u.subjects FROM utterances u WHERE ts >= ? ORDER BY ts ASC',
        [since.toIso8601String()]);

    final bySubject = <String, List<Map<String, Object?>>>{};
    for (final r in res) {
      final subs = (jsonDecode(r['subjects'] as String) as List).cast<String>();
      final key = subs.isNotEmpty ? subs.first : 'general';
      bySubject.putIfAbsent(key, () => []).add(r);
    }

    for (final entry in bySubject.entries) {
      sink.writeln('# Subject: ${entry.key}');
      var currentSession = '';
      for (final r in entry.value) {
        if (r['session_id'] != currentSession) {
          currentSession = r['session_id'] as String;
          sink.writeln('## Session ${currentSession}');
        }
        sink.writeln('- [${r['ts']}] ${r['role']}: ${r['text']}');
      }
      sink.writeln('');
    }
    await sink.close();
  }

  Future<void> _exportMedium() async {
    final file = File(p.join(outDir, 'medium_memory.txt'));
    final sink = file.openWrite();
    final res = db.select(
      "SELECT id, subject_id, text, ts FROM mem_notes WHERE period='mediumTerm' ORDER BY subject_id, ts ASC",
    );
    String subj = '';
    for (final r in res) {
      if (r['subject_id'] != subj) {
        subj = r['subject_id'] as String;
        sink.writeln('# Subject: $subj');
      }
      sink.writeln('- [${r['ts']}] ${r['text']}');
    }
    await sink.close();
  }

  Future<void> _exportLong() async {
    final file = File(p.join(outDir, 'long_memory.txt'));
    final sink = file.openWrite();
    final res = db.select(
      "SELECT id, subject_id, text, ts FROM mem_notes WHERE period='longTerm' ORDER BY subject_id, ts ASC",
    );
    String subj = '';
    for (final r in res) {
      if (r['subject_id'] != subj) {
        subj = r['subject_id'] as String;
        sink.writeln('# Subject: $subj');
      }
      sink.writeln('- [${r['ts']}] ${r['text']}');
    }
    await sink.close();
  }
}
