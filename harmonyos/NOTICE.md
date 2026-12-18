# 来源与署名

- 鸿蒙社区移植维护者为 [seabodylibra](https://github.com/seabodylibra/Cicada-ohos)。上游 [Cicada](https://github.com/wquguru/cicada) 由 wquguru 维护。代码沿用 [Apache License 2.0](../LICENSE)，鸿蒙移植增加 ArkUI、系统音频适配、社区版联网选择和录音恢复提示。保留上游版权与许可声明。
- 应用图标来自上游 [docs/icon.png](../docs/icon.png)，由资源脚本同步。正式推广前应另行核实名称、标识和示例音频的再分发范围。此社区版不代表上游官方发布。
- 端侧声纹使用 [WeSpeaker](https://github.com/wenet-e2e/wespeaker) 的 VoxCeleb ResNet34-LM 模型，按 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 署名。上游将权重转换为 voiceprint.bin，鸿蒙版复用其 C 推理实现。
- 示例录音来自上游 Android sample.wav，双语示例文本与纪要依据[示例脚本](../scripts/make-sample.sh)整理。
