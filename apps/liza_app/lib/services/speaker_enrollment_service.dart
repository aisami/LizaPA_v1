import 'package:flutter/foundation.dart';
import 'package:memory_core/memory_core.dart';

import 'liza_api_client.dart';
import 'memory_provider.dart';

class SpeakerEnrollmentService extends ChangeNotifier {
  final MemoryProvider memory;
  final LizaApiClient api;

  bool enrolling = false;
  String? lastError;

  SpeakerEnrollmentService({
    required this.memory,
    required this.api,
  });

  Future<void> enroll({
    required String displayName,
    bool isUser = false,
    Uint8List? sampleAudio,
  }) async {
    if (!memory.ready) throw StateError('Memory not initialized');
    final normalized = displayName.trim();
    if (normalized.isEmpty) throw ArgumentError('displayName cannot be empty');

    final speakerId = _speakerId(normalized);
    enrolling = true;
    lastError = null;
    notifyListeners();
    try {
      await api.enrollSpeaker(
        speakerId: speakerId,
        displayName: normalized,
        isUser: isUser,
        sampleAudio: sampleAudio ?? Uint8List(0),
      );
      await memory.service.enrollSpeaker(
        id: speakerId,
        displayName: normalized,
        isUser: isUser,
        enrollmentStatus: EnrollmentStatus.enrolled,
      );
    } catch (e) {
      lastError = e.toString();
      await memory.service.enrollSpeaker(
        id: speakerId,
        displayName: normalized,
        isUser: isUser,
        enrollmentStatus: EnrollmentStatus.failed,
      );
      rethrow;
    } finally {
      enrolling = false;
      notifyListeners();
    }
  }

  String _speakerId(String v) =>
      v.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_').replaceAll(RegExp(r'_+'), '_');
}
