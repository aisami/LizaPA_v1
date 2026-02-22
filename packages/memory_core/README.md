# memory_core

Core memory layer for Liza mobile:
- SQLite + FTS for utterances, notes, and conversation segments.
- Session consent and speaker profile schema.
- Scoped retrieval (session/speaker/language aware).
- Consolidation and retention workers.
- Export to `short_memory.txt`, `medium_memory.txt`, `long_memory.txt`.

## New APIs
- `startAuthorizedSession(...)`
- `appendConversationSegment(...)`
- `attachAudioAsset(...)`
- `finalizeSession(...)`
- `revokeSessionConsent(...)`
- `enrollSpeaker(...)`
- `searchContextScoped(...)`
- `applyRetentionPolicy(...)`

## Provider Config
`MemoryService.open(...)` now supports explicit provider config:
- `openAiApiKey` for embeddings.

LLM providers support:
- Grok (`GrokLlmProvider`)
- OpenAI
- llama.cpp (OpenAI-compatible endpoint)

## Retention Defaults
- Conversation segments: 7 days
- Medium notes: 90 days
- Long notes: 365 days
