import 'dart:io';

import 'package:memory_core/memory_core.dart';
import 'package:test/test.dart';

void main() {
  group('MemoryService', () {
    late String dir;
    setUp(() async {
      dir = Directory.systemTemp.createTempSync('mem_test').path;
    });

    tearDown(() async {
      try {
        Directory(dir).deleteSync(recursive: true);
      } catch (_) {}
    });

    test('writes, retrieves, consolidates and exports', () async {
      final svc = await MemoryService.open(dataDir: dir);
      final now = DateTime.now().toUtc();

      await svc.writeUtterance(
        id: 'u1',
        sessionId: 's1',
        role: Role.user,
        text: 'I joined the gym last week',
        ts: now.subtract(const Duration(days: 6)),
        subjects: ['gym_membership'],
        asrConf: 0.95,
        salience: 0.7,
      );
      await svc.writeUtterance(
        id: 'u2',
        sessionId: 's2',
        role: Role.user,
        text: 'I like my coffee black',
        ts: now.subtract(const Duration(days: 1)),
        subjects: ['coffee_preference'],
        asrConf: 0.98,
        salience: 0.8,
      );

      final ctx = await svc.searchContext(query: 'coffee order', preferredSubjects: ['coffee_preference']);
      expect(ctx.any((e) => e.text.contains('coffee black')), isTrue);

      // simulate crossing 7d boundary for gym
      svc.consolidateNightly();
      await svc.exportTextFiles();
      final mediumFile = File('${dir}/medium_memory.txt');
      expect(await mediumFile.exists(), isTrue);

      final mediumContent = await mediumFile.readAsString();
      expect(mediumContent.contains('gym_membership'), isTrue);

      svc.dispose();
    });

    test('authorized session allows segments and scoped retrieval', () async {
      final svc = await MemoryService.open(dataDir: dir);
      final now = DateTime.now().toUtc();
      const sessionId = 'conv_s1';

      await svc.startAuthorizedSession(
        sessionId: sessionId,
        startedAt: now,
        authorizedByUser: true,
      );
      await svc.enrollSpeaker(
        id: 'faten',
        displayName: 'Faten',
        isUser: false,
      );
      await svc.appendConversationSegment(
        id: 'seg1',
        sessionId: sessionId,
        speakerId: 'faten',
        speakerLabel: 'Faten',
        languageCode: 'fr',
        startMs: 0,
        endMs: 3000,
        text: 'Bonjour, nous allons diner ce soir',
        asrConf: 0.88,
        diarConf: 0.9,
      );

      final scoped = await svc.searchContextScoped(
        query: 'diner ce soir',
        sessionId: sessionId,
        speakerIds: const ['faten'],
        languages: const ['fr'],
        k: 5,
      );
      expect(scoped.where((e) => e.type == 'segment').isNotEmpty, isTrue);
      await svc.exportTextFiles();
      final shortFile = File('${dir}/short_memory.txt');
      final shortText = await shortFile.readAsString();
      expect(shortText.contains('Faten'), isTrue);

      await svc.revokeSessionConsent(sessionId: sessionId);
      expect(
        () async => await svc.appendConversationSegment(
              id: 'seg2',
              sessionId: sessionId,
              speakerId: 'faten',
              speakerLabel: 'Faten',
              languageCode: 'fr',
              startMs: 4000,
              endMs: 7000,
              text: 'ceci ne doit pas etre accepte',
              asrConf: 0.7,
              diarConf: 0.7,
            ),
        throwsA(isA<StateError>()),
      );
      svc.dispose();
    });

    test('forgetSubject removes all traces', () async {
      final svc = await MemoryService.open(dataDir: dir);
      final now = DateTime.now().toUtc();
      await svc.writeUtterance(
        id: 'u1',
        sessionId: 's1',
        role: Role.user,
        text: 'Remember my gym',
        ts: now.subtract(const Duration(days: 10)),
        subjects: ['gym_membership'],
        asrConf: 1.0,
        salience: 0.9,
      );
      svc.consolidateNightly();
      svc.forgetSubject('gym_membership');

      final res = await svc.searchContext(query: 'gym', preferredSubjects: []);
      expect(res.isEmpty, isTrue);
      svc.dispose();
    });
  });
}
