# 知了 Cicada · HarmonyOS NEXT 原生客户端 (`Cicada-ohos`)

`Cicada-ohos` 是开源项目 [wquguru/cicada](https://github.com/wquguru/cicada) 的原生 **HarmonyOS NEXT** 客户端移植版，使用纯 **ArkTS + ArkUI + Stage 模型 + 原生 C/NAPI** 构建，零第三方 ArkTS 依赖，保留与官方 Mac / Android 版本逐字节一致的会议记录格式（`session.json`）、提示词、多语言文案、YAML Frontmatter 导出格式及端侧 WeSpeaker ResNet34-LM C 声纹识别引擎。

[社区测试版安装与使用](BETA.md) · [隐私说明](PRIVACY.md) · [发布验证](COMMUNITY_RELEASE.md)

## 核心能力

- 本地录音和内置示例无需 Key。联网 AI 默认关闭，升级后也需在设置中主动开启。

- **麦克风与后台录音**：
  - `@kit.AudioKit`（`AudioCapturer` 16 kHz / 16-bit / 单声道）+ `@kit.BackgroundTasksKit`（`audioRecording` 长时任务）。已通过[平板短时锁屏测试](RECORDING_AUDIT.md)，90–120 分钟连续录课仍需验证。
  - **AAC 录音**。实时录音以 16 kHz 单声道、目标 32 kbps 写入 `system.aac`，结束后封装为 `system.m4a`。编码器启动失败时回退 WAV，保留旧录音兼容。Ling 语音分段目标 24 kbps，其他服务商保持 WAV。
  - **断网缓存与自动续传**：集成 `@kit.NetworkKit` 实时网络监听，断网时有界队列缓存语音分段，网络恢复后尝试重传。最多保留 40 段，停止后不再重试。
  - **长课堂分段总结**：延续上游超过 100 分钟自动分段并行生成 + 汇总合并机制，避免上下文超长截断。
- **实时语音识别、双语字幕与面对面同传**：
  - 自适应端点检测（`Segmenter` + `VoiceGate` + 100 Hz 高通去低频轰鸣 + 稳态噪声抑制）。
  - 面对面模式支持「按住说话」与 180° 对屏双人翻译，优先调用云端语音（Ming / Gemini）并自动降级为 `@kit.CoreSpeechKit` 本机 TTS，朗读期间自动静音防回声。
- **AI 会议纪要、知识点提取与术语纠错**：
  - 每 45 秒增量更新结构化纪要（摘要、议题时间轴、要点时间戳跳转、鱼骨图因果分析、结论、带负责人待办、人名与专业术语）。
  - 集成上游 `pinyin.tsv` 拼音近音匹配、会中实时术语纠错、待确认人名卡片、词表批量导入（`正确词 = 误听1, 误听2`）与 20 步撤销栈。
- **多 AI 服务支持与硬件级安全存储**：
  - 原生支持 **Ling**、**OpenRouter**、**ZenMux** 及 **OpenAI 兼容自定义 API**（支持局域网 `http://`，支持独立配置听写与纪要端点/模型/Key）。
  - 内置 4 步连通性诊断（连通性 / Key / 文本与 JSON / 音频听写）。
  - API Key **仅存于鸿蒙硬件级安全存储 `@kit.AssetStoreKit`**，严禁写入日志、源码、配置文件或导出文件。
- **端侧说话人识别（C 引擎零分叉复用）**：
  - CMake 直接编译上游 `linux/native/voiceprint.c`（WeSpeaker ResNet34-LM 256 维声纹），在 NAPI 后台线程池异步计算声纹，不阻塞录音和 UI。
- **系统内部声音采集**：
  - 原生 NAPI 接入鸿蒙官方 `OH_AVScreenCapture`（`OH_ALL_PLAYBACK` + 过滤知了自身音频），开始时触发系统录屏/内录授权框。
- **导入录音、重新转写与多格式导出（Obsidian 联动）**：
  - 支持导入 `.wav`、`.m4a`、`.mp3`、`.aac`、`.mp4`、`.flac`、`.ogg`（通过原生 `OH_AVSource` + `OH_AVDemuxer` + `OH_AudioCodec` 解码重采样为 16 kHz 单声道 PCM）。
  - 支持历史记录回放（拖动进度条、点击字幕/要点跳转、`1×/1.5×/2×` 倍速）与联网重新转写。重新转写会生成新记录，录音仍在原记录中。
  - 导出 **Markdown (`.md`)**、**SRT (`.srt`)**、**Word (`.docx`)**，并支持授权文件夹 / `Download/com.wquguru.cicada` 自动同步 Markdown（含 Obsidian YAML Frontmatter 与 `#cicada` 标签）。
- **鸿蒙全场景与视觉适配**：
  - 完整适配手机、平板、横屏、分屏、2-in-1、深色模式与沉浸式状态栏/导航条避让。
  - 提供可拖拽、可收起、默认防截屏（`ohos.permission.PRIVACY_WINDOW`）的悬浮字幕子窗。

## 目录结构

```text
harmonyos/
├── AppScope/                       # 应用级配置与多语言应用名 (默认共存包名 com.wquguru.cicada.ohos)
├── entry/
│   └── src/main/
│       ├── module.json5            # 权限、audioRecording 长时后台模式与文件打开声明
│       ├── cpp/                    # 原生 NDK/NAPI 模块 (libcicada_native.so)
│       │   ├── CMakeLists.txt      # 直接编译 ../../linux/native/voiceprint.c
│       │   └── cicada_napi.c       # 声纹异步推理 + OH_AVScreenCapture + OH_AudioCodec 解码
│       └── ets/
│           ├── core/               # 17 个平台无关纯 ArkTS 核心引擎模块（可独立单测）
│           ├── platform/           # 鸿蒙系统服务适配（AssetStore/AudioKit/MediaKit/FileKit/Window）
│           ├── ui/                 # ArkUI 页面与响应式组件
│           ├── pages/              # Index 主壳与 FloatingSubtitlePage 悬浮子窗
│           └── entryability/       # EntryAbility 沉浸式与深色模式生命周期
├── scripts/
│   ├── sync-resources.py           # 同步上游语言包、声纹模型、示例音频、拼音表与 VERSION
│   ├── build.ps1                   # 一键同步资源、装依赖并编译 debug/release HAP
│   ├── test.ps1                    # 一键运行核心单测与上游 Fixture 字节级一致性测试
│   └── sync-upstream.ps1           # 上游 wquguru/cicada 自动同步与回归脚本
├── tests/run-tests.mjs             # 自动化测试套件
├── FEATURE_MATRIX.md               # Mac / Android / HarmonyOS 功能对照表
├── KNOWN_ISSUES.md                 # 系统权限边界、已知问题与替代方案
└── UPSTREAM_SYNC.md                # 上游跟进与同步维护指南
```

## 构建、签名与安装说明

### 1. 环境要求

- **DevEco Studio 5.0+ / 6.0**（已实测 DevEco Studio 6.0 + HarmonyOS SDK `26.0.0`，`compatibleSdkVersion: 5.0.0(12)` 覆盖 HarmonyOS NEXT 5.0+ / 6.0+ 全系机型）。
- Python 3.10+（用于 `sync-resources.py`）与 Node.js 20+（用于自动化测试）。

### 2. 命令行构建与测试

```powershell
# 运行自动化测试（含上游 Tests/fixtures/folder-export 逐字节一致性验证）
./harmonyos/scripts/test.ps1

# 构建默认共存版 Debug HAP（包名 com.wquguru.cicada.ohos，可与安卓版 com.wquguru.cicada 并存）
./harmonyos/scripts/build.ps1 -Mode debug

# 构建默认共存版 Release HAP
./harmonyos/scripts/build.ps1 -Mode release

# 构建正式同包名版 Release HAP（包名 com.wquguru.cicada，产物位于 harmonyos/entry/build/official/outputs/default/）
./harmonyos/scripts/build.ps1 -Mode release -Product official
```

### 3. 真机签名与安装

HarmonyOS NEXT 强制要求安装至真机的 HAP 必须具备有效签名（`.p7b` + `.p12` + `.cer`）：

1. 使用 **DevEco Studio** 打开 `harmonyos/` 目录。
2. 连接已开启「开发者模式」与「USB 调试」的鸿蒙真机，确认 `hdc list targets` 能识别设备。
3. 进入 **File › Project Structure › Project › Signing Configs**，登录华为开发者账号并勾选 **Automatically generate signature**（自动签名），或配置你的正式发布证书（请勿将私钥与签名密码提交到 Git）。
4. 点击 **Run** 或使用命令行安装已签名 HAP：

```powershell
hdc install harmonyos/entry/build/default/outputs/default/entry-default-signed.hap
```

### 4. 与 Obsidian 联动

1. 打开知了 **设置 › 会后存到文件夹（Obsidian 联动）**。
2. 手机端推荐点击 **「授权 Download 联动目录」**（系统自动授权 `Download/com.wquguru.cicada`，全机型可用）；平板 / 2-in-1 也可点击 **「选择自定义 Obsidian 文件夹」** 直接指向库内子目录。
3. 开启 **「会议结束后自动导出 Markdown」**，每场课堂或会议结束后将自动写入带标准 YAML Frontmatter 的 `.md` 文件。

## 开源许可与第三方致谢

- 本项目遵循与上游一致的 **[Apache-2.0](../LICENSE)** 许可证，完整保留原始版权声明。
- 端侧声纹识别模型来自 [WeSpeaker](https://github.com/wenet-e2e/wespeaker) 的 **ResNet34-LM**（训练于 VoxCeleb 数据集，采用 **CC BY 4.0** 许可），推理代码直接复用上游 `linux/native/voiceprint.c`。
