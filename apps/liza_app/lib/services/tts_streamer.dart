import 'dart:async';

import 'package:flutter/foundation.dart';

import 'tts_service.dart';

class TtsStreamer extends ChangeNotifier {
  final TtsService tts;
  final _queue = StreamController<String>.broadcast();
  bool _playing = false;
  String _buffer = '';

  TtsStreamer(this.tts) {
    _queue.stream.listen((chunk) async {
      _buffer += chunk;
      await _maybeSpeak();
    });
  }

  void add(String chunk) {
    _queue.add(chunk);
  }

  Future<void> _maybeSpeak() async {
    if (_playing) return;
    // Split by sentence boundary or newline for natural cadence
    final idx = _findCut(_buffer);
    if (idx <= 0) return;
    final segment = _buffer.substring(0, idx).trim();
    _buffer = _buffer.substring(idx);
    if (segment.isEmpty) return;

    _playing = true;
    await tts.speak(segment);
    _playing = false;
    // Recursively drain more segments
    await _maybeSpeak();
  }

  int _findCut(String s) {
    final punct = s.indexOf(RegExp(r'[\.\?\!\n]'));
    if (punct <= 0) return -1;
    return punct + 1;
  }

  Future<void> finish() async {
    // Speak any remaining text
    if (_buffer.trim().isNotEmpty) {
      await tts.speak(_buffer.trim());
      _buffer = '';
    }
  }

  Future<void> stop() async {
    _buffer = '';
    await tts.stop();
  }
}
