import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/asr_service.dart';
import '../services/conversation_capture_service.dart';
import '../services/memory_provider.dart';
import '../services/memory_query_service.dart';
import '../services/notifications.dart';
import '../services/permission_helper.dart';
import '../services/speaker_enrollment_service.dart';
import '../services/tts_service.dart';
import '../services/wake_word_service.dart';
import 'settings_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _chatSessionId = 'session_${DateTime.now().millisecondsSinceEpoch}';
  final _notifications = NotificationsService();
  final _queryCtrl = TextEditingController();
  final _log = <String>[];
  bool _captureLoopRunning = false;

  @override
  void initState() {
    super.initState();
    _requestPermissions();
    final wake = context.read<WakeWordService>();
    final captureSvc = context.read<ConversationCaptureService>();
    wake.onWake.listen((_) async {
      await _say('Hello. I am ready.');
      if (!captureSvc.recording) {
        await _toggleVoiceQuery();
      }
    });
  }

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  Future<void> _requestPermissions() async {
    try {
      final handler = await importPermissionHelper();
      await handler.requestMicrophone();
      await handler.requestSpeech();
      await handler.requestNotifications();
    } catch (_) {}
  }

  Future<void> _say(String text) async {
    await context.read<TtsService>().speak(text);
  }

  Future<void> _startMemorySession() async {
    final capture = context.read<ConversationCaptureService>();
    try {
      await capture.startSession();
      await capture.drainPersistedRetryQueue();
      _log.add('Memory session started: ${capture.sessionId}');
      setState(() {});
      _startCaptureLoop();
    } catch (e) {
      _log.add('Start session failed: $e');
      setState(() {});
    }
  }

  Future<void> _stopMemorySession({required bool revoke}) async {
    final capture = context.read<ConversationCaptureService>();
    await context.read<AsrService>().stopListening();
    try {
      final count = await capture.stopSession(revoke: revoke);
      _log.add('${revoke ? "Session revoked" : "Session stopped"}: wrote $count segments');
      setState(() {});
    } catch (e) {
      _log.add('Stop session failed: $e');
      setState(() {});
    }
  }

  void _startCaptureLoop() {
    if (_captureLoopRunning) return;
    _captureLoopRunning = true;
    _runCaptureLoop();
  }

  Future<void> _runCaptureLoop() async {
    final capture = context.read<ConversationCaptureService>();
    while (mounted && capture.recording) {
      final heard = await _listenOnce();
      if (heard == null || heard.text.trim().isEmpty) continue;
      await capture.submitPseudoTranscript(
        heard.text,
        speakerLabel: 'unknown',
        languageCode: _guessLanguage(heard.text),
        asrConf: heard.confidence ?? 0.75,
      );
      _log.add('Captured: ${heard.text}');
      if (mounted) setState(() {});
    }
    _captureLoopRunning = false;
  }

  Future<void> _toggleVoiceQuery() async {
    final capture = context.read<ConversationCaptureService>();
    if (capture.recording) return;

    final asr = context.read<AsrService>();
    if (!asr.listening) {
      await context.read<TtsService>().stop();
      await asr.startListening(vadTimeout: const Duration(seconds: 2));
      return;
    }

    final heard = await _listenOnce(stopIfNeeded: true);
    if (heard == null || heard.text.isEmpty) {
      await _say("I didn't catch that. Try again.");
      return;
    }
    if (heard.confidence != null && heard.confidence! < 0.70) {
      final ok = await _voiceConfirm(heard.text);
      if (!ok) {
        await _say('Okay, cancelled.');
        return;
      }
    }
    await _runQuery(heard.text);
  }

  Future<void> _runTypedQuery() async {
    final text = _queryCtrl.text.trim();
    if (text.isEmpty) return;
    _queryCtrl.clear();
    await _runQuery(text);
  }

  Future<void> _runQuery(String text) async {
    final capture = context.read<ConversationCaptureService>();
    final querySvc = context.read<MemoryQueryService>();

    _log.add('You: $text');
    setState(() {});

    final out = await querySvc.ask(
      query: text,
      sessionId: capture.sessionId ?? _chatSessionId,
      speakerIds: const [],
      languages: const ['en', 'ar', 'fr'],
    );
    final reply = out.answerText.trim();
    _log.add('Liza: $reply');
    setState(() {});

    await _say(reply);
    if (reply.length > 140) {
      await _notifications.showReply('Liza', reply.substring(0, 140));
    }
  }

  Future<_AsrResult?> _listenOnce({bool stopIfNeeded = false}) async {
    final asr = context.read<AsrService>();
    if (stopIfNeeded && asr.listening) {
      final raw = await asr.stopListening();
      return _parseAsr(raw);
    }
    if (!asr.listening) {
      await asr.startListening(vadTimeout: const Duration(seconds: 2));
    }
    final raw = await asr.waitForResult(timeout: const Duration(seconds: 20));
    if (asr.listening) {
      await asr.stopListening();
    }
    return _parseAsr(raw);
  }

  _AsrResult? _parseAsr(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    var text = raw.trim();
    double? conf;
    final m = RegExp(r'\n__CONF:(\d+\.\d+)').firstMatch(text);
    if (m != null) {
      conf = double.tryParse(m.group(1)!);
      text = text.replaceAll(RegExp(r'\n__CONF:.*'), '').trim();
    }
    return _AsrResult(text: text, confidence: conf);
  }

  String _guessLanguage(String text) {
    if (RegExp(r'[\u0600-\u06FF]').hasMatch(text)) return 'ar';
    final lower = text.toLowerCase();
    if (lower.contains('bonjour') || lower.contains('merci') || lower.contains('salut')) return 'fr';
    return 'en';
  }

  Future<bool> _voiceConfirm(String text) async {
    final asr = context.read<AsrService>();
    await _say("I heard: '$text'. Say YES or NO.");
    await asr.startListening(vadTimeout: const Duration(seconds: 2));
    final heard = (await asr.waitForResult(timeout: const Duration(seconds: 8)) ?? '').toLowerCase().trim();
    if (heard.contains('yes') || heard == 'yeah' || heard == 'yep') return true;
    if (heard.contains('no') || heard == 'nope' || heard == 'nah') return false;
    return false;
  }

  Future<void> _promptEnrollSpeaker(BuildContext context) async {
    final ctrl = TextEditingController();
    bool isUser = false;
    final values = await showDialog<(String, bool)>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Enroll Speaker'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                decoration: const InputDecoration(hintText: 'Name (e.g., Faten)'),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: isUser,
                onChanged: (v) => setDialogState(() => isUser = v ?? false),
                title: const Text('This is me'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, (ctrl.text.trim(), isUser)),
              child: const Text('Enroll'),
            ),
          ],
        ),
      ),
    );
    if (values == null || values.$1.isEmpty) return;
    if (!context.mounted) return;
    final svc = context.read<SpeakerEnrollmentService>();
    try {
      await svc.enroll(displayName: values.$1, isUser: values.$2);
      if (!mounted) return;
      _log.add('Speaker enrolled: ${values.$1}');
      setState(() {});
    } catch (e) {
      if (!mounted) return;
      _log.add('Speaker enroll failed: $e');
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final mem = context.watch<MemoryProvider>();
    final asr = context.watch<AsrService>();
    final capture = context.watch<ConversationCaptureService>();
    final ready = mem.ready;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Liza'),
        actions: [
          IconButton(
            tooltip: 'Enroll Speaker',
            icon: const Icon(Icons.record_voice_over_outlined),
            onPressed: ready ? () => _promptEnrollSpeaker(context) : null,
          ),
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsPage())),
          ),
          IconButton(
            tooltip: 'Manual Wake',
            icon: const Icon(Icons.campaign_outlined),
            onPressed: () => context.read<WakeWordService>().triggerWake(),
          ),
        ],
      ),
      body: Column(
        children: [
          if (!ready)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Initializing memory...'),
            ),
          if (ready)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: capture.recording ? Colors.red.shade100 : Colors.amber.shade100,
              child: Row(
                children: [
                  Icon(capture.recording ? Icons.mic : Icons.shield_outlined),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      capture.recording
                          ? 'Recording session active: ${capture.sessionId}'
                          : 'Recording is blocked until explicit session consent is enabled.',
                    ),
                  ),
                ],
              ),
            ),
          if (ready)
            SwitchListTile(
              title: const Text('Session Consent Authorized'),
              subtitle: const Text('Required before recording any conversation memory.'),
              value: capture.consentAuthorized,
              onChanged: (v) => context.read<ConversationCaptureService>().setConsentAuthorized(v),
            ),
          if (ready)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: capture.recording ? null : _startMemorySession,
                      icon: const Icon(Icons.play_circle_outline),
                      label: const Text('Start Memory Session'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: capture.recording ? () => _stopMemorySession(revoke: false) : null,
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: const Text('Stop Session'),
                    ),
                  ),
                ],
              ),
            ),
          if (ready)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: capture.recording ? () => _stopMemorySession(revoke: true) : null,
                      icon: const Icon(Icons.block_outlined),
                      label: const Text('Revoke + Finalize'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: mem.consolidateAndExport,
                      icon: const Icon(Icons.auto_awesome_motion_outlined),
                      label: const Text('Consolidate/Export'),
                    ),
                  ),
                ],
              ),
            ),
          if (ready)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _queryCtrl,
                      decoration: const InputDecoration(
                        hintText: 'Ask from memory...',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _runTypedQuery(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(onPressed: _runTypedQuery, child: const Text('Ask')),
                ],
              ),
            ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (asr.listening) ...[
                  Text('Listening...', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(asr.partialText.isEmpty ? 'Say something' : asr.partialText),
                  const SizedBox(height: 16),
                ],
                Text('Log', style: Theme.of(context).textTheme.titleMedium),
                const Divider(),
                for (final line in _log.reversed.take(80)) Text(line),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: ready
          ? FloatingActionButton.extended(
              onPressed: capture.recording ? null : _toggleVoiceQuery,
              label: Text(asr.listening ? 'Stop Voice Query' : 'Voice Query'),
              icon: Icon(asr.listening ? Icons.stop : Icons.mic),
            )
          : null,
    );
  }
}

class _AsrResult {
  final String text;
  final double? confidence;

  _AsrResult({
    required this.text,
    this.confidence,
  });
}
