# AGENTS.md (HarmonyOS NEXT)

The HarmonyOS NEXT native port (`Cicada-ohos`): built with ArkTS, ArkUI, HarmonyOS NEXT Stage model, and native C/NAPI. The root `AGENTS.md` applies too (no third-party ArkTS libraries, `LingClient` gate, Mac/Android reference record format and prompts, single `VERSION`, Apache-2.0 license).

## Rules

- Pure ArkTS + ArkUI + official HarmonyOS SDK only; zero third-party ohpm packages and zero Android emulation/wrapping.
- On-device speaker recognition compiles upstream `linux/native/voiceprint.c` directly from `entry/src/main/cpp/CMakeLists.txt` (`libcicada_native.so`): never copy or fork `voiceprint.c`. Keep WeSpeaker ResNet34-LM (CC BY 4.0) thresholds (`JOIN=0.5`, `START_NEW=0.5`, `NEW_SECONDS=2.0`, `SHOWN_AFTER=5`) and `SpeakerNamer` prompt identical to upstream.
- API keys live exclusively in HarmonyOS hardware-backed `@kit.AssetStoreKit` (`SecureKeyStore.ets`): never write keys to `settings.json`, Preferences, logs (`Log.scrub`), source code, or exported files.
- Keep `entry/src/main/ets/core/` 100% platform-independent (zero `@kit.*` imports) so `harmonyos/scripts/test.ps1` and GitHub Actions can verify every engine and upstream fixture in Node.js without a device.
- Keep shared resources (`Resources/*.lproj`, `android/app/src/main/strings`, `linux/models/voiceprint.bin`, `android/app/src/main/assets/sample.wav`, `android/cli/src/main/resources/pinyin.tsv`, `VERSION`, `docs/icon.png`) synced via `harmonyos/scripts/sync-resources.py`; never duplicate synced binaries in git.
- Never claim `声音不出本机` for ASR on HarmonyOS NEXT: speech audio is sent to the user's chosen AI provider (Ling / OpenRouter / ZenMux / OpenAI-compatible Custom), while voiceprints run locally on-device.
- Never fabricate HarmonyOS APIs; verify every Kit/NDK signature against the installed SDK `.d.ts` / `.h` headers.
- Commits use the `(harmonyos)` scope: `feat(harmonyos):` / `fix(harmonyos):`.

## Recording reliability

- Prioritize recoverable audio and background continuity over energy savings and file size. Check Huawei's [audio focus guidance](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/audio-playback-concurrency/) and [background task API](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-resourceschedule-backgroundtaskmanager/) against the installed SDK. Guard APIs above the minimum version.
- Request audioRecording only for live capture. Surface denial and cancellation. Match cancellation by task ID on API 15+. Never restart on STOP. Resume only a paused, current capturer on RESUME. Finalize existing audio on permanent interruption.
- Keep capture callbacks short. Preserve ordered PCM, bounded buffering and encoder drain. Use 16 kHz mono AAC-LC (32 kbps local M4A, 24 kbps Ling ADTS). Keep WAV fallback and retain ADTS until M4A publication succeeds. Read Int16Array byteLength and byteOffset explicitly at the native boundary. Suspend hidden UI work independently of capture, transcription and storage.
- Run the tests and assemble a HAP. Report lock-screen continuity and energy savings only after controlled device runs. See [recording audit](RECORDING_AUDIT.md).

## Commands

```powershell
# Sync upstream strings/models/version & run unit + fixture parity tests
./harmonyos/scripts/test.ps1

# Build debug or release HAP
./harmonyos/scripts/build.ps1 -Mode debug
./harmonyos/scripts/build.ps1 -Mode release

# Sync with upstream wquguru/cicada and run regression tests
./harmonyos/scripts/sync-upstream.ps1
```
