import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

class MemoryDb {
  final String dbPath;
  late final Database _db;

  MemoryDb(this.dbPath) {
    Directory(p.dirname(dbPath)).createSync(recursive: true);
    _db = sqlite3.open(dbPath);
    _init();
  }

  Database get raw => _db;

  void _init() {
    _db.execute('PRAGMA journal_mode=WAL;');
    _db.execute('PRAGMA foreign_keys=ON;');
    _db.execute('PRAGMA synchronous=NORMAL;');

    _db.execute('''
      CREATE TABLE IF NOT EXISTS sessions (
        id TEXT PRIMARY KEY,
        started_at TEXT NOT NULL,
        ended_at TEXT,
        subjects TEXT NOT NULL,
        summary TEXT,
        turn_count INTEGER NOT NULL
      );
    ''');

    _db.execute('''
      CREATE TABLE IF NOT EXISTS subjects (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        description TEXT,
        created_at TEXT NOT NULL,
        last_active_at TEXT NOT NULL,
        pins TEXT NOT NULL
      );
    ''');

    _db.execute('''
      CREATE TABLE IF NOT EXISTS utterances (
        id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL,
        role TEXT NOT NULL,
        text TEXT NOT NULL,
        ts TEXT NOT NULL,
        subjects TEXT NOT NULL,
        asr_conf REAL NOT NULL,
        affect REAL,
        salience REAL,
        embedding TEXT,
        FOREIGN KEY(session_id) REFERENCES sessions(id) ON DELETE CASCADE
      );
    ''');

    // FTS index for search
    _db.execute('''
      CREATE VIRTUAL TABLE IF NOT EXISTS utterances_fts USING fts5(
        id UNINDEXED,
        text,
        subjects,
        content='utterances',
        content_rowid='rowid'
      );
    ''');

    // Distilled notes across periods
    _db.execute('''
      CREATE TABLE IF NOT EXISTS mem_notes (
        id TEXT PRIMARY KEY,
        subject_id TEXT NOT NULL,
        period TEXT NOT NULL,
        text TEXT NOT NULL,
        ts TEXT NOT NULL,
        source_ids TEXT NOT NULL,
        salience REAL NOT NULL,
        centroid_embedding TEXT,
        FOREIGN KEY(subject_id) REFERENCES subjects(id) ON DELETE CASCADE
      );
    ''');

    _db.execute('''
      CREATE TABLE IF NOT EXISTS speakers (
        id TEXT PRIMARY KEY,
        display_name TEXT NOT NULL,
        is_user INTEGER NOT NULL DEFAULT 0,
        enrollment_status TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      );
    ''');

    _db.execute('''
      CREATE TABLE IF NOT EXISTS conversation_segments (
        id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL,
        speaker_id TEXT,
        speaker_label TEXT NOT NULL,
        language_code TEXT NOT NULL,
        start_ms INTEGER NOT NULL,
        end_ms INTEGER NOT NULL,
        text TEXT NOT NULL,
        asr_conf REAL NOT NULL,
        diar_conf REAL NOT NULL,
        embedding TEXT,
        audio_blob_ref TEXT,
        created_at TEXT NOT NULL,
        FOREIGN KEY(session_id) REFERENCES sessions(id) ON DELETE CASCADE,
        FOREIGN KEY(speaker_id) REFERENCES speakers(id) ON DELETE SET NULL
      );
    ''');

    _db.execute('''
      CREATE TABLE IF NOT EXISTS audio_assets (
        id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL,
        storage_uri TEXT NOT NULL,
        encryption_key_id TEXT NOT NULL,
        duration_ms INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        retention_until TEXT NOT NULL,
        FOREIGN KEY(session_id) REFERENCES sessions(id) ON DELETE CASCADE
      );
    ''');

    _db.execute('''
      CREATE TABLE IF NOT EXISTS session_consent (
        session_id TEXT PRIMARY KEY,
        authorized_by_user INTEGER NOT NULL,
        authorized_at TEXT NOT NULL,
        revoked_at TEXT,
        FOREIGN KEY(session_id) REFERENCES sessions(id) ON DELETE CASCADE
      );
    ''');

    _db.execute('''
      CREATE VIRTUAL TABLE IF NOT EXISTS mem_notes_fts USING fts5(
        id UNINDEXED,
        text,
        subject_id,
        period,
        content='mem_notes',
        content_rowid='rowid'
      );
    ''');

    _db.execute('''
      CREATE VIRTUAL TABLE IF NOT EXISTS conversation_segments_fts USING fts5(
        id UNINDEXED,
        text,
        speaker_label,
        language_code,
        content='conversation_segments',
        content_rowid='rowid'
      );
    ''');

    _db.execute('CREATE INDEX IF NOT EXISTS idx_segments_session_start ON conversation_segments(session_id, start_ms);');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_segments_speaker_created ON conversation_segments(speaker_id, created_at);');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_segments_language ON conversation_segments(language_code);');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_audio_assets_session ON audio_assets(session_id);');
    _db.execute('CREATE INDEX IF NOT EXISTS idx_session_consent_authorized ON session_consent(authorized_at);');

    // triggers to sync FTS
    _db.execute('''
      CREATE TRIGGER IF NOT EXISTS utterances_ai AFTER INSERT ON utterances BEGIN
        INSERT INTO utterances_fts(rowid, id, text, subjects) VALUES (new.rowid, new.id, new.text, json_extract(new.subjects,'$')); 
      END;
    ''');
    _db.execute('''
      CREATE TRIGGER IF NOT EXISTS utterances_ad AFTER DELETE ON utterances BEGIN
        INSERT INTO utterances_fts(utterances_fts, rowid, id, text, subjects) VALUES('delete', old.rowid, old.id, old.text, old.subjects);
      END;
    ''');
    _db.execute('''
      CREATE TRIGGER IF NOT EXISTS utterances_au AFTER UPDATE ON utterances BEGIN
        INSERT INTO utterances_fts(utterances_fts, rowid, id, text, subjects) VALUES('delete', old.rowid, old.id, old.text, old.subjects);
        INSERT INTO utterances_fts(rowid, id, text, subjects) VALUES (new.rowid, new.id, new.text, json_extract(new.subjects,'$'));
      END;
    ''');
    _db.execute('''
      CREATE TRIGGER IF NOT EXISTS mem_notes_ai AFTER INSERT ON mem_notes BEGIN
        INSERT INTO mem_notes_fts(rowid, id, text, subject_id, period) VALUES (new.rowid, new.id, new.text, new.subject_id, new.period);
      END;
    ''');
    _db.execute('''
      CREATE TRIGGER IF NOT EXISTS mem_notes_ad AFTER DELETE ON mem_notes BEGIN
        INSERT INTO mem_notes_fts(mem_notes_fts, rowid, id, text, subject_id, period) VALUES('delete', old.rowid, old.id, old.text, old.subject_id, old.period);
      END;
    ''');
    _db.execute('''
      CREATE TRIGGER IF NOT EXISTS mem_notes_au AFTER UPDATE ON mem_notes BEGIN
        INSERT INTO mem_notes_fts(mem_notes_fts, rowid, id, text, subject_id, period) VALUES('delete', old.rowid, old.id, old.text, old.subject_id, old.period);
        INSERT INTO mem_notes_fts(rowid, id, text, subject_id, period) VALUES (new.rowid, new.id, new.text, new.subject_id, new.period);
      END;
    ''');
    _db.execute('''
      CREATE TRIGGER IF NOT EXISTS conversation_segments_ai AFTER INSERT ON conversation_segments BEGIN
        INSERT INTO conversation_segments_fts(rowid, id, text, speaker_label, language_code)
        VALUES (new.rowid, new.id, new.text, new.speaker_label, new.language_code);
      END;
    ''');
    _db.execute('''
      CREATE TRIGGER IF NOT EXISTS conversation_segments_ad AFTER DELETE ON conversation_segments BEGIN
        INSERT INTO conversation_segments_fts(conversation_segments_fts, rowid, id, text, speaker_label, language_code)
        VALUES('delete', old.rowid, old.id, old.text, old.speaker_label, old.language_code);
      END;
    ''');
    _db.execute('''
      CREATE TRIGGER IF NOT EXISTS conversation_segments_au AFTER UPDATE ON conversation_segments BEGIN
        INSERT INTO conversation_segments_fts(conversation_segments_fts, rowid, id, text, speaker_label, language_code)
        VALUES('delete', old.rowid, old.id, old.text, old.speaker_label, old.language_code);
        INSERT INTO conversation_segments_fts(rowid, id, text, speaker_label, language_code)
        VALUES (new.rowid, new.id, new.text, new.speaker_label, new.language_code);
      END;
    ''');
  }

  void dispose() {
    _db.dispose();
  }
}
