# 功能对照表（Mac / Android / HarmonyOS NEXT）

| 功能模块 | 官方 Mac | 官方 Android | Cicada-ohos (HarmonyOS NEXT) | 实现说明与差异 |
|---|---|---|---|---|
| **高质量麦克风录音** | 支持 | 支持 | **已完整实现** | `@kit.AudioKit` `AudioCapturer` 16 kHz 单声道 Int16 PCM。暂停后等恢复通知，永久中断后需手动重新开始 |
| **90–120 分钟后台连续录音** | 支持 | 支持 (FGS) | **长测待验证** | WAV 和 AAC 均完成[平板锁屏短测](RECORDING_AUDIT.md) |
| **断网缓存与自动续传** | 支持 | 部分 | **有界重试** | 停止时记录缺段数及首尾范围。`@kit.NetworkKit` 连接监听 + 有界离线分段队列（40 段上限），超出上限淘汰最早分段，联网后补转写队列内分段 |
| **系统内部声音采集** | 支持 (Core Audio) | 支持 (AudioPlaybackCapture) | **已实现（受系统隐私策略约束）** | 原生 NDK `OH_AVScreenCapture` (`OH_ALL_PLAYBACK` + 过滤自身)；通话与 `PRIVACY_TYPE_PRIVATE` 应用被系统静音 |
| **实时语音识别 & 双语字幕** | 端侧+云端 | 云端 AI | **已完整实现** | 复用上游 `Segmenter` + `VoiceGate` + Verbatim 三行听写提示词 + 噪声/幻觉过滤 |
| **面对面按住说话 & 同声传译** | 支持 (含虚拟麦) | 支持 (外放) | **已完整实现 (外放 + 180° 对屏)** | 严格仅朗读译文，优先云端 TTS（Ming/Gemini），降级 `@kit.CoreSpeechKit` 本机 TTS，播报期自动静音防回声 |
| **AI 会议纪要与鱼骨图** | 支持 | 支持 | **已完整实现** | 45s 增量更新 + 冻结历史议题 + 100 分钟以上自动分段汇总 + 时间戳跳转 |
| **术语纠错 & 专业词表** | 支持 | 支持 | **已完整实现** | 复用上游 `pinyin.tsv` 拼音近音匹配 + 会中确认卡片 + 整场替换 + 词表批量导入 + 20 步撤销 |
| **AI 服务商支持** | Ling/OR/ZenMux/Custom | Ling/OR/ZenMux/Custom | **已完整实现** | 完整支持 4 大服务商、4 步连通性诊断、独立听写/纪要端点、局域网 HTTP |
| **API Key 系统安全存储** | 0600 文件 | AndroidKeyStore | **已完整实现** | `@kit.AssetStoreKit` 硬件级安全存储 + `Log.scrub` 日志脱敏，绝不明文落盘 |
| **端侧说话人声纹识别** | Core ML | NDK (`voiceprint.c`) | **已完整实现** | CMake 直接编译上游 `linux/native/voiceprint.c`（`arm64-v8a` + `x86_64`），NAPI 异步推理 |
| **原始录音保存 & 回放** | M4A | M4A | **真机 AAC 已保存并离线解码** | 优先 M4A，兼容 ADTS 和旧 WAV，支持进度条拖动、点击字幕/要点跳转、`1×/1.5×/2×` 倍速播放 |
| **导入录音与重新转写** | 支持 | 支持 | **已完整实现** | 支持 `.wav`/`.m4a`/`.mp3`/`.aac`/`.mp4`/`.flac`/`.ogg`（原生 `OH_AVDemuxer` + `OH_AudioCodec`），支持历史记录一键重转写 |
| **导出 Markdown / SRT / DOCX** | 支持 | 支持 | **已完整实现** | 逐字节复用上游格式与纯 ArkTS PKZIP `.docx` 打包器 |
| **Obsidian 授权文件夹联动** | 支持 | 支持 (SAF) | **已完整实现** | 双模式：`DocumentPickerMode.DOWNLOAD`（全机型可用）+ `DocumentSelectMode.FOLDER`（平板/2-in-1 持久授权），Frontmatter 逐字节一致 |
| **悬浮字幕与防截屏** | 桌面浮窗 | `TYPE_APPLICATION_OVERLAY` | **分层实现（见已知问题）** | 应用内可拖拽防截屏子窗（`createSubWindow` + `PRIVACY_WINDOW`）+ 分屏/多窗适配；全局悬浮窗受 `SYSTEM_FLOAT_WINDOW` ACL 限制 |
| **深色模式 / 平板 / 横屏 / 分屏** | 桌面窗口 | 仅浅色/单列 | **已完整实现** | 自动跟随系统深浅色、沉浸式避让区、宽屏（≥720 vp）自动双栏布局 |
| **公网分享链接 (`cicada.indaloop.app`)** | 支持 | 支持 | 计划中 | 核心记录/本地导出/Obsidian 联动已就绪，Web 分享客户端将在下一阶段接入 |
| **声音克隆录制 (Ling)** | 支持 | 支持 | 计划中 | 已保留音色目录框架，参考音频录制页将在后续版本补齐 |
