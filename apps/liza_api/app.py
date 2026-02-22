from __future__ import annotations

import base64
import hashlib
import io
import json
import os
import platform
import re
import sqlite3
import tempfile
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

import httpx
import numpy as np
import soundfile as sf
from cryptography.fernet import Fernet
from fastapi import FastAPI, HTTPException, Query
from pydantic import BaseModel, Field
from scipy.signal import resample_poly

try:
    from faster_whisper import WhisperModel
except Exception:  # pragma: no cover
    WhisperModel = None

try:
    from pyannote.audio import Pipeline as PyannotePipeline
except Exception:  # pragma: no cover
    PyannotePipeline = None

try:
    from speechbrain.inference.speaker import EncoderClassifier
except Exception:  # pragma: no cover
    EncoderClassifier = None

try:
    import torch
except Exception:  # pragma: no cover
    torch = None


APP_ROOT = Path(__file__).resolve().parent
DATA_DIR = APP_ROOT / "data"
CHUNKS_DIR = DATA_DIR / "chunks"
ENROLL_DIR = DATA_DIR / "enrollments"
DB_PATH = DATA_DIR / "liza_api.sqlite"


ASR_MODEL = os.environ.get("LIZA_ASR_MODEL", "small")
ASR_COMPUTE_TYPE = os.environ.get("LIZA_ASR_COMPUTE_TYPE", "int8")
HF_TOKEN = os.environ.get("HUGGINGFACE_TOKEN", "").strip()
USE_GPU = os.environ.get("LIZA_USE_GPU", "1").strip() not in ("0", "false", "False")
DIAR_DEVICE = os.environ.get("LIZA_DIAR_DEVICE", "").strip().lower()
ASR_DEVICE = os.environ.get("LIZA_ASR_DEVICE", "").strip().lower()

SPEAKER_VERIFY_THRESHOLD = float(os.environ.get("LIZA_SPK_VERIFY_THRESHOLD", "0.72"))
DIARIZATION_FALLBACK_CONF = float(os.environ.get("LIZA_DIAR_FALLBACK_CONF", "0.65"))
SEGMENT_MIN_TEXT_CHARS = int(os.environ.get("LIZA_MIN_SEGMENT_TEXT_CHARS", "2"))


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _make_fernet() -> Fernet:
    explicit = os.environ.get("LIZA_API_FERNET_KEY", "").strip()
    if explicit:
        return Fernet(explicit.encode("utf-8"))
    seed = os.environ.get("LIZA_API_SECRET", "liza-dev-secret").encode("utf-8")
    digest = hashlib.sha256(seed).digest()
    key = base64.urlsafe_b64encode(digest)
    return Fernet(key)


FERNET = _make_fernet()
FERNET_KEY_ID = os.environ.get("LIZA_API_KEY_ID", "local-fernet-v1")


def _connect() -> sqlite3.Connection:
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    return conn


def _init_db() -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    CHUNKS_DIR.mkdir(parents=True, exist_ok=True)
    ENROLL_DIR.mkdir(parents=True, exist_ok=True)
    with _connect() as conn:
        conn.executescript(
            """
            PRAGMA journal_mode=WAL;

            CREATE TABLE IF NOT EXISTS sessions (
              session_id TEXT PRIMARY KEY,
              authorized_by_user INTEGER NOT NULL,
              started_at TEXT NOT NULL,
              finalized_at TEXT,
              revoked INTEGER NOT NULL DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS chunks (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              session_id TEXT NOT NULL,
              chunk_index INTEGER NOT NULL,
              blob_path TEXT NOT NULL,
              pseudo_transcript TEXT,
              created_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_chunks_session ON chunks(session_id, chunk_index);

            CREATE TABLE IF NOT EXISTS speakers (
              speaker_id TEXT PRIMARY KEY,
              display_name TEXT NOT NULL,
              is_user INTEGER NOT NULL,
              enrolled_at TEXT NOT NULL,
              sample_path TEXT,
              embedding_json TEXT
            );

            CREATE TABLE IF NOT EXISTS segments (
              id TEXT PRIMARY KEY,
              session_id TEXT NOT NULL,
              speaker_id TEXT,
              speaker_label TEXT NOT NULL,
              language_code TEXT NOT NULL,
              start_ms INTEGER NOT NULL,
              end_ms INTEGER NOT NULL,
              text TEXT NOT NULL,
              asr_conf REAL NOT NULL,
              diar_conf REAL NOT NULL,
              created_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_segments_scope ON segments(session_id, created_at);
            CREATE INDEX IF NOT EXISTS idx_segments_speaker ON segments(speaker_id, created_at);
            CREATE INDEX IF NOT EXISTS idx_segments_lang ON segments(language_code);

            CREATE TABLE IF NOT EXISTS audio_assets (
              id TEXT PRIMARY KEY,
              session_id TEXT NOT NULL,
              storage_uri TEXT NOT NULL,
              encryption_key_id TEXT NOT NULL,
              duration_ms INTEGER NOT NULL,
              created_at TEXT NOT NULL,
              retention_until TEXT NOT NULL
            );
            """
        )
        # Migration safety for earlier schema versions.
        try:
            conn.execute("ALTER TABLE speakers ADD COLUMN embedding_json TEXT")
        except Exception:
            pass


def _encrypt_and_write(path: Path, content: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    token = FERNET.encrypt(content)
    path.write_bytes(token)


def _read_and_decrypt(path: Path) -> bytes:
    token = path.read_bytes()
    return FERNET.decrypt(token)


def _decode_audio_bytes(raw: bytes) -> tuple[np.ndarray, int] | None:
    if not raw:
        return None
    try:
        data, sr = sf.read(io.BytesIO(raw), always_2d=False)
        if isinstance(data, np.ndarray):
            audio = data.astype(np.float32)
            if audio.ndim > 1:
                audio = audio.mean(axis=1)
            return audio, int(sr)
    except Exception:
        pass
    # Fallback: treat as little-endian PCM16 mono @16kHz
    try:
        pcm = np.frombuffer(raw, dtype=np.int16)
        if pcm.size == 0:
            return None
        audio = (pcm.astype(np.float32) / 32768.0).clip(-1.0, 1.0)
        return audio, 16000
    except Exception:
        return None


def _to_16k_mono(audio: np.ndarray, sr: int) -> np.ndarray:
    if audio.ndim > 1:
        audio = audio.mean(axis=1)
    audio = audio.astype(np.float32)
    if sr == 16000:
        return audio
    if sr <= 0:
        return audio
    return resample_poly(audio, up=16000, down=sr).astype(np.float32)


def _cosine(a: np.ndarray, b: np.ndarray) -> float:
    na = float(np.linalg.norm(a))
    nb = float(np.linalg.norm(b))
    if na == 0 or nb == 0:
        return 0.0
    return float(np.dot(a, b) / (na * nb))


def _guess_language(text: str) -> str:
    if re.search(r"[\u0600-\u06FF]", text):
        return "ar"
    lower = text.lower()
    if any(t in lower for t in ("bonjour", "merci", "salut", "s'il", "bonsoir", "oui")):
        return "fr"
    return "en"


class ProductionSpeechPipeline:
    def __init__(self) -> None:
        self._asr = None
        self._diar = None
        self._spk = None
        self._torch_device = self._pick_torch_device()
        self._asr_device = self._pick_asr_device()
        self._diar_device = self._pick_diar_device()

    def _pick_torch_device(self) -> str:
        if not USE_GPU or torch is None:
            return "cpu"
        try:
            return "cuda" if torch.cuda.is_available() else "cpu"
        except Exception:
            return "cpu"

    def _pick_diar_device(self) -> str:
        if DIAR_DEVICE in ("cpu", "cuda"):
            return DIAR_DEVICE
        # Windows + CUDA pyannote can crash in native deps on some setups.
        if platform.system().lower().startswith("win"):
            return "cpu"
        return self._torch_device

    def _pick_asr_device(self) -> str:
        if ASR_DEVICE in ("cpu", "cuda"):
            return ASR_DEVICE
        # ctranslate2 CUDA can be unstable on some Windows setups.
        if platform.system().lower().startswith("win"):
            return "cpu"
        return self._torch_device

    def _ensure_asr(self) -> Any | None:
        if self._asr is not None:
            return self._asr
        if WhisperModel is None:
            return None
        try:
            ct = ASR_COMPUTE_TYPE
            if self._asr_device == "cuda" and ct == "int8":
                ct = "float16"
            self._asr = WhisperModel(
                ASR_MODEL,
                device=self._asr_device,
                compute_type=ct,
            )
        except Exception:
            self._asr = None
        return self._asr

    def _ensure_diar(self) -> Any | None:
        if self._diar is not None:
            return self._diar
        if PyannotePipeline is None or not HF_TOKEN:
            return None
        try:
            self._diar = PyannotePipeline.from_pretrained(
                "pyannote/speaker-diarization-3.1", use_auth_token=HF_TOKEN
            )
            if self._diar_device == "cuda" and torch is not None:
                self._diar.to(torch.device("cuda"))
        except Exception:
            self._diar = None
        return self._diar

    def _ensure_spk(self) -> Any | None:
        if self._spk is not None:
            return self._spk
        if EncoderClassifier is None:
            return None
        try:
            self._spk = EncoderClassifier.from_hparams(source="speechbrain/spkrec-ecapa-voxceleb")
        except Exception:
            self._spk = None
        return self._spk

    def asr_transcribe(self, wav_path: Path) -> list[dict[str, Any]]:
        asr = self._ensure_asr()
        if asr is None:
            return []
        out: list[dict[str, Any]] = []
        segments, info = asr.transcribe(
            str(wav_path),
            vad_filter=True,
            beam_size=5,
            language=None,
            condition_on_previous_text=False,
        )
        default_lang = getattr(info, "language", None)
        for seg in segments:
            text = (seg.text or "").strip()
            if len(text) < SEGMENT_MIN_TEXT_CHARS:
                continue
            out.append(
                {
                    "start": float(seg.start),
                    "end": float(seg.end),
                    "text": text,
                    "language": default_lang or _guess_language(text),
                    "asr_conf": float(np.exp(seg.avg_logprob)) if getattr(seg, "avg_logprob", None) is not None else 0.75,
                }
            )
        return out

    def diarize(self, wav_path: Path) -> list[dict[str, Any]]:
        diar = self._ensure_diar()
        if diar is None:
            return []
        out: list[dict[str, Any]] = []
        diar_out = diar(str(wav_path))
        for turn, _, speaker in diar_out.itertracks(yield_label=True):
            out.append(
                {
                    "start": float(turn.start),
                    "end": float(turn.end),
                    "label": str(speaker),
                    "diar_conf": 0.85,
                }
            )
        return out

    def readiness(self) -> dict[str, bool]:
        return {
            "asr_ready": self._ensure_asr() is not None,
            "diar_ready": self._ensure_diar() is not None,
            "speaker_verify_ready": self._ensure_spk() is not None,
        }

    @property
    def device(self) -> str:
        return self._torch_device

    @property
    def diar_device(self) -> str:
        return self._diar_device

    @property
    def asr_device(self) -> str:
        return self._asr_device

    def speaker_embedding(self, audio_16k: np.ndarray) -> np.ndarray | None:
        spk = self._ensure_spk()
        if spk is None or torch is None or audio_16k.size == 0:
            return None
        try:
            t = torch.from_numpy(audio_16k.astype(np.float32)).unsqueeze(0)
            with torch.no_grad():
                emb = spk.encode_batch(t).detach().cpu().numpy()
            if emb.ndim == 3:
                emb = emb.mean(axis=1)
            return emb.reshape(-1).astype(np.float32)
        except Exception:
            return None


PIPELINE = ProductionSpeechPipeline()


def _speaker_rows(conn: sqlite3.Connection) -> list[sqlite3.Row]:
    return conn.execute(
        "SELECT speaker_id, display_name, sample_path, embedding_json FROM speakers"
    ).fetchall()


def _load_or_build_speaker_embedding(row: sqlite3.Row) -> np.ndarray | None:
    embedding_json = row["embedding_json"]
    if embedding_json:
        try:
            return np.array(json.loads(embedding_json), dtype=np.float32)
        except Exception:
            pass

    sample_path = row["sample_path"]
    if not sample_path:
        return None
    try:
        raw = _read_and_decrypt(Path(sample_path))
        decoded = _decode_audio_bytes(raw)
        if decoded is None:
            return None
        audio, sr = decoded
        emb = PIPELINE.speaker_embedding(_to_16k_mono(audio, sr))
        return emb
    except Exception:
        return None


def _match_speaker(
    conn: sqlite3.Connection,
    seg_audio_16k: np.ndarray,
    diar_label: str,
) -> tuple[str | None, str, float]:
    seg_emb = PIPELINE.speaker_embedding(seg_audio_16k)
    if seg_emb is None:
        return None, f"unknown_{diar_label}", DIARIZATION_FALLBACK_CONF

    best_id: str | None = None
    best_name = f"unknown_{diar_label}"
    best_score = -1.0
    for row in _speaker_rows(conn):
        emb = _load_or_build_speaker_embedding(row)
        if emb is None:
            continue
        score = _cosine(seg_emb, emb)
        if score > best_score:
            best_score = score
            best_id = row["speaker_id"]
            best_name = row["display_name"]

    if best_id is not None and best_score >= SPEAKER_VERIFY_THRESHOLD:
        return best_id, best_name, float(best_score)
    return None, f"unknown_{diar_label}", max(float(best_score), DIARIZATION_FALLBACK_CONF)


def _overlap(a0: float, a1: float, b0: float, b1: float) -> float:
    return max(0.0, min(a1, b1) - max(a0, b0))


def _assign_diar_label(
    asr_seg: dict[str, Any],
    diar_segments: list[dict[str, Any]],
    fallback_idx: int,
) -> tuple[str, float]:
    best_label = f"speaker_{fallback_idx}"
    best_conf = DIARIZATION_FALLBACK_CONF
    best_ov = 0.0
    for d in diar_segments:
        ov = _overlap(asr_seg["start"], asr_seg["end"], d["start"], d["end"])
        if ov > best_ov:
            best_ov = ov
            best_label = d["label"]
            best_conf = float(d.get("diar_conf", DIARIZATION_FALLBACK_CONF))
    return best_label, best_conf


def _slice_audio_16k(audio_16k: np.ndarray, start_s: float, end_s: float) -> np.ndarray:
    s = max(0, int(start_s * 16000))
    e = min(audio_16k.shape[0], int(end_s * 16000))
    if e <= s:
        return np.zeros((0,), dtype=np.float32)
    return audio_16k[s:e]


def _build_segments_from_models(
    conn: sqlite3.Connection,
    audio_16k: np.ndarray,
    wav_path: Path,
    session_id: str,
) -> list[dict[str, Any]]:
    asr_segments = PIPELINE.asr_transcribe(wav_path)
    diar_segments = PIPELINE.diarize(wav_path)
    out: list[dict[str, Any]] = []
    for idx, seg in enumerate(asr_segments):
        diar_label, diar_conf = _assign_diar_label(seg, diar_segments, idx + 1)
        seg_audio = _slice_audio_16k(audio_16k, seg["start"], seg["end"])
        speaker_id, speaker_label, verify_score = _match_speaker(conn, seg_audio, diar_label)
        diar_conf = max(float(diar_conf), float(verify_score))
        out.append(
            {
                "id": f"{session_id}_seg_{idx}",
                "speaker_id": speaker_id,
                "speaker_label": speaker_label,
                "language_code": (seg.get("language") or "und"),
                "start_ms": int(seg["start"] * 1000),
                "end_ms": int(seg["end"] * 1000),
                "text": seg["text"],
                "asr_conf": float(seg.get("asr_conf", 0.75)),
                "diar_conf": float(diar_conf),
            }
        )
    return out


def _search_segments(
    conn: sqlite3.Connection,
    query: str,
    session_id: str | None,
    speaker_ids: list[str],
    languages: list[str],
    limit: int = 8,
) -> list[sqlite3.Row]:
    where = []
    params: list[Any] = []
    if session_id:
        where.append("session_id = ?")
        params.append(session_id)
    if speaker_ids:
        where.append("speaker_id IN ({})".format(",".join("?" for _ in speaker_ids)))
        params.extend(speaker_ids)
    if languages:
        where.append("language_code IN ({})".format(",".join("?" for _ in languages)))
        params.extend(languages)

    base_sql = "SELECT * FROM segments"
    if where:
        base_sql += " WHERE " + " AND ".join(where)
    rows = conn.execute(base_sql).fetchall()

    q_tokens = set(re.findall(r"[a-zA-Z0-9\u0600-\u06FF]+", query.lower()))
    scored: list[tuple[float, sqlite3.Row]] = []
    for row in rows:
        t_tokens = set(re.findall(r"[a-zA-Z0-9\u0600-\u06FF]+", row["text"].lower()))
        overlap = len(q_tokens.intersection(t_tokens))
        if overlap == 0:
            continue
        scored.append((overlap + 1.0, row))
    scored.sort(key=lambda x: x[0], reverse=True)
    return [r for _, r in scored[:limit]]


async def _grok_answer(context_text: str, user_query: str) -> str:
    api_key = os.environ.get("GROK_API_KEY", "").strip()
    if not api_key:
        return _local_answer(context_text)
    model = os.environ.get("GROK_MODEL", "grok-2-latest").strip()
    base = os.environ.get("GROK_BASE_URL", "https://api.x.ai").strip()
    payload = {
        "model": model,
        "temperature": 0.2,
        "messages": [
            {"role": "system", "content": "You are Liza. Use only provided memory context. Be concise and factual."},
            {"role": "user", "content": f"Context:\n{context_text}"},
            {"role": "user", "content": user_query},
        ],
    }
    try:
        async with httpx.AsyncClient(timeout=20.0) as client:
            resp = await client.post(
                f"{base}/v1/chat/completions",
                headers={"Authorization": f"Bearer {api_key}", "Content-Type": "application/json"},
                json=payload,
            )
        if resp.status_code >= 300:
            return _local_answer(context_text)
        data = resp.json()
        return data["choices"][0]["message"]["content"]
    except Exception:
        return _local_answer(context_text)


def _local_answer(context_text: str) -> str:
    if not context_text.strip():
        return "I do not have relevant memory context yet for that question."
    return f"Based on stored memory, here is what I found:\n{context_text}"


class CreateSessionRequest(BaseModel):
    session_id: str
    authorized_by_user: bool
    started_at: str


class UploadChunkRequest(BaseModel):
    chunk_index: int
    audio_b64: str
    pseudo_transcript: str | None = None


class FinalizeSessionRequest(BaseModel):
    revoked: bool = False


class EnrollSpeakerRequest(BaseModel):
    speaker_id: str
    display_name: str
    is_user: bool = False
    sample_audio_b64: str = Field(default="")


class QueryRequest(BaseModel):
    query: str
    session_id: str | None = None
    speaker_ids: list[str] = Field(default_factory=list)
    languages: list[str] = Field(default_factory=list)


app = FastAPI(title="Liza API", version="0.2.0")


@app.on_event("startup")
async def startup() -> None:
    _init_db()


@app.get("/health")
async def health(deep: int = Query(default=0, ge=0, le=1)) -> dict[str, Any]:
    # deep=1 intentionally triggers model loading and can be slow on first call.
    ready = (
        PIPELINE.readiness()
        if deep == 1
        else {
            "asr_ready": WhisperModel is not None,
            "diar_ready": PyannotePipeline is not None and bool(HF_TOKEN),
            "speaker_verify_ready": EncoderClassifier is not None,
        }
    )
    return {
        "status": "ok",
        **ready,
        "deep_checked": deep == 1,
        "gpu_requested": USE_GPU,
        "device": PIPELINE.device,
        "asr_device": PIPELINE.asr_device,
        "diar_device": PIPELINE.diar_device,
        "speaker_verify_threshold": SPEAKER_VERIFY_THRESHOLD,
    }


@app.post("/v1/sessions")
async def create_session(req: CreateSessionRequest) -> dict[str, Any]:
    with _connect() as conn:
        conn.execute(
            """
            INSERT OR REPLACE INTO sessions(session_id, authorized_by_user, started_at, finalized_at, revoked)
            VALUES (?, ?, ?, NULL, 0)
            """,
            (req.session_id, 1 if req.authorized_by_user else 0, req.started_at),
        )
        conn.commit()
    return {"session_id": req.session_id, "authorized_by_user": req.authorized_by_user}


@app.post("/v1/sessions/{session_id}/audio-chunks")
async def upload_chunk(session_id: str, req: UploadChunkRequest) -> dict[str, Any]:
    with _connect() as conn:
        row = conn.execute("SELECT session_id, authorized_by_user FROM sessions WHERE session_id=?", (session_id,)).fetchone()
        if not row:
            raise HTTPException(status_code=404, detail="session not found")
        if int(row["authorized_by_user"]) != 1:
            raise HTTPException(status_code=403, detail="session not authorized")
        try:
            raw = base64.b64decode(req.audio_b64)
        except Exception as e:
            raise HTTPException(status_code=400, detail=f"invalid audio payload: {e}") from e

        out_path = CHUNKS_DIR / session_id / f"{session_id}_{req.chunk_index}.bin"
        _encrypt_and_write(out_path, raw)
        conn.execute(
            """
            INSERT INTO chunks(session_id, chunk_index, blob_path, pseudo_transcript, created_at)
            VALUES (?, ?, ?, ?, ?)
            """,
            (session_id, req.chunk_index, str(out_path), req.pseudo_transcript, utc_now_iso()),
        )
        conn.execute(
            """
            INSERT OR REPLACE INTO audio_assets(id, session_id, storage_uri, encryption_key_id, duration_ms, created_at, retention_until)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            (
                f"{session_id}_{req.chunk_index}",
                session_id,
                str(out_path),
                FERNET_KEY_ID,
                0,
                utc_now_iso(),
                (datetime.now(timezone.utc) + timedelta(days=365)).isoformat(),
            ),
        )
        conn.commit()
    return {"ok": True}


@app.post("/v1/sessions/{session_id}/finalize")
async def finalize_session(session_id: str, req: FinalizeSessionRequest) -> dict[str, Any]:
    with _connect() as conn:
        if not conn.execute("SELECT session_id FROM sessions WHERE session_id=?", (session_id,)).fetchone():
            raise HTTPException(status_code=404, detail="session not found")

        chunks = conn.execute(
            "SELECT chunk_index, blob_path, pseudo_transcript FROM chunks WHERE session_id=? ORDER BY chunk_index ASC",
            (session_id,),
        ).fetchall()
        if not chunks:
            conn.execute("UPDATE sessions SET finalized_at=?, revoked=? WHERE session_id=?", (utc_now_iso(), 1 if req.revoked else 0, session_id))
            conn.commit()
            return {"session_id": session_id, "segments": []}

        pseudo_segments: list[dict[str, Any]] = []
        audio_packets: list[np.ndarray] = []
        running_ms = 0
        for row in chunks:
            pseudo = (row["pseudo_transcript"] or "").strip()
            raw = _read_and_decrypt(Path(row["blob_path"]))
            decoded = _decode_audio_bytes(raw)
            if decoded is not None and not pseudo:
                audio, sr = decoded
                audio_packets.append(_to_16k_mono(audio, sr))
            if pseudo:
                text = pseudo
                duration_ms = max(1500, len(text.split()) * 350)
                pseudo_segments.append(
                    {
                        "id": f"{session_id}_pseudo_{row['chunk_index']}",
                        "speaker_id": None,
                        "speaker_label": "unknown_speaker_1",
                        "language_code": _guess_language(text),
                        "start_ms": running_ms,
                        "end_ms": running_ms + duration_ms,
                        "text": text,
                        "asr_conf": 0.95,
                        "diar_conf": DIARIZATION_FALLBACK_CONF,
                    }
                )
                running_ms += duration_ms + 100

        model_segments: list[dict[str, Any]] = []
        if audio_packets:
            full_audio = np.concatenate(audio_packets).astype(np.float32)
            with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
                tmp_path = Path(tmp.name)
            try:
                sf.write(str(tmp_path), full_audio, 16000)
                model_segments = _build_segments_from_models(conn, full_audio, tmp_path, session_id)
            finally:
                try:
                    tmp_path.unlink(missing_ok=True)
                except Exception:
                    pass

        segments = model_segments if model_segments else pseudo_segments

        for seg in segments:
            conn.execute(
                """
                INSERT OR REPLACE INTO segments(
                  id, session_id, speaker_id, speaker_label, language_code,
                  start_ms, end_ms, text, asr_conf, diar_conf, created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    seg["id"],
                    session_id,
                    seg["speaker_id"],
                    seg["speaker_label"],
                    seg["language_code"],
                    int(seg["start_ms"]),
                    int(seg["end_ms"]),
                    seg["text"],
                    float(seg["asr_conf"]),
                    float(seg["diar_conf"]),
                    utc_now_iso(),
                ),
            )

        conn.execute(
            "UPDATE sessions SET finalized_at=?, revoked=? WHERE session_id=?",
            (utc_now_iso(), 1 if req.revoked else 0, session_id),
        )
        conn.commit()
    return {"session_id": session_id, "segments": segments}


@app.post("/v1/speakers/enroll")
async def enroll_speaker(req: EnrollSpeakerRequest) -> dict[str, Any]:
    sample_path: str | None = None
    embedding_json: str | None = None
    if req.sample_audio_b64:
        raw = base64.b64decode(req.sample_audio_b64)
        p = ENROLL_DIR / f"{req.speaker_id}.bin"
        _encrypt_and_write(p, raw)
        sample_path = str(p)
        decoded = _decode_audio_bytes(raw)
        if decoded is not None:
            audio, sr = decoded
            emb = PIPELINE.speaker_embedding(_to_16k_mono(audio, sr))
            if emb is not None:
                embedding_json = json.dumps(emb.tolist())

    with _connect() as conn:
        conn.execute(
            """
            INSERT OR REPLACE INTO speakers(speaker_id, display_name, is_user, enrolled_at, sample_path, embedding_json)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (
                req.speaker_id,
                req.display_name,
                1 if req.is_user else 0,
                utc_now_iso(),
                sample_path,
                embedding_json,
            ),
        )
        conn.commit()
    return {
        "speaker_id": req.speaker_id,
        "status": "enrolled",
        "speaker_verify_threshold": SPEAKER_VERIFY_THRESHOLD,
    }


@app.post("/v1/query")
async def query(req: QueryRequest) -> dict[str, Any]:
    with _connect() as conn:
        scoped = _search_segments(
            conn=conn,
            query=req.query,
            session_id=req.session_id,
            speaker_ids=req.speaker_ids,
            languages=req.languages,
            limit=8,
        )
        if not scoped:
            scoped = _search_segments(conn, req.query, None, req.speaker_ids, req.languages, limit=8)

        context_lines = []
        source_ids = []
        for row in scoped:
            context_lines.append(f"[{row['language_code']}] {row['speaker_label']}: {row['text']}")
            source_ids.append(row["id"])
    context = "\n".join(context_lines)
    answer = await _grok_answer(context, req.query)
    return {
        "answer_text": answer,
        "answer_audio_url": None,
        "source_ids": source_ids,
    }


@dataclass
class _RunConfig:
    host: str = "0.0.0.0"
    port: int = 8088


if __name__ == "__main__":
    import uvicorn

    cfg = _RunConfig(
        host=os.environ.get("LIZA_API_HOST", "0.0.0.0"),
        port=int(os.environ.get("LIZA_API_PORT", "8088")),
    )
    uvicorn.run("app:app", host=cfg.host, port=cfg.port, reload=False)
