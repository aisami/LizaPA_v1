import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:porcupine_flutter/porcupine_manager.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

class WakeWordService extends ChangeNotifier {
  final _controller = StreamController<void>.broadcast();
  Stream<void> get onWake => _controller.stream;
  bool armed = true;
  bool _initialised = false;
  DateTime _lastWake = DateTime.fromMillisecondsSinceEpoch(0);
  PorcupineManager? _porcupine;

  Future<void> init({String? accessKey, String? keywordAsset, String? keywordPath}) async {
    if (_initialised) return;
    try {
      final key = accessKey;
      if (key != null && key.isNotEmpty) {
        String? kwPath = keywordPath;
        if ((kwPath == null || kwPath.isEmpty) && keywordAsset != null) {
          kwPath = await _materializeKeyword(keywordAsset);
        }
        if (kwPath == null || kwPath.isEmpty) {
          throw Exception('No Porcupine keyword path or asset provided');
        }
        _porcupine = await PorcupineManager.fromKeywordPaths(
          key,
          [kwPath],
          _onWakeDetected,
        );
        await _porcupine!.start();
      }
    } catch (_) {
      // Fallback to manual trigger
    } finally {
      _initialised = true;
    }
  }

  Future<String> _materializeKeyword(String asset) async {
    final data = await rootBundle.load(asset);
    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}${Platform.pathSeparator}${asset.split('/').last}');
    await file.writeAsBytes(data.buffer.asUint8List(), flush: true);
    return file.path;
  }

  void _onWakeDetected(int keywordIndex) {
    if (!armed) return;
    // False-positive post-filter: basic cooldown 2.5s
    final now = DateTime.now();
    if (now.difference(_lastWake).inMilliseconds < 2500) return;
    _lastWake = now;
    _controller.add(null);
  }

  // Manual trigger (useful without Porcupine or for testing)
  void triggerWake() {
    _onWakeDetected(0);
  }

  @override
  void dispose() {
    _porcupine?.stop();
    _porcupine?.delete();
    _controller.close();
    super.dispose();
  }
}
