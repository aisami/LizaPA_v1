import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'config/app_config.dart';
import 'services/memory_provider.dart';
import 'services/tts_service.dart';
import 'services/tts_streamer.dart';
import 'services/asr_service.dart';
import 'services/wake_word_service.dart';
import 'services/liza_api_client.dart';
import 'services/conversation_capture_service.dart';
import 'services/speaker_enrollment_service.dart';
import 'services/memory_query_service.dart';
import 'background/consolidation.dart';
import 'ui/home_page.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await BackgroundConsolidation.init();
  runApp(const LizaApp());
}

class LizaApp extends StatelessWidget {
  const LizaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider(create: (_) => AppConfig.fromEnvironment()),
        Provider<LizaApiClient>(
          create: (ctx) => LizaApiClient(baseUrl: ctx.read<AppConfig>().apiBaseUrl),
        ),
        ChangeNotifierProvider(
          create: (ctx) => MemoryProvider(config: ctx.read<AppConfig>())..init(),
        ),
        Provider(create: (_) => TtsService()),
        ProxyProvider<TtsService, TtsStreamer>(
          update: (_, tts, __) => TtsStreamer(tts),
        ),
        ChangeNotifierProvider(create: (_) => AsrService()),
        ChangeNotifierProxyProvider2<MemoryProvider, LizaApiClient, ConversationCaptureService>(
          create: (ctx) => ConversationCaptureService(
            memory: ctx.read<MemoryProvider>(),
            api: ctx.read<LizaApiClient>(),
          ),
          update: (_, mem, api, prev) => prev ?? ConversationCaptureService(memory: mem, api: api),
        ),
        ChangeNotifierProxyProvider2<MemoryProvider, LizaApiClient, SpeakerEnrollmentService>(
          create: (ctx) => SpeakerEnrollmentService(
            memory: ctx.read<MemoryProvider>(),
            api: ctx.read<LizaApiClient>(),
          ),
          update: (_, mem, api, prev) => prev ?? SpeakerEnrollmentService(memory: mem, api: api),
        ),
        ProxyProvider3<MemoryProvider, LizaApiClient, AppConfig, MemoryQueryService>(
          update: (_, mem, api, cfg, __) => MemoryQueryService(memory: mem, api: api, config: cfg),
        ),
        ChangeNotifierProvider(
          create: (ctx) => WakeWordService()
            ..init(
              accessKey: ctx.read<AppConfig>().picovoiceAccessKey,
              keywordAsset: 'assets/hello_liza.ppn',
              keywordPath: ctx.read<AppConfig>().picovoiceKeywordPath,
            ),
        ),
      ],
      child: MaterialApp(
        title: 'Liza',
        theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
        home: const HomePage(),
      ),
    );
  }
}
