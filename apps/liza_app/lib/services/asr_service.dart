import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

class AsrService extends ChangeNotifier {
  final stt.SpeechToText _stt = stt.SpeechToText();
  bool available = false;
  bool listening = false;
  String partialText = '';
  double? confidence;
  DateTime? _lastSpeech;
  Timer? _vadTimer;
  Completer<String?>? _resultCompleter;

  Future<void> init() async {
    available = await _stt.initialize(
      onError: (e) {},
      onStatus: (s) {},
    );
    notifyListeners();
  }

  Future<void> startListening({Duration vadTimeout = const Duration(seconds: 2)}) async {
    if (!available) await init();
    if (!available) return;
    _resultCompleter = Completer<String?>();
    partialText = '';
    listening = true;
    _lastSpeech = DateTime.now();
    _stt.listen(
      onResult: (r) {
        partialText = r.recognizedWords;
        confidence = r.hasConfidenceRating ? r.confidence : null;
        _lastSpeech = DateTime.now();
        notifyListeners();
      },
      listenOptions: stt.SpeechListenOptions(
        listenMode: stt.ListenMode.dictation,
        partialResults: true,
        cancelOnError: true,
      ),
    );
    _vadTimer?.cancel();
    _vadTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (!listening) return;
      final last = _lastSpeech ?? DateTime.now();
      if (DateTime.now().difference(last) > vadTimeout) {
        stopListening();
      }
    });
    notifyListeners();
  }

  Future<String?> stopListening() async {
    if (!listening) return _resultCompleter?.future;
    final completer = _resultCompleter;
    listening = false;
    _vadTimer?.cancel();
    await _stt.stop();
    final text = partialText.trim().isEmpty ? null : partialText.trim();
    final conf = confidence;
    partialText = '';
    confidence = null;
    notifyListeners();
    if (text == null) {
      if (!(completer?.isCompleted ?? true)) completer!.complete(null);
      _resultCompleter = null;
      return null;
    }
    // Attach confidence hint
    String out = text;
    if (conf != null) {
      out = '$text\n__CONF:${conf.toStringAsFixed(2)}';
    }
    if (!(completer?.isCompleted ?? true)) completer!.complete(out);
    _resultCompleter = null;
    return out;
  }

  Future<String?> waitForResult({Duration timeout = const Duration(seconds: 12)}) async {
    final c = _resultCompleter;
    if (c == null) return null;
    try {
      return await c.future.timeout(timeout);
    } catch (_) {
      return null;
    }
  }
}
