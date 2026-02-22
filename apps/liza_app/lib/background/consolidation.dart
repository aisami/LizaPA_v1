import 'dart:io';

import 'package:workmanager/workmanager.dart';

import 'package:memory_core/memory_core.dart';
import '../services/app_paths.dart';

const String kConsolidationTask = 'liza_consolidation_task';

class BackgroundConsolidation {
  static Future<void> init() async {
    try {
      await Workmanager().initialize(_callbackDispatcher, isInDebugMode: false);
      await Workmanager().registerPeriodicTask(
        'liza_consolidation',
        kConsolidationTask,
        frequency: const Duration(hours: 24),
        initialDelay: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.not_required),
        existingWorkPolicy: ExistingWorkPolicy.keep,
        backoffPolicy: BackoffPolicy.linear,
      );
    } catch (_) {
      // On iOS or unsupported environments, ignore.
    }
  }
}

@pragma('vm:entry-point')
void _callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    // Create a lean MemoryService and run consolidation.
    try {
      final dir = await _defaultDataDir();
      final svc = await MemoryService.open(dataDir: dir.path);
      svc.consolidateNightly();
      await svc.applyRetentionPolicy();
      await svc.exportTextFiles();
      svc.dispose();
      return Future.value(true);
    } catch (_) {
      return Future.value(false);
    }
  });
}

Future<Directory> _defaultDataDir() async => getLizaDataDirectory();
