import 'package:flutter_test/flutter_test.dart';
import 'package:liza_app/config/app_config.dart';

void main() {
  test('AppConfig loads defaults from compile-time environment', () {
    final cfg = AppConfig.fromEnvironment();
    expect(cfg.apiBaseUrl, isNotEmpty);
    expect(cfg.grokModel, isNotEmpty);
  });
}
