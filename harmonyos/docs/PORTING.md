# Porting design and release gates

| Area | Upstream | HarmonyOS plan / status |
| --- | --- | --- |
| Audio | Capture.kt, Recorder.kt, Segmenter.kt | Audio Kit + bounded disk spool; adapter added, SDK verification pending |
| Background | ListenService.kt | UIAbility audioRecording continuous task, permission and cancellation; pending |
| AI | Ling.kt, Providers.kt, Translator.kt, Notes.kt | One HTTP client, provider-specific audio shapes, persisted retry queue; pending |
| Keys | KeyStore.kt | Asset Store Kit adapter added, SDK verification pending |
| Records | Models.kt, Json.kt, SessionStore.kt | session.json parity, preserve unknown fields, atomic writes; pending |
| Export | Export.kt, FolderExport.kt | SRT core added; Markdown/DOCX and picker grant pending |
| Speaker | linux/native/voiceprint.c | N-API bridge links original C and pinned model; pending |
| UI | Android activities | ArkUI adaptive layouts, upstream localization, dark mode; pending |
| System capture | AudioPlaybackCapture | API 26 system audio recording, check user consent and protected-source restrictions; pending |
| Overlay | Overlay.kt | Validate public window API and permission on actual device, otherwise in-app subtitles; pending |

## Release gates
- No HAP release until actual SDK build, signing and install pass.
- Exercise 90 and 120 minute microphone sessions, background/lock, interruptions, low storage, process kill, offline/reconnect, retry dedupe, battery and peak memory. Verify no missing PCM frames or explicitly report gaps.
- PCM16 mono 16 kHz is 32 kB/s, about 230.4 MB for 120 minutes before headers. Keep compressed archival encoding separate from ASR clip encoding.
- Run Android/Mac fixture parity on exports and session.json; reuse original strings and prompts; no silent capability claims.
- Never commit secrets or log audio/transcripts by default. Obtain recording consent and disclose cloud audio transfer.
- Use a stable distinct bundle ID for this unofficial fork; no upstream signing keys.
- Keep upstream main history; review changes to shared paths before merging. Do not bump root VERSION independently.
