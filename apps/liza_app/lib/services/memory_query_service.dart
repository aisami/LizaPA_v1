import 'package:memory_core/memory_core.dart';

import '../config/app_config.dart';
import 'liza_api_client.dart';
import 'memory_provider.dart';

class MemoryQueryService {
  final MemoryProvider memory;
  final LizaApiClient api;
  final AppConfig config;

  MemoryQueryService({
    required this.memory,
    required this.api,
    required this.config,
  });

  Future<QueryResponse> ask({
    required String query,
    String? sessionId,
    List<String> speakerIds = const [],
    List<String> languages = const [],
  }) async {
    try {
      final out = await api.query(
        queryText: query,
        sessionId: sessionId,
        speakerIds: speakerIds,
        languages: languages,
      );
      if (memory.ready) {
        final ts = DateTime.now().toUtc();
        final sid = sessionId ?? 'qa_${ts.microsecondsSinceEpoch}';
        await memory.service.writeUtterance(
          id: 'q_${ts.microsecondsSinceEpoch}',
          sessionId: sid,
          role: Role.user,
          text: query,
          ts: ts,
          subjects: const ['query'],
          asrConf: 1.0,
          salience: 0.6,
        );
        await memory.service.writeUtterance(
          id: 'r_${ts.microsecondsSinceEpoch}',
          sessionId: sid,
          role: Role.assistant,
          text: out.answerText,
          ts: DateTime.now().toUtc(),
          subjects: const ['query_response'],
          asrConf: 1.0,
          salience: 0.5,
        );
      }
      return out;
    } catch (_) {
      if (!memory.ready) {
        return QueryResponse(
          answerText: 'Memory is not ready yet, and the backend query failed.',
          sourceIds: const [],
        );
      }
      // fallback to local memory + provider chain
      final dm = DialogueManager(
        memory.service,
        grokApiKey: config.grokApiKey,
        grokModel: config.grokModel,
        grokBaseUrl: config.grokBaseUrl,
        openAiKey: config.openAiApiKey,
        llamaApiBase: config.llamaApiBase,
        llamaModel: config.llamaModel,
      );
      final reply = await dm.respond(
        sessionId: sessionId ?? 'local_${DateTime.now().microsecondsSinceEpoch}',
        userText: query,
      );
      return QueryResponse(answerText: reply, sourceIds: const []);
    }
  }
}
