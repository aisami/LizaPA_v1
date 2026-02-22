import 'dart:io';

import 'package:memory_core/memory_core.dart';

Future<void> main(List<String> args) async {
  final dataDir = args.isNotEmpty ? args[0] : Directory.systemTemp.createTempSync('liza_mem').path;
  stdout.writeln('Using data dir: $dataDir');
  final svc = await MemoryService.open(dataDir: dataDir);

  final now = DateTime.now().toUtc();

  // Simulate a short session about gym
  await svc.writeUtterance(
    id: 'u1',
    sessionId: 's1',
    role: Role.user,
    text: 'I joined Planet Fitness last week',
    ts: now.subtract(const Duration(days: 5)),
    subjects: ['gym_membership'],
    asrConf: 0.98,
    salience: 0.8,
  );
  await svc.writeUtterance(
    id: 'a1',
    sessionId: 's1',
    role: Role.assistant,
    text: 'Noted: Planet Fitness membership',
    ts: now.subtract(const Duration(days: 5)),
    subjects: ['gym_membership'],
    asrConf: 1.0,
    salience: 0.4,
  );

  // More recent coffee preference
  await svc.writeUtterance(
    id: 'u2',
    sessionId: 's2',
    role: Role.user,
    text: 'I like my coffee black',
    ts: now.subtract(const Duration(days: 1)),
    subjects: ['coffee_preference'],
    asrConf: 0.99,
    salience: 0.7,
  );

  // Search context for coffee
  final ctx = await svc.searchContext(query: 'Order coffee', preferredSubjects: ['coffee_preference']);
  stdout.writeln('Context items:');
  for (final it in ctx) {
    stdout.writeln(' - [${it.type}] ${it.subject} (${it.score.toStringAsFixed(2)}): ${it.text}');
  }

  // Run consolidation (simulate nightly)
  svc.consolidateNightly();
  await svc.exportTextFiles();
  stdout.writeln('Exported short/medium/long files to $dataDir');

  svc.dispose();
}
