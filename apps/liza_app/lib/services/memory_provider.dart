import 'package:flutter/foundation.dart';
import 'package:memory_core/memory_core.dart';

import '../config/app_config.dart';
import 'app_paths.dart';

class MemoryProvider extends ChangeNotifier {
  final AppConfig config;

  MemoryProvider({required this.config});

  MemoryService? _service;
  MemoryService get service => _service!;
  bool get ready => _service != null;
  bool paused = false;

  Future<void> init() async {
    final dataDir = await getLizaDataDirectory();
    _service = await MemoryService.open(
      dataDir: dataDir.path,
      openAiApiKey: config.openAiApiKey,
    );
    notifyListeners();
    // Best-effort drain of LLM outbox if any provider is configured
    try {
      final dm = DialogueManager(
        _service!,
        grokApiKey: config.grokApiKey,
        grokModel: config.grokModel,
        grokBaseUrl: config.grokBaseUrl,
        openAiKey: config.openAiApiKey,
        llamaApiBase: config.llamaApiBase,
        llamaModel: config.llamaModel,
      );
      await dm.drainOutbox();
    } catch (_) {}
  }

  Future<void> consolidateAndExport() async {
    if (!ready) return;
    service.consolidateNightly();
    await service.applyRetentionPolicy();
    await service.exportTextFiles();
  }

  void setPaused(bool value) {
    paused = value;
    notifyListeners();
  }

  Future<void> wipeAll() async {
    if (!ready) return;
    service.wipeAll();
    notifyListeners();
  }
}
