# 已知问题、系统权限限制与替代方案

本文档如实记录 HarmonyOS NEXT 平台当前存在的系统权限边界、行为差异及对应的可行替代方案。

## 社区测试版的录音与重试

- 仅录音模式需开启保存录音，手动停止。后台权限、音频焦点及剩余存储空间都会影响结果。
- 在线转写失败时，最多在内存中暂存 40 个网络异常片段。溢出、非网络错误、停止时仍未完成的片段可能缺失。显示的范围是最早至最晚缺段的跨度，其中可包含已成功的字幕。异常退出时统计可能丢失。
- 重新转写会把整段音频发送给所选服务商，可能产生费用。新记录保存转写结果，原音频仍在旧记录中。长音频解码需要较多内存，请先导出备份。
- 个人签装升级应使用相同包名与签名身份。签名冲突时先取消，切勿为尝试升级直接卸载。

## 1. 全局跨应用悬浮字幕窗（`ohos.permission.SYSTEM_FLOAT_WINDOW` 受限 ACL）

- **原因**：在 HarmonyOS NEXT 中，通过 `window.createWindow({ windowType: window.WindowType.TYPE_FLOAT })` 创建全局跨应用悬浮窗需要申请受限 ACL 权限 `ohos.permission.SYSTEM_FLOAT_WINDOW`。普通个人开发者签名及未获华为特殊场景白名单审批的应用无法获取该权限（调用会返回错误码 `201`）。
- **当前实现与替代方案**：
  1. 已实现 **应用内可拖拽悬浮字幕子窗**（`windowStage.createSubWindow`），并申请标准权限 `ohos.permission.PRIVACY_WINDOW`，默认开启 `setWindowPrivacyMode(true)`（截屏/共享屏幕自动隐藏；打开「共享屏幕时让对方看到」后解除并显示「对方可见」提示）。
  2. 跨应用看课件/视频时，推荐使用 HarmonyOS NEXT 原生 **分屏模式** 或 **自由多窗（悬浮窗形态）** 运行知了——知了已完整声明 `supportWindowMode: ["fullscreen", "split", "floating"]` 并针对窄窗/分屏做了自适应排版。

## 2. 手机端持久化任意文件夹授权（`ohos.permission.FILE_ACCESS_PERSIST`）

- **原因**：`@kit.CoreFileKit` 的 `fileShare.persistPermission` / `activatePermission` 需要 `ohos.permission.FILE_ACCESS_PERSIST`，该权限在 HarmonyOS NEXT 上主要面向平板 / PC / 2-in-1 设备的自定义路径持久化，在部分手机机型上可能受限。
- **当前实现与替代方案**：
  1. 在设置中提供 **双模式 Obsidian 目录联动**：
     - **推荐模式（全机型通用）**：使用 `picker.DocumentViewPicker.save({ pickerMode: picker.DocumentPickerMode.DOWNLOAD })`，系统将为用户持久授权应用专属公共下载目录 `Download/com.wquguru.cicada/`，无需受限 ACL 权限。用户可直接将 Obsidian 手机端库目录或 Syncthing/云盘同步目录指向该文件夹。
     - **自定义目录模式（平板 / 2-in-1）**：使用 `DocumentSelectMode.FOLDER` + `fileShare.persistPermission`，支持直接写入 Obsidian Vault 内任意已授权子文件夹。
  2. 此外，任意会议详情页均支持通过系统文件选择器手动导出单个 `.md`、`.srt` 或 `.docx` 到设备任意位置。

## 3. 系统内部声音采集（`OH_AVScreenCapture`）的隐私屏蔽

- **原因**：`AudioCapturer` 的 `SOURCE_TYPE_PLAYBACK_CAPTURE` 自 API 12 起已被鸿蒙官方废弃，官方替代接口为原生 C 接口 `OH_AVScreenCapture`（`OH_ALL_PLAYBACK`）。当其他应用将其音频流标记为 `PRIVACY_TYPE_PRIVATE`、或正在进行语音/视频通话（如微信/腾讯会议通话）及受 DRM 版权保护媒体播放时，系统会出于隐私保护将内录流静音。此外，启动内录时系统会强制弹出用户确认授权框。
- **当前实现与替代方案**：
  1. 已通过 `libcicada_native.so` 实现原生 `OH_AVScreenCapture` 内录，并调用 `OH_AVScreenCapture_ContentFilter_AddAudioContent(..., OH_SCREEN_CAPTURE_CURRENT_APP_AUDIO)` 自动排除知了自身播报音。
  2. 若检测到授权取消或通话场景被静音，界面会明确提示原因，用户可一键切换至 **「面对面 / 麦克风」** 模式（扬声器外放收音），与官方 Android / iOS 版一致。

## 4. 真机安装需自行签名

- **原因**：HarmonyOS NEXT 不允许真机直接安装未签名 HAP，而自动化构建与 CI 环境中不包含用户的华为开发者私钥和证书。
- **解决方案**：当前构建产出位于 `harmonyos/entry/build/default/outputs/default/entry-default-unsigned.hap`。请使用 DevEco Studio 打开 `harmonyos/`，登录个人华为开发者账号开启 **Automatically generate signature** 后即可一键安装到鸿蒙真机。

## 5. 90–120 分钟长时间课堂录音的功耗与存储注意事项

- 实时录音采用 16 kHz 单声道 AAC-LC，目标码率 32 kbps。按目标码率估算两小时约 28.8 MB，实际大小随编码器和音源变化。结束封装时 AAC 和 M4A 会短暂同时占用空间。封装失败保留 AAC，异常退出可能缺少尾部。编码器启动失败回退到 WAV，两小时约 230 MB。旧 WAV、导入和示例文件不会自动转码。
- 建议在系统「设置 › 应用和服务 › 应用启动管理」中允许知了后台活动，避免极端低电量省电模式下被系统回收网络访问。

## 6. 尚未覆盖的真机人工验证项

- 已完成 [MRDI-W10 平板短测](RECORDING_AUDIT.md)，覆盖前后台、熄屏续录和系统录音机双向并发。仍需验证：
  - 系统麦克风权限弹窗、真实焦点暂停与停止、锁屏 90–120 分钟连续录音耗电曲线；
  - `OH_AVScreenCapture` 系统内录弹窗在各主流课程/视频 App 下的实际采集表现；
  - 面对面外放 TTS 时真机扬声器回声抑制效果与蓝牙耳机切换；
  - Obsidian 移动端读取 `Download/com.wquguru.cicada/` 的自动刷新体验。
