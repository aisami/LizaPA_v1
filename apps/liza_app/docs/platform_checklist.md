# Platform Checklist

## Android
- `android.permission.RECORD_AUDIO`
- `android.permission.INTERNET`
- `android.permission.POST_NOTIFICATIONS`
- `android.permission.FOREGROUND_SERVICE`
- `android.permission.FOREGROUND_SERVICE_MICROPHONE`
- WorkManager periodic task enabled for consolidation/retention/export.

## iOS
- `NSMicrophoneUsageDescription`
- `NSSpeechRecognitionUsageDescription`
- `UIBackgroundModes`: `audio`, `processing`
- `BGTaskSchedulerPermittedIdentifiers`: `com.example.liza.consolidation`
- `AppDelegate` registers/schedules background processing task.

## Runtime Config
- `LIZA_API_BASE_URL` must point to reachable `liza_api`.
- Configure Grok credentials in app/backend if Grok is required in production.

## Security Checklist
- Use non-default encryption secrets for backend (`LIZA_API_FERNET_KEY` or `LIZA_API_SECRET`).
- Keep API keys out of source control.
- Enable TLS between app and backend in production.
