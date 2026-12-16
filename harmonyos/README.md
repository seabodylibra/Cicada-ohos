# Cicada-ohos — native platform port, development in progress

Upstream: https://github.com/wquguru/cicada
Baseline: 31c644237d639feaa2c139790e2f9763e2b32269

This is the first implementation increment, not an installable release. It preserves the upstream repository and root Apache-2.0 license. No Android runtime or wrapper is used.

Implemented source: PCM16 WAV encoding; bilingual SRT and approved correction application; HarmonyOS AudioCapturer chunk recorder (8-second independent WAV files, bounded write queue, temp/rename); provider-scoped Asset Store key adapter. Platform code has not been compiled or exercised with the SDK.

## Validation and gaps

The portable algorithms are checked with Node 22 (see tests). The HarmonyOS SDK, Hvigor, signing and devices were unavailable in the authoring environment. No HAP exists; no claim of recording stability or byte-for-byte session compatibility. A failed recording is explicitly incomplete; completed WAV chunks are retained. Crash recovery/index, queue overflow recovery, background task ownership, UI, speech recognition, live subtitles, notes, provider requests, Markdown and DOCX, import/playback, and upstream parity tests are not yet wired. The voiceprint C and CC BY 4.0 model remain upstream; do not copy/fork them.

## Next integration

Create a Stage-model ArkTS entry project in DevEco Studio (HarmonyOS API 12 compatible baseline, current installed SDK for compilation); preserve the module paths. Bind microphone permission, continuous audioRecording task and UIAbility lifecycle before enabling background mode. Write sessions atomically with sorted keys, whole-second UTC dates, optional nil fields omitted and unknown session fields retained, as specified by upstream tests. Network queue must persist audio references and never discard raw audio on failed recognition. Reuse upstream prompts and provider request shapes, including Ling AAC, other providers WAV. Keep keys out of preferences, logs and exports.

Sources: root AGENTS.md; android/AGENTS.md; android/README.md; Android core Models.kt, Audio.kt, Export.kt, Correction.kt, Segmenter.kt, Providers.kt, Ling.kt, SessionStore.kt; Android cli Tests.kt (selected parity tests). This is a partial audit, not a review of every upstream file.
