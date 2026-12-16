# 上游同步与长期维护指南 (`wquguru/cicada` → `Cicada-ohos`)

`Cicada-ohos` 保留了官方仓库 [wquguru/cicada](https://github.com/wquguru/cicada) 的完整目录结构与 Git 历史，所有鸿蒙端代码均隔离在 `harmonyos/` 与 `.github/workflows/harmonyos.yml` 中，以最小化合并冲突、支持长期跟进上游更新。

## 远端配置

```bash
git remote -v
# origin    https://github.com/seabodylibra/Cicada-ohos.git
# upstream  https://github.com/wquguru/cicada.git
```

## 一键同步上游流程

```powershell
# 1. 预检上游是否有新提交（不改动当前分支）
./harmonyos/scripts/sync-upstream.ps1 -DryRun

# 2. 拉取并合并上游 main、同步共享资源并运行全部回归测试
./harmonyos/scripts/sync-upstream.ps1
```

## 上游变更检查清单

每次合并上游更新后，重点核对以下四处是否发生变化：

1. **提示词与模型列表**：检查上游 `android/core/.../Providers.kt`、`Translator.kt`、`Notes.kt`、`Speakers.kt` 是否有提示词或默认模型 ID 变更，并同步更新 `harmonyos/entry/src/main/ets/core/` 中对应文件。
2. **数据格式与导出规范**：检查 `Tests/fixtures/` 下是否有新增或变更的 Fixture，`test.ps1` 会自动检验逐字节一致性。
3. **声纹 C 引擎**：因 `CMakeLists.txt` 直接引用 `linux/native/voiceprint.c`，上游优化会自动生效；同步后执行 `./harmonyos/scripts/build.ps1` 验证 NDK 编译。
4. **版本号与语言包**：`harmonyos/scripts/sync-resources.py` 会自动读取根目录 `VERSION` 更新 `AppScope/app.json5` 与 `oh-package.json5`，并同步最新 `Resources/*.lproj` 与 `voiceprint.bin`。
