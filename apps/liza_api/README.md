# Liza API (Self-hosted)

FastAPI service for Liza Mobile secondary-memory processing.

## Endpoints
- `POST /v1/sessions`
- `POST /v1/sessions/{id}/audio-chunks`
- `POST /v1/sessions/{id}/finalize`
- `POST /v1/speakers/enroll`
- `POST /v1/query`

## Run
```bash
cd apps/liza_api
python -m venv .venv
. .venv/Scripts/activate  # Windows PowerShell: .venv\Scripts\Activate.ps1
pip install -r requirements.txt
python app.py
```

Default URL: `http://127.0.0.1:8088`

## Environment
- `LIZA_API_FERNET_KEY` (optional): explicit Fernet key for encrypted chunk storage.
- `LIZA_API_SECRET` (optional): fallback secret used to derive encryption key.
- `GROK_API_KEY` (optional): enables Grok calls for `/v1/query`.
- `GROK_MODEL` (optional): defaults to `grok-2-latest`.
- `GROK_BASE_URL` (optional): defaults to `https://api.x.ai`.
- `HUGGINGFACE_TOKEN` (recommended): required for pyannote diarization model download.
- `LIZA_ASR_MODEL` (optional): Whisper model name, default `small`.
- `LIZA_ASR_COMPUTE_TYPE` (optional): default `int8`.
- `LIZA_SPK_VERIFY_THRESHOLD` (optional): cosine threshold, default `0.72`.

## Notes
- Chunk storage is encrypted at rest using Fernet.
- Production pipeline attempts:
  - ASR: `faster-whisper`
  - Diarization: `pyannote/speaker-diarization-3.1`
  - Speaker verification: `speechbrain` ECAPA embeddings + cosine thresholding
- If model deps/tokens are unavailable, it gracefully falls back to pseudo transcript path.
