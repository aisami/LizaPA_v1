import 'package:flutter_tts/flutter_tts.dart';

class TtsService {
  final FlutterTts _tts = FlutterTts();
  bool _speaking = false;

  TtsService() {
    _tts.setSpeechRate(0.45);
    _tts.setPitch(1.0);
    _tts.setCompletionHandler(() => _speaking = false);
    _tts.setErrorHandler((msg) => _speaking = false);
  }

  Future<void> speak(String text) async {
    await stop();
    _speaking = true;
    await _tts.speak(text);
  }

  Future<void> stop() async {
    if (_speaking) {
      await _tts.stop();
      _speaking = false;
    }
  }

  Future<void> setVoice({double? rate, double? pitch}) async {
    if (rate != null) await _tts.setSpeechRate(rate);
    if (pitch != null) await _tts.setPitch(pitch);
  }
}
