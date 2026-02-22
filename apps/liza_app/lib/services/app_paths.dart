import 'dart:io';

import 'package:path_provider/path_provider.dart';

Future<Directory> getLizaDataDirectory() async {
  final override = Platform.environment['LIZA_DATA_DIR'];
  if (override != null && override.trim().isNotEmpty) {
    final d = Directory(override.trim());
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }
  try {
    final docs = await getApplicationDocumentsDirectory();
    final dataDir = Directory('${docs.path}${Platform.pathSeparator}liza_data');
    if (!dataDir.existsSync()) dataDir.createSync(recursive: true);
    return dataDir;
  } catch (_) {
    final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
    final d = Directory('$home${Platform.pathSeparator}liza_data');
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }
}
