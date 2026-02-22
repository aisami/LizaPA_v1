import 'dart:convert';
import 'dart:io';

import 'memory_service.dart';
import 'models.dart';
import 'context_builder.dart';
import 'tagger.dart';
import 'llm_provider.dart';

class DialogueManager {
  final MemoryService memory;
  final String? grokApiKey;
  final String? grokModel;
  final String? grokBaseUrl;
  final String? openAiKey;
  final String? llamaApiBase;
  final String? llamaModel;
  final SubjectTagger _tagger;

  DialogueManager(
    this.memory, {
    this.grokApiKey,
    this.grokModel,
    this.grokBaseUrl,
    this.openAiKey,
    this.llamaApiBase,
    this.llamaModel,
    SubjectTagger? tagger,
  }) : _tagger = tagger ?? defaultTagger(openAiApiKey: openAiKey);

  Future<String> respond({
    required String sessionId,
    required String userText,
    List<String>? subjects,
    bool memoryPaused = false,
  }) async {
    // 0) Subject tagging (allows override via "tag this as ...")
    final tag = await _tagger.tag(userText);
    final subj = tag.explicitOverride
        ? tag.subjects
        : (subjects == null || subjects.isEmpty ? tag.subjects : subjects);

    // 1) Write user utterance
    final ts = DateTime.now().toUtc();
    if (!memoryPaused) {
      await memory.writeUtterance(
        id: 'u_${ts.microsecondsSinceEpoch}',
        sessionId: sessionId,
        role: Role.user,
        text: userText,
        ts: ts,
        subjects: subj,
        asrConf: 1.0,
        salience: 0.6,
      );
    }

    // 2) Retrieve context with token budgeting + spaced rehearsal
    final emb = await memory.embeddings.embed(userText);
    final rag = ContextBuilder(memory.db.raw).build(query: userText, queryEmbedding: emb, subjects: subj, tokenBudget: 600);
    final contextText = _formatContext(rag);

    // 3) Call LLM
    final reply = await _llmReply(userText, contextText);

    // 4) Write assistant utterance
    final ats = DateTime.now().toUtc();
    if (!memoryPaused) {
      await memory.writeUtterance(
        id: 'a_${ats.microsecondsSinceEpoch}',
        sessionId: sessionId,
        role: Role.assistant,
        text: reply,
        ts: ats,
        subjects: subj,
        asrConf: 1.0,
        salience: 0.5,
      );
    }
    return reply;
  }

  Stream<String> streamRespond({
    required String sessionId,
    required String userText,
    List<String>? subjects,
    bool memoryPaused = false,
  }) async* {
    final tag = await _tagger.tag(userText);
    final subj = tag.explicitOverride ? tag.subjects : (subjects == null || subjects.isEmpty ? tag.subjects : subjects);
    final ts = DateTime.now().toUtc();
    if (!memoryPaused) {
      await memory.writeUtterance(
        id: 'u_${ts.microsecondsSinceEpoch}',
        sessionId: sessionId,
        role: Role.user,
        text: userText,
        ts: ts,
        subjects: subj,
        asrConf: 1.0,
        salience: 0.6,
      );
    }
    final emb = await memory.embeddings.embed(userText);
    final rag = ContextBuilder(memory.db.raw).build(query: userText, queryEmbedding: emb, subjects: subj, tokenBudget: 600);
    final contextText = _formatContext(rag);
    final provider = _pickProvider();
    if (provider == null) {
      yield _localDraft(contextText);
      return;
    }
    final systemPrompt = 'You are Liza, a concise, proactive assistant. Use memory context. Verify stale info. Prefer short actionable answers.';
    final buffer = StringBuffer();
    try {
      await for (final chunk in provider.streamChat(systemPrompt: systemPrompt, contextText: contextText, userText: userText)) {
        buffer.write(chunk);
        yield chunk;
      }
    } catch (_) {
      await _queueRequest(_openAiBody(contextText, userText));
      final draft = _localDraft(contextText);
      buffer.write(draft);
      yield draft;
    }
    // write assistant reply at the end
    if (!memoryPaused) {
      final ats = DateTime.now().toUtc();
      await memory.writeUtterance(
        id: 'a_${ats.microsecondsSinceEpoch}',
        sessionId: sessionId,
        role: Role.assistant,
        text: buffer.toString(),
        ts: ats,
        subjects: subj,
        asrConf: 1.0,
        salience: 0.5,
      );
    }
  }

  String _formatContext(List<RetrievalItem> items) {
    final short = items.take(6).map((e) {
      final tag = e.type == 'note' ? (e.period?.name ?? 'note') : 'utt';
      return '- [$tag ${e.subject}] ${e.text}';
    }).join('\n');
    return 'Relevant memory:\n$short';
  }

  Future<String> _llmReply(String userText, String contextText) async {
    // Offline/local draft fallback and queuing
    final provider = _pickProvider();
    if (provider == null) return _localDraft(contextText);
    try {
      final systemPrompt = 'You are Liza, a concise, proactive assistant. Use memory context. Verify stale info. Prefer short actionable answers.';
      final out = await provider.chat(systemPrompt: systemPrompt, contextText: contextText, userText: userText);
      return out;
    } catch (_) {
      await _queueRequest(_openAiBody(contextText, userText));
      return _localDraft(contextText);
    }
  }

  String _localDraft(String contextText) => 'Offline draft. Based on memory:\n$contextText';

  Future<void> _queueRequest(String bodyJson) async {
    final outbox = '${memory.dataDirectory}/llm_outbox.jsonl';
    final f = File(outbox);
    await f.writeAsString(bodyJson + '\n', mode: FileMode.append, flush: true);
  }

  Future<int> drainOutbox() async {
    // Use llama --api if configured; else OpenAI
    final provider = _pickProvider();
    if (provider == null) return 0;
    final outboxPath = '${memory.dataDirectory}/llm_outbox.jsonl';
    final f = File(outboxPath);
    if (!await f.exists()) return 0;
    final lines = await f.readAsLines();
    int sent = 0;
    final remaining = <String>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      try {
        // Try to parse and resend using provider
        final obj = jsonDecode(line) as Map<String, dynamic>;
        final sys = _extractSystem(obj) ?? 'You are Liza.';
        final ctx = _extractContext(obj) ?? '';
        final user = _extractUser(obj) ?? '';
        await provider.chat(systemPrompt: sys, contextText: ctx, userText: user);
        sent++;
      } catch (_) {
        remaining.add(line);
      }
    }
    if (remaining.isEmpty) {
      await f.delete();
    } else {
      await f.writeAsString(remaining.join('\n') + '\n', flush: true);
    }
    return sent;
  }

  LlmProvider? _pickProvider() {
    if (grokApiKey != null && grokApiKey!.isNotEmpty) {
      return GrokLlmProvider(
        apiKey: grokApiKey!,
        model: (grokModel == null || grokModel!.isEmpty) ? 'grok-2-latest' : grokModel!,
        baseUrl: (grokBaseUrl == null || grokBaseUrl!.isEmpty) ? 'https://api.x.ai' : grokBaseUrl!,
      );
    }
    if (llamaApiBase != null && llamaApiBase!.isNotEmpty) {
      return LlamaLlmProvider(baseUrl: llamaApiBase!, model: llamaModel ?? 'gpt-oss-20b');
    }
    if (openAiKey != null && openAiKey!.isNotEmpty) {
      return OpenAiLlmProvider(apiKey: openAiKey!);
    }
    return defaultLlmProviderFromConfig();
  }

  String _openAiBody(String contextText, String userText) => jsonEncode({
        'model': 'gpt-4o-mini',
        'temperature': 0.3,
        'messages': [
          {'role': 'system', 'content': 'You are Liza.'},
          {'role': 'user', 'content': 'Context:\n$contextText'},
          {'role': 'user', 'content': userText}
        ]
      });

  String? _extractSystem(Map<String, dynamic> obj) {
    try {
      final msgs = (obj['messages'] as List).cast<Map<String, dynamic>>();
      return msgs.firstWhere((m) => m['role'] == 'system')['content'] as String?;
    } catch (_) {
      return null;
    }
  }

  String? _extractContext(Map<String, dynamic> obj) {
    try {
      final msgs = (obj['messages'] as List).cast<Map<String, dynamic>>();
      final ctxMsg = msgs.firstWhere((m) => m['role'] == 'user' && (m['content'] as String).startsWith('Context:'))['content'] as String;
      return ctxMsg.replaceFirst('Context:\n', '');
    } catch (_) {
      return null;
    }
  }

  String? _extractUser(Map<String, dynamic> obj) {
    try {
      final msgs = (obj['messages'] as List).cast<Map<String, dynamic>>();
      final last = msgs.lastWhere((m) => m['role'] == 'user');
      return last['content'] as String;
    } catch (_) {
      return null;
    }
  }
}
