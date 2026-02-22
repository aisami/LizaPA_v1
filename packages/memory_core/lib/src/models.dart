import 'dart:convert';

enum Role { user, assistant }

enum Period { shortTerm, mediumTerm, longTerm }

enum EnrollmentStatus { pending, enrolled, failed }

class Utterance {
  final String id;
  final String sessionId;
  final Role role;
  final String text;
  final DateTime ts;
  final List<String> subjects;
  final double asrConf;
  final double? affect;
  final double? salience;
  final List<double>? embedding;

  Utterance({
    required this.id,
    required this.sessionId,
    required this.role,
    required this.text,
    required this.ts,
    required this.subjects,
    required this.asrConf,
    this.affect,
    this.salience,
    this.embedding,
  });

  Map<String, Object?> toRow() => {
        'id': id,
        'session_id': sessionId,
        'role': role.name,
        'text': text,
        'ts': ts.toIso8601String(),
        'subjects': jsonEncode(subjects),
        'asr_conf': asrConf,
        'affect': affect,
        'salience': salience,
        'embedding': embedding == null ? null : jsonEncode(embedding),
      };
}

class Session {
  final String id;
  final DateTime startedAt;
  final DateTime? endedAt;
  final List<String> subjects;
  final String? summary;
  final int turnCount;

  Session({
    required this.id,
    required this.startedAt,
    this.endedAt,
    required this.subjects,
    this.summary,
    required this.turnCount,
  });

  Map<String, Object?> toRow() => {
        'id': id,
        'started_at': startedAt.toIso8601String(),
        'ended_at': endedAt?.toIso8601String(),
        'subjects': jsonEncode(subjects),
        'summary': summary,
        'turn_count': turnCount,
      };
}

class SpeakerProfile {
  final String id;
  final String displayName;
  final bool isUser;
  final EnrollmentStatus enrollmentStatus;
  final DateTime createdAt;
  final DateTime updatedAt;

  SpeakerProfile({
    required this.id,
    required this.displayName,
    required this.isUser,
    required this.enrollmentStatus,
    required this.createdAt,
    required this.updatedAt,
  });

  Map<String, Object?> toRow() => {
        'id': id,
        'display_name': displayName,
        'is_user': isUser ? 1 : 0,
        'enrollment_status': enrollmentStatus.name,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
      };
}

class ConversationSegment {
  final String id;
  final String sessionId;
  final String? speakerId;
  final String speakerLabel;
  final String languageCode;
  final int startMs;
  final int endMs;
  final String text;
  final double asrConf;
  final double diarConf;
  final List<double>? embedding;
  final String? audioBlobRef;
  final DateTime createdAt;

  ConversationSegment({
    required this.id,
    required this.sessionId,
    required this.speakerLabel,
    required this.languageCode,
    required this.startMs,
    required this.endMs,
    required this.text,
    required this.asrConf,
    required this.diarConf,
    required this.createdAt,
    this.speakerId,
    this.embedding,
    this.audioBlobRef,
  });

  Map<String, Object?> toRow() => {
        'id': id,
        'session_id': sessionId,
        'speaker_id': speakerId,
        'speaker_label': speakerLabel,
        'language_code': languageCode,
        'start_ms': startMs,
        'end_ms': endMs,
        'text': text,
        'asr_conf': asrConf,
        'diar_conf': diarConf,
        'embedding': embedding == null ? null : jsonEncode(embedding),
        'audio_blob_ref': audioBlobRef,
        'created_at': createdAt.toIso8601String(),
      };
}

class AudioAsset {
  final String id;
  final String sessionId;
  final String storageUri;
  final String encryptionKeyId;
  final int durationMs;
  final DateTime createdAt;
  final DateTime retentionUntil;

  AudioAsset({
    required this.id,
    required this.sessionId,
    required this.storageUri,
    required this.encryptionKeyId,
    required this.durationMs,
    required this.createdAt,
    required this.retentionUntil,
  });

  Map<String, Object?> toRow() => {
        'id': id,
        'session_id': sessionId,
        'storage_uri': storageUri,
        'encryption_key_id': encryptionKeyId,
        'duration_ms': durationMs,
        'created_at': createdAt.toIso8601String(),
        'retention_until': retentionUntil.toIso8601String(),
      };
}

class SessionConsent {
  final String sessionId;
  final bool authorizedByUser;
  final DateTime authorizedAt;
  final DateTime? revokedAt;

  SessionConsent({
    required this.sessionId,
    required this.authorizedByUser,
    required this.authorizedAt,
    this.revokedAt,
  });

  Map<String, Object?> toRow() => {
        'session_id': sessionId,
        'authorized_by_user': authorizedByUser ? 1 : 0,
        'authorized_at': authorizedAt.toIso8601String(),
        'revoked_at': revokedAt?.toIso8601String(),
      };
}

class SubjectTag {
  final String id;
  final String name;
  final String? description;
  final DateTime createdAt;
  final DateTime lastActiveAt;
  final List<String> pins;

  SubjectTag({
    required this.id,
    required this.name,
    this.description,
    required this.createdAt,
    required this.lastActiveAt,
    required this.pins,
  });

  Map<String, Object?> toRow() => {
        'id': id,
        'name': name,
        'description': description,
        'created_at': createdAt.toIso8601String(),
        'last_active_at': lastActiveAt.toIso8601String(),
        'pins': jsonEncode(pins),
      };
}

class MemoryNote {
  final String id;
  final String subjectId;
  final Period period;
  final String text;
  final DateTime ts;
  final List<String> sourceIds;
  final double salience;
  final List<double>? centroidEmbedding;

  MemoryNote({
    required this.id,
    required this.subjectId,
    required this.period,
    required this.text,
    required this.ts,
    required this.sourceIds,
    required this.salience,
    this.centroidEmbedding,
  });

  Map<String, Object?> toRow() => {
        'id': id,
        'subject_id': subjectId,
        'period': period.name,
        'text': text,
        'ts': ts.toIso8601String(),
        'source_ids': jsonEncode(sourceIds),
        'salience': salience,
        'centroid_embedding':
            centroidEmbedding == null ? null : jsonEncode(centroidEmbedding),
      };
}

class RetrievalItem {
  final String id;
  final String type; // legacy: 'utterance' | 'note' | 'segment'
  final String sourceType; // explicit source discriminator for new APIs
  final String subject;
  final String text;
  final DateTime ts;
  final Period? period;
  final double score;
  final String? sessionId;
  final String? speakerId;
  final String? speakerName;
  final String? languageCode;

  RetrievalItem({
    required this.id,
    required this.type,
    this.sourceType = 'legacy',
    required this.subject,
    required this.text,
    required this.ts,
    required this.score,
    this.period,
    this.sessionId,
    this.speakerId,
    this.speakerName,
    this.languageCode,
  });
}

double cosine(List<double> a, List<double> b) {
  final n = a.length;
  if (n == 0 || b.length != n) return 0.0;
  double dot = 0, na = 0, nb = 0;
  for (var i = 0; i < n; i++) {
    dot += a[i] * b[i];
    na += a[i] * a[i];
    nb += b[i] * b[i];
  }
  if (na == 0 || nb == 0) return 0.0;
  return dot / (sqrt(na) * sqrt(nb));
}

double sqrt(double x) => x <= 0 ? 0 : x.toDouble().sqrt();

extension on double {
  double sqrt() => _sqrt(this);
}

double _sqrt(double x) {
  // Fast sqrt approximation sufficient for scoring.
  double z = x;
  double guess = x / 2.0;
  for (int i = 0; i < 6; i++) {
    if (guess == 0) return 0;
    guess = (guess + z / guess) / 2.0;
  }
  return guess;
}
