class AppConfig {
  final String apiBaseUrl;
  final String openAiApiKey;
  final String grokApiKey;
  final String grokModel;
  final String grokBaseUrl;
  final String llamaApiBase;
  final String llamaModel;
  final String picovoiceAccessKey;
  final String picovoiceKeywordPath;

  const AppConfig({
    required this.apiBaseUrl,
    required this.openAiApiKey,
    required this.grokApiKey,
    required this.grokModel,
    required this.grokBaseUrl,
    required this.llamaApiBase,
    required this.llamaModel,
    required this.picovoiceAccessKey,
    required this.picovoiceKeywordPath,
  });

  factory AppConfig.fromEnvironment() {
    return const AppConfig(
      apiBaseUrl: String.fromEnvironment('LIZA_API_BASE_URL', defaultValue: 'http://127.0.0.1:8088'),
      openAiApiKey: String.fromEnvironment('OPENAI_API_KEY', defaultValue: ''),
      grokApiKey: String.fromEnvironment('GROK_API_KEY', defaultValue: ''),
      grokModel: String.fromEnvironment('GROK_MODEL', defaultValue: 'grok-2-latest'),
      grokBaseUrl: String.fromEnvironment('GROK_BASE_URL', defaultValue: 'https://api.x.ai'),
      llamaApiBase: String.fromEnvironment('LLAMA_API_BASE', defaultValue: ''),
      llamaModel: String.fromEnvironment('LLAMA_MODEL', defaultValue: 'gpt-oss-20b'),
      picovoiceAccessKey: String.fromEnvironment('PICOVOICE_ACCESS_KEY', defaultValue: ''),
      picovoiceKeywordPath: String.fromEnvironment('PICOVOICE_KEYWORD_PATH', defaultValue: ''),
    );
  }
}
