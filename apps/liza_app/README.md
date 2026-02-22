# Liza App (Flutter Mobile)

Android-first mobile shell for Liza secondary memory:
- Explicit consent-gated memory sessions.
- Conversation capture loop (authorized sessions only).
- Backend upload/finalize flow (`apps/liza_api`).
- Speaker enrollment flow.
- Scoped memory query flow with backend-first answer and local fallback.
- TTS voice playback of answers.

## Run
```bash
cd apps/liza_app
flutter pub get
flutter run
```

## Required Runtime Defines
- `--dart-define=LIZA_API_BASE_URL=http://127.0.0.1:8088`

## Optional Runtime Defines
- `--dart-define=GROK_API_KEY=...`
- `--dart-define=GROK_MODEL=grok-2-latest`
- `--dart-define=GROK_BASE_URL=https://api.x.ai`
- `--dart-define=OPENAI_API_KEY=...`
- `--dart-define=LLAMA_API_BASE=http://127.0.0.1:8080`
- `--dart-define=LLAMA_MODEL=gpt-oss-20b`
- `--dart-define=PICOVOICE_ACCESS_KEY=...`
- `--dart-define=PICOVOICE_KEYWORD_PATH=/absolute/path/to/hello_liza.ppn`

## Permissions and Platform Checklist
See `docs/platform_checklist.md`.

## Current Capture Behavior
- Session recording is blocked until consent switch is enabled.
- Starting a memory session creates an authorized session locally and on backend.
- The app captures utterance snippets and uploads chunk payloads to backend.
- Finalization requests diarization/transcript segments from backend and stores them into `memory_core`.

## Notes
- This implementation includes a production-shaped architecture and endpoint surface.
- ASR/diarization quality currently depends on backend pipeline sophistication.
