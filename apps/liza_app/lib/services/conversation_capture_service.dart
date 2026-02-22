import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import 'liza_api_client.dart';
import 'memory_provider.dart';
import 'notifications.dart';

class ConversationCaptureService extends ChangeNotifier {
  final MemoryProvider memory;
  final LizaApiClient api;
  final NotificationsService _notifications = NotificationsService();

  bool consentAuthorized = false;
  bool recording = false;
  String? sessionId;
  DateTime? sessionStartedAt;
  String? lastError;

  int _chunkIndex = 0;
  bool _draining = false;
  final List<_PendingChunk> _queue = <_PendingChunk>[];
  final AudioRecorder _recorder = AudioRecorder();
  StreamSubscription<Uint8List>? _recordSub;

  ConversationCaptureService({
    required this.memory,
    required this.api,
  });

  void setConsentAuthorized(bool value) {
    consentAuthorized = value;
    notifyListeners();
  }

  Future<void> startSession() async {
    if (!memory.ready) throw StateError('Memory not initialized yet.');
    if (!consentAuthorized) throw StateError('Explicit consent is required before recording.');
    if (recording) return;

    final started = DateTime.now().toUtc();
    final sid = 'conv_${started.microsecondsSinceEpoch}';
    await memory.service.startAuthorizedSession(
      sessionId: sid,
      startedAt: started,
      authorizedByUser: true,
      subjects: const ['conversation_memory'],
    );
    final remoteSid = await api.createSession(
      sessionId: sid,
      authorizedByUser: true,
      startedAt: started,
    );
    if (remoteSid != sid) {
      await memory.service.startAuthorizedSession(
        sessionId: remoteSid,
        startedAt: started,
        authorizedByUser: true,
        subjects: const ['conversation_memory'],
      );
    }

    sessionId = remoteSid;
    sessionStartedAt = started;
    recording = true;
    _chunkIndex = 0;
    lastError = null;
    await _startRecorderStream();
    await _notifications.showRecordingIndicator(sessionId!);
    await _logEvent('capture_started', {'session_id': sessionId, 'authorized': true});
    notifyListeners();
  }

  Future<void> _startRecorderStream() async {
    try {
      final permitted = await _recorder.hasPermission();
      if (!permitted) return;
      final stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
          bitRate: 256000,
        ),
      );
      _recordSub = stream.listen(
        (data) async {
          if (!recording) return;
          await enqueueAudioChunk(data);
        },
        onError: (_) {},
      );
    } catch (_) {
      // Fallback still works through pseudo transcripts if stream capture fails.
    }
  }

  Future<void> _stopRecorderStream() async {
    try {
      await _recordSub?.cancel();
    } catch (_) {}
    _recordSub = null;
    try {
      if (await _recorder.isRecording()) {
        await _recorder.stop();
      }
    } catch (_) {}
  }

  Future<void> enqueueAudioChunk(
    Uint8List bytes, {
    String? pseudoTranscript,
  }) async {
    if (!recording || sessionId == null) return;
    _queue.add(
      _PendingChunk(
        index: _chunkIndex++,
        bytes: bytes,
        pseudoTranscript: pseudoTranscript,
      ),
    );
    await _drainQueue();
  }

  Future<void> submitPseudoTranscript(
    String text, {
    String speakerLabel = 'unknown',
    String languageCode = 'und',
    double asrConf = 0.75,
  }) async {
    if (!recording || sessionId == null) return;
    final payload = jsonEncode({
      'text': text,
      'speaker_label': speakerLabel,
      'language_code': languageCode,
      'asr_conf': asrConf,
    });
    await enqueueAudioChunk(Uint8List.fromList(utf8.encode(payload)), pseudoTranscript: text);
  }

  Future<void> _drainQueue() async {
    if (_draining || sessionId == null) return;
    _draining = true;
    try {
      while (_queue.isNotEmpty && sessionId != null) {
        final current = _queue.first;
        try {
          await api.uploadAudioChunk(
            sessionId: sessionId!,
            bytes: current.bytes,
            index: current.index,
            pseudoTranscript: current.pseudoTranscript,
          );
          _queue.removeAt(0);
        } catch (e) {
          lastError = e.toString();
          await _persistRetryQueue();
          await _logEvent('chunk_upload_failed', {'session_id': sessionId, 'error': 'upload_failed'});
          break;
        }
      }
    } finally {
      _draining = false;
    }
  }

  Future<int> stopSession({bool revoke = false}) async {
    if (!recording || sessionId == null) return 0;
    recording = false;
    final sid = sessionId!;

    try {
      if (revoke) {
        await memory.service.revokeSessionConsent(sessionId: sid);
      }
      await _stopRecorderStream();
      await _drainQueue();
      final segments = await api.finalizeSession(sessionId: sid, revoked: revoke);
      var count = 0;
      for (final s in segments) {
        await memory.service.appendConversationSegment(
          id: s.id,
          sessionId: sid,
          speakerId: s.speakerId,
          speakerLabel: s.speakerLabel,
          languageCode: s.languageCode,
          startMs: s.startMs,
          endMs: s.endMs,
          text: s.text,
          asrConf: s.asrConf,
          diarConf: s.diarConf,
        );
        count++;
      }
      await memory.service.finalizeSession(sessionId: sid);
      await memory.service.applyRetentionPolicy();
      await memory.service.exportTextFiles();
      await _logEvent(
        'capture_stopped',
        {'session_id': sid, 'revoked': revoke, 'segments_written': count},
      );
      await _notifications.clearRecordingIndicator();
      notifyListeners();
      return count;
    } catch (e) {
      lastError = e.toString();
      await _stopRecorderStream();
      await _persistRetryQueue();
      await _logEvent('capture_finalize_failed', {'session_id': sid, 'error': 'finalize_failed'});
      await _notifications.clearRecordingIndicator();
      notifyListeners();
      rethrow;
    } finally {
      sessionId = null;
    }
  }

  Future<void> _persistRetryQueue() async {
    if (!memory.ready) return;
    final f = File('${memory.service.dataDirectory}${Platform.pathSeparator}capture_retry_queue.jsonl');
    final sink = f.openWrite(mode: FileMode.writeOnlyAppend);
    try {
      for (final item in _queue) {
        sink.writeln(jsonEncode(item.toJson()));
      }
    } finally {
      await sink.close();
    }
  }

  Future<void> drainPersistedRetryQueue() async {
    if (!memory.ready || sessionId == null) return;
    final f = File('${memory.service.dataDirectory}${Platform.pathSeparator}capture_retry_queue.jsonl');
    if (!f.existsSync()) return;
    final lines = await f.readAsLines();
    if (lines.isEmpty) return;
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      try {
        final m = jsonDecode(line) as Map<String, dynamic>;
        _queue.add(_PendingChunk.fromJson(m));
      } catch (_) {}
    }
    await _drainQueue();
    if (_queue.isEmpty) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
  }

  Future<void> _logEvent(String event, Map<String, Object?> metadata) async {
    if (!memory.ready) return;
    final f = File('${memory.service.dataDirectory}${Platform.pathSeparator}events.log.jsonl');
    final obj = <String, Object?>{
      'event': event,
      'ts': DateTime.now().toUtc().toIso8601String(),
      ...metadata,
    };
    await f.writeAsString('${jsonEncode(obj)}\n', mode: FileMode.append, flush: true);
  }

  @override
  void dispose() {
    _stopRecorderStream();
    _recorder.dispose();
    super.dispose();
  }
}

class _PendingChunk {
  final int index;
  final Uint8List bytes;
  final String? pseudoTranscript;

  _PendingChunk({
    required this.index,
    required this.bytes,
    this.pseudoTranscript,
  });

  Map<String, Object?> toJson() => {
        'index': index,
        'bytes_b64': base64Encode(bytes),
        'pseudo_transcript': pseudoTranscript,
      };

  factory _PendingChunk.fromJson(Map<String, dynamic> json) {
    return _PendingChunk(
      index: (json['index'] as num?)?.toInt() ?? 0,
      bytes: base64Decode((json['bytes_b64'] as String?) ?? ''),
      pseudoTranscript: json['pseudo_transcript'] as String?,
    );
  }
}
