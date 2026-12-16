/*
 * Complete Settings Screen & Sub-Panels:
 * - AI Service (Ling / OpenRouter / ZenMux / OpenAI-compatible Custom, AssetStoreKit key management,
 *   separate Hear/Notes base & key, live 4-step AICheck diagnostics, model catalog fetch)
 * - Language & Translation settings
 * - Recording, On-device Speaker Voiceprint, Hold-to-Speak TTS, Terminology Fixes, Silence Auto-End
 * - Vocabulary / Glossary Management (add, batch paste `Word = heard1, heard2`, delete)
 * - Obsidian / Authorized Folder Export (Folder Picker + Download mode + Backfill sync)
 * - Floating Subtitle & Screen-Share Privacy
 * - About, Apache-2.0 License & WeSpeaker CC BY 4.0 Attribution
 */

import { AICheck, CheckStep, StepStateKind } from '../core/AICheck';
import { LingClient } from '../core/LingClient';
import { ModelInfo, Provider, Providers } from '../core/Providers';
import { Strings } from '../core/Strings';
import { Languages } from '../core/Support';
import { VocabularyTerm } from '../core/Vocabulary';
import { AppController } from '../platform/AppController';
import { CicadaTheme, ColorPalette } from './Theme';

@Component
export struct SettingsView {
  @StorageProp('cicadaRev') rev: number = 0;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('topSafeVp') topSafe: number = 38;
  @StorageProp('bottomSafeVp') bottomSafe: number = 24;

  @State activeSubPage: string = 'root'; // 'root' | 'ai' | 'vocab' | 'export'
  @State keyInput: string = '';
  @State notesKeyInput: string = '';
  @State customBase: string = '';
  @State customHearBase: string = '';
  @State customNotesBase: string = '';
  @State customTextModel: string = '';
  @State customHearModel: string = '';
  @State customNotesModel: string = '';
  @State checkingAi: boolean = false;
  @State statusBanner: string = '';

  @State vocabImportInput: string = '';
  @State vocabAddWord: string = '';
  @State vocabAddHeard: string = '';

  onReopenOnboarding: () => void = () => {};

  aboutToAppear(): void {
    this.syncInputsFromSettings();
  }

  private syncInputsFromSettings(): void {
    const s = AppController.get().settings;
    this.customBase = s.aiCustomBase;
    this.customHearBase = s.aiCustomHearBase;
    this.customNotesBase = s.aiCustomNotesBase;
    this.customTextModel = s.aiModels.get(s.aiProvider) ?? '';
    this.customHearModel = s.aiHearModels.get(s.aiProvider) ?? '';
    this.customNotesModel = s.aiModels.get(Providers.NOTES_MODEL) ?? '';
  }

  private p(): ColorPalette {
    return CicadaTheme.of(this.isDark);
  }

  private stepStatusGlyph(st: CheckStep): string {
    if (st.state.kind === StepStateKind.Ok) return '✓';
    if (st.state.kind === StepStateKind.Running) return '…';
    if (st.state.kind === StepStateKind.Fail) return '✕';
    if (st.state.kind === StepStateKind.Busy) return '!';
    return '○';
  }

  private stepStatusColor(st: CheckStep): string {
    if (st.state.kind === StepStateKind.Ok) return this.p().ok;
    if (st.state.kind === StepStateKind.Fail) return this.p().danger;
    if (st.state.kind === StepStateKind.Busy) return this.p().warn;
    return this.p().tertiary;
  }

  @Builder
  AiServicePanel() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        Button('←')
          .width(38).height(38).borderRadius(19).backgroundColor(this.p().card).fontColor(this.p().ink).fontSize(18)
          .onClick(() => { this.activeSubPage = 'root'; this.statusBanner = ''; })
        Text(Strings.L('AI 服务与模型'))
          .fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
      }
      .width('100%')

      /* Provider selection */
      Column({ space: 10 }) {
        Text(Strings.L('服务商'))
          .fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.p().secondary)
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(Providers.ALL, (prov: Provider) => {
            Text(prov.name)
              .fontSize(14)
              .fontWeight(AppController.get().settings.aiProvider === prov.id ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(AppController.get().settings.aiProvider === prov.id ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().ink)
              .backgroundColor(AppController.get().settings.aiProvider === prov.id ? this.p().ink : this.p().ground)
              .padding({ left: 14, right: 14, top: 8, bottom: 8 })
              .borderRadius(20)
              .margin({ right: 8, bottom: 8 })
              .onClick(() => {
                const app = AppController.get();
                app.settings.aiProvider = prov.id;
                app.saveSettings();
                app.ling.keyChanged();
                this.syncInputsFromSettings();
                this.statusBanner = '';
              })
          }, (prov: Provider) => prov.id)
        }

        /* API Key stored exclusively in AssetStoreKit */
        Text(Strings.L('API Key（由鸿蒙 AssetStoreKit 硬件安全存储，绝不写入日志或导出文件）'))
          .fontSize(12).fontColor(this.p().secondary)

        if (AppController.get().ling.readStoredKey(AppController.get().settings.aiProvider) !== null) {
          Row({ space: 8 }) {
            Text(LingClient.masked(AppController.get().ling.readStoredKey(AppController.get().settings.aiProvider)!))
              .fontSize(14).fontColor(this.p().ok).layoutWeight(1)
            Button(Strings.L('删除 Key'))
              .height(32).borderRadius(16).backgroundColor(this.p().dangerPale).fontColor(this.p().danger).fontSize(12)
              .onClick(() => {
                AppController.get().ling.removeKey(AppController.get().settings.aiProvider);
                this.statusBanner = Strings.L('已从系统安全存储移除 Key');
              })
          }
          .width('100%').padding(10).backgroundColor(this.p().okPale).borderRadius(12)
        }

        Row({ space: 8 }) {
          TextInput({ placeholder: Strings.L('输入新的 API Key'), text: this.keyInput })
            .type(InputType.Password)
            .onChange((v: string) => { this.keyInput = v; })
            .layoutWeight(1).height(44).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
          Button(Strings.L('保存'))
            .height(44).borderRadius(22).backgroundColor(this.p().ink).fontColor(this.isDark ? '#15171C' : '#FFFFFF').fontSize(14)
            .onClick(() => {
              if (this.keyInput.trim().length > 0) {
                const ok = AppController.get().ling.saveKey(AppController.get().settings.aiProvider, this.keyInput.trim());
                this.keyInput = '';
                this.statusBanner = ok ? Strings.L('已加密保存至系统安全存储') : Strings.L('保存失败');
              }
            })
        }
        .width('100%')
      }
      .width('100%').padding(16).backgroundColor(this.p().card).borderRadius(22).alignItems(HorizontalAlign.Start)

      /* Custom OpenAI-compatible settings */
      if (AppController.get().settings.aiProvider === 'custom') {
        Column({ space: 10 }) {
          Text(Strings.L('OpenAI 兼容自建服务配置'))
            .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
          TextInput({ placeholder: 'API Base URL (公网用 https，本机/局域网可用 http)', text: this.customBase })
            .onChange((v: string) => { this.customBase = v; })
            .height(44).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
          TextInput({ placeholder: '翻译/纪要文本模型 ID', text: this.customTextModel })
            .onChange((v: string) => { this.customTextModel = v; })
            .height(44).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
          TextInput({ placeholder: '听写音频模型 ID (需支持音频输入)', text: this.customHearModel })
            .onChange((v: string) => { this.customHearModel = v; })
            .height(44).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
          TextInput({ placeholder: '独立听写服务 Base URL（可选，留空同上）', text: this.customHearBase })
            .onChange((v: string) => { this.customHearBase = v; })
            .height(44).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)

          Row() {
            Text(Strings.L('仅使用自定义服务（禁用 Google 翻译兜底）'))
              .fontSize(14).fontColor(this.p().ink).layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: AppController.get().settings.aiCustomOnly })
              .selectedColor(this.p().accent)
              .onChange((on: boolean) => {
                AppController.get().settings.aiCustomOnly = on;
                AppController.get().saveSettings();
              })
          }
          .width('100%')

          Row() {
            Text(Strings.L('纪要使用独立模型 / 服务'))
              .fontSize(14).fontColor(this.p().ink).layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: AppController.get().settings.aiCustomNotesOwn })
              .selectedColor(this.p().accent)
              .onChange((on: boolean) => {
                AppController.get().settings.aiCustomNotesOwn = on;
                AppController.get().saveSettings();
              })
          }
          .width('100%')

          if (AppController.get().settings.aiCustomNotesOwn) {
            TextInput({ placeholder: '独立纪要 Base URL', text: this.customNotesBase })
              .onChange((v: string) => { this.customNotesBase = v; })
              .height(44).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
            TextInput({ placeholder: '独立纪要模型 ID', text: this.customNotesModel })
              .onChange((v: string) => { this.customNotesModel = v; })
              .height(44).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
            TextInput({ placeholder: '独立纪要 API Key（可选）', text: this.notesKeyInput })
              .type(InputType.Password)
              .onChange((v: string) => { this.notesKeyInput = v; })
              .height(44).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
          }

          Button(Strings.L('保存自定义配置'))
            .width('100%').height(44).borderRadius(22).backgroundColor(this.p().ground).fontColor(this.p().ink).fontWeight(FontWeight.Bold)
            .onClick(() => {
              const app = AppController.get();
              app.settings.aiCustomBase = this.customBase.trim();
              app.settings.aiCustomHearBase = this.customHearBase.trim();
              app.settings.aiCustomNotesBase = this.customNotesBase.trim();
              app.settings.aiModels.set('custom', this.customTextModel.trim());
              app.settings.aiHearModels.set('custom', this.customHearModel.trim());
              app.settings.aiModels.set(Providers.NOTES_MODEL, this.customNotesModel.trim());
              if (this.notesKeyInput.trim().length > 0) {
                app.ling.saveKey(LingClient.NOTES_KEY, this.notesKeyInput.trim());
                this.notesKeyInput = '';
              }
              app.saveSettings();
              app.ling.keyChanged();
              this.statusBanner = Strings.L('已保存自定义服务配置');
            })
        }
        .width('100%').padding(16).backgroundColor(this.p().card).borderRadius(22).alignItems(HorizontalAlign.Start)
      } else {
        /* Recommended models picker for Ling / OpenRouter / ZenMux */
        Column({ space: 10 }) {
          Text(Strings.L('推荐文本与纪要模型'))
            .fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.p().secondary)
          ForEach(AppController.get().ling.provider.textModels, (m: ModelInfo) => {
            Row() {
              Column({ space: 2 }) {
                Text(m.id).fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.p().ink)
                if (m.note.length > 0) Text(m.note).fontSize(12).fontColor(this.p().secondary)
              }
              .layoutWeight(1).alignItems(HorizontalAlign.Start)
              if (AppController.get().ling.config.textModel === m.id) {
                Text('✓').fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.p().accent)
              }
            }
            .width('100%').padding(10).backgroundColor(AppController.get().ling.config.textModel === m.id ? this.p().accentPale : this.p().ground).borderRadius(12)
            .onClick(() => {
              const app = AppController.get();
              if (app.settings.aiProvider === 'ling') app.settings.model = m.id;
              else app.settings.aiModels.set(app.settings.aiProvider, m.id);
              app.saveSettings();
            })
          }, (m: ModelInfo) => m.id)

          if (AppController.get().ling.provider.hearModels.length > 1) {
            Text(Strings.L('语音听写模型'))
              .fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.p().secondary).padding({ top: 6 })
            ForEach(AppController.get().ling.provider.hearModels, (m: ModelInfo) => {
              Row() {
                Column({ space: 2 }) {
                  Text(m.id).fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.p().ink)
                  if (m.note.length > 0) Text(m.note).fontSize(12).fontColor(this.p().secondary)
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start)
                if (AppController.get().ling.config.hearModel === m.id) {
                  Text('✓').fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.p().accent)
                }
              }
              .width('100%').padding(10).backgroundColor(AppController.get().ling.config.hearModel === m.id ? this.p().accentPale : this.p().ground).borderRadius(12)
              .onClick(() => {
                const app = AppController.get();
                app.settings.aiHearModels.set(app.settings.aiProvider, m.id);
                app.saveSettings();
              })
            }, (m: ModelInfo) => m.id)
          }
        }
        .width('100%').padding(16).backgroundColor(this.p().card).borderRadius(22).alignItems(HorizontalAlign.Start)
      }

      /* 4-Step Live Connection Diagnostic */
      Column({ space: 10 }) {
        Row() {
          Text(Strings.L('连通性诊断'))
            .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.p().ink).layoutWeight(1)
          Button(this.checkingAi ? Strings.L('检查中…') : Strings.L('测试连接'))
            .height(36).borderRadius(18).backgroundColor(this.p().accent).fontColor('#FFFFFF').fontSize(13).fontWeight(FontWeight.Bold)
            .enabled(!this.checkingAi)
            .onClick(async () => {
              this.checkingAi = true;
              try {
                await AppController.get().ling.check();
                this.statusBanner = AppController.get().ling.checkMessage() ?? (AppController.get().ling.aiCheck.passed ? Strings.L('全部检测通过') : '');
              } finally {
                this.checkingAi = false;
              }
            })
        }
        .width('100%')

        ForEach(AppController.get().ling.aiCheck.steps, (st: CheckStep) => {
          Row({ space: 10 }) {
            Text(this.stepStatusGlyph(st))
              .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.stepStatusColor(st)).width(20)
            Text(AICheck.title(st.id, AppController.get().ling.serviceHost))
              .fontSize(14).fontColor(this.p().ink).layoutWeight(1)
            if (st.state.seconds !== null) {
              Text(`${st.state.seconds.toFixed(1)}s`).fontSize(12).fontColor(this.p().tertiary)
            }
          }
          .width('100%')
        }, (st: CheckStep) => `${st.id}_${st.state.kind}_${st.state.seconds ?? -1}`)

        if (this.statusBanner.length > 0) {
          Text(this.statusBanner)
            .fontSize(13).fontColor(AppController.get().ling.aiCheck.passed ? this.p().ok : this.p().link)
            .width('100%')
        }
      }
      .width('100%').padding(16).backgroundColor(this.p().card).borderRadius(22).alignItems(HorizontalAlign.Start)
    }
    .width('100%')
  }

  @Builder
  VocabularyPanel() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        Button('←')
          .width(38).height(38).borderRadius(19).backgroundColor(this.p().card).fontColor(this.p().ink).fontSize(18)
          .onClick(() => { this.activeSubPage = 'root'; })
        Text(`${Strings.L('词表管理')} (${AppController.get().vocabulary.terms.length})`)
          .fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
      }
      .width('100%')

      Column({ space: 10 }) {
        Text(Strings.L('添加单个专业术语或人名'))
          .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
        TextInput({ placeholder: Strings.L('正确拼写（如 HarmonyOS）'), text: this.vocabAddWord })
          .onChange((v: string) => { this.vocabAddWord = v; })
          .height(42).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
        TextInput({ placeholder: Strings.L('容易误听成（可选，如 哈莫尼）'), text: this.vocabAddHeard })
          .onChange((v: string) => { this.vocabAddHeard = v; })
          .height(42).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
        Button(Strings.L('添加进词表'))
          .width('100%').height(42).borderRadius(21).backgroundColor(this.p().ink).fontColor(this.isDark ? '#15171C' : '#FFFFFF').fontSize(14)
          .onClick(() => {
            if (this.vocabAddWord.trim().length > 0) {
              AppController.get().vocabulary.confirm(this.vocabAddHeard.trim(), this.vocabAddWord.trim(), 'user');
              this.vocabAddWord = '';
              this.vocabAddHeard = '';
            }
          })
      }
      .width('100%').padding(16).backgroundColor(this.p().card).borderRadius(22).alignItems(HorizontalAlign.Start)

      Column({ space: 10 }) {
        Text(Strings.L('批量粘贴导入（每行一条：正确词 = 误听1, 误听2）'))
          .fontSize(13).fontColor(this.p().secondary)
        TextArea({ placeholder: 'ArkTS = 阿克提斯, 阿克TS\nObsidian = 奥布西迪安', text: this.vocabImportInput })
          .onChange((v: string) => { this.vocabImportInput = v; })
          .height(96).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
        Button(Strings.L('导入词表'))
          .width('100%').height(42).borderRadius(21).backgroundColor(this.p().accentPale).fontColor(this.p().link).fontWeight(FontWeight.Bold)
          .onClick(() => {
            if (this.vocabImportInput.trim().length > 0) {
              AppController.get().vocabulary.importText(this.vocabImportInput);
              this.vocabImportInput = '';
            }
          })
      }
      .width('100%').padding(16).backgroundColor(this.p().card).borderRadius(22).alignItems(HorizontalAlign.Start)

      Column({ space: 8 }) {
        ForEach(AppController.get().vocabulary.terms, (t: VocabularyTerm) => {
          Row({ space: 10 }) {
            Column({ space: 2 }) {
              Text(t.word).fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
              if (t.heard.length > 0) {
                Text(`误听：${t.heard.join('、')}`).fontSize(12).fontColor(this.p().secondary)
              }
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
            Button(Strings.L('删除'))
              .height(32).borderRadius(16).backgroundColor(this.p().dangerPale).fontColor(this.p().danger).fontSize(12)
              .onClick(() => AppController.get().vocabulary.remove(t.word))
          }
          .width('100%').padding(14).backgroundColor(this.p().card).borderRadius(16)
        }, (t: VocabularyTerm) => `${t.word}_${t.heard.join(',')}`)
      }
      .width('100%')
    }
    .width('100%')
  }

  @Builder
  FolderExportPanel() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        Button('←')
          .width(38).height(38).borderRadius(19).backgroundColor(this.p().card).fontColor(this.p().ink).fontSize(18)
          .onClick(() => { this.activeSubPage = 'root'; this.statusBanner = ''; })
        Text(Strings.L('Obsidian 文件夹联动'))
          .fontSize(22).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
      }
      .width('100%')

      Column({ space: 12 }) {
        Row() {
          Column({ space: 2 }) {
            Text(Strings.L('会议结束后自动导出 Markdown'))
              .fontSize(15).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
            Text(Strings.L('附带 Obsidian YAML Frontmatter 与双向标签 #cicada'))
              .fontSize(12).fontColor(this.p().secondary)
          }
          .layoutWeight(1).alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: AppController.get().settings.exportOn })
            .selectedColor(this.p().accent)
            .onChange((on: boolean) => {
              AppController.get().settings.exportOn = on;
              AppController.get().saveSettings();
            })
        }
        .width('100%')

        if (AppController.get().settings.exportName.length > 0) {
          Text(`当前目录：${AppController.get().settings.exportName} (${AppController.get().settings.exportMode})`)
            .fontSize(13).fontColor(this.p().ok).backgroundColor(this.p().okPale).padding(10).borderRadius(12).width('100%')
        }

        if (AppController.get().folderExport.lastError !== null) {
          Text(AppController.get().folderExport.lastError!)
            .fontSize(13).fontColor(this.p().danger).backgroundColor(this.p().dangerPale).padding(10).borderRadius(12).width('100%')
        }

        Button(Strings.L('授权 Download 联动目录（推荐 · 全机型兼容）'))
          .width('100%').height(46).borderRadius(23).backgroundColor(this.p().accent).fontColor('#FFFFFF').fontWeight(FontWeight.Bold)
          .onClick(async () => {
            const res = await AppController.get().folderExport.authorizeDownloadFolder();
            AppController.get().saveSettings();
            this.statusBanner = res.message;
          })

        Button(Strings.L('选择自定义 Obsidian 文件夹（平板 / 2in1）'))
          .width('100%').height(46).borderRadius(23).backgroundColor(this.p().ground).fontColor(this.p().ink)
          .onClick(async () => {
            const res = await AppController.get().folderExport.pickAuthorizedFolder();
            AppController.get().saveSettings();
            this.statusBanner = res.message;
          })

        if (AppController.get().settings.exportFolder.length > 0) {
          Button(`立即同步全部历史会议（待同步 ${AppController.get().folderExport.unexportedCount()} 场）`)
            .width('100%').height(44).borderRadius(22).backgroundColor(this.p().accentPale).fontColor(this.p().link).fontWeight(FontWeight.Bold)
            .onClick(async () => {
              const n = await AppController.get().folderExport.exportAllSettled();
              this.statusBanner = `已成功导出 ${n} 场会议到授权文件夹`;
            })
        }

        if (this.statusBanner.length > 0) {
          Text(this.statusBanner).fontSize(13).fontColor(this.p().link).width('100%')
        }

        Text(`Obsidian 联动说明：授权 Download/${AppController.get().context.abilityInfo.bundleName} 后，在 Obsidian 中打开该目录作为库（或通过 Syncthing / 华为云盘同步该目录），每场会议和课堂纪要都会自动以 YYYY-MM-DD HHmm 标题.md 写入。`)
          .fontSize(12).lineHeight(19).fontColor(this.p().secondary)
      }
      .width('100%').padding(16).backgroundColor(this.p().card).borderRadius(22).alignItems(HorizontalAlign.Start)
    }
    .width('100%')
  }

  build() {
    Column() {
      Scroll() {
        Column({ space: 16 }) {
          if (this.activeSubPage === 'ai') {
            this.AiServicePanel()
          } else if (this.activeSubPage === 'vocab') {
            this.VocabularyPanel()
          } else if (this.activeSubPage === 'export') {
            this.FolderExportPanel()
          } else {
            Text(Strings.L('设置'))
              .fontSize(30).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
              .width('100%')

            /* Section 1: AI Service */
            Column({ space: 0 }) {
              Row() {
                Column({ space: 3 }) {
                  Text(Strings.L('AI 服务与 API Key')).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.p().ink)
                  Text(`${AppController.get().ling.serviceLabel} · ${AppController.get().ling.hasKey ? Strings.L('已配置 Key') : Strings.L('未配置')}`)
                    .fontSize(13).fontColor(AppController.get().ling.hasKey ? this.p().ok : this.p().link)
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start)
                Text('›').fontSize(20).fontColor(this.p().tertiary)
              }
              .width('100%').padding(16)
              .onClick(() => { this.syncInputsFromSettings(); this.activeSubPage = 'ai'; })
            }
            .width('100%').backgroundColor(this.p().card).borderRadius(22)

            /* Section 2: Recording, Voiceprints & Fixes */
            Column({ space: 0 }) {
              Row() {
                Column({ space: 2 }) {
                  Text(Strings.L('保存原始会议录音')).fontSize(15).fontColor(this.p().ink)
                  Text(Strings.L('流式写入 WAV，90–120 分钟课堂断电不丢音频')).fontSize(12).fontColor(this.p().secondary)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: AppController.get().settings.recordAudio })
                  .selectedColor(this.p().accent)
                  .onChange((on: boolean) => { AppController.get().settings.recordAudio = on; AppController.get().saveSettings(); })
              }.width('100%').padding(16)

              Divider().color(this.p().divider).margin({ left: 16 })

              Row() {
                Column({ space: 2 }) {
                  Text(Strings.L('说话人识别（端侧声纹）')).fontSize(15).fontColor(this.p().ink)
                  Text(AppController.get().voiceprints.available ? Strings.L('WeSpeaker ResNet34-LM 原生 C 引擎就绪') : Strings.L('声纹模型未加载'))
                    .fontSize(12).fontColor(AppController.get().voiceprints.available ? this.p().ok : this.p().secondary)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: AppController.get().settings.speakerVoices })
                  .selectedColor(this.p().accent)
                  .onChange((on: boolean) => { AppController.get().settings.speakerVoices = on; AppController.get().saveSettings(); })
              }.width('100%').padding(16)

              Divider().color(this.p().divider).margin({ left: 16 })

              Row() {
                Column({ space: 2 }) {
                  Text(Strings.L('会中实时术语纠错')).fontSize(15).fontColor(this.p().ink)
                  Text(Strings.L('结合词表自动纠正听错的人名与专业术语')).fontSize(12).fontColor(this.p().secondary)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: AppController.get().settings.fixMisheard })
                  .selectedColor(this.p().accent)
                  .onChange((on: boolean) => { AppController.get().settings.fixMisheard = on; AppController.get().saveSettings(); })
              }.width('100%').padding(16)

              Divider().color(this.p().divider).margin({ left: 16 })

              Row() {
                Column({ space: 2 }) {
                  Text(Strings.L('面对面语音朗读译文')).fontSize(15).fontColor(this.p().ink)
                  Text(Strings.L('按住说话松开后用对方语言播报（自动静音防回声）')).fontSize(12).fontColor(this.p().secondary)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: AppController.get().settings.speakBack })
                  .selectedColor(this.p().accent)
                  .onChange((on: boolean) => { AppController.get().settings.speakBack = on; AppController.get().saveSettings(); })
              }.width('100%').padding(16)

              Divider().color(this.p().divider).margin({ left: 16 })

              Row() {
                Column({ space: 2 }) {
                  Text(Strings.L('专业词表管理')).fontSize(15).fontColor(this.p().ink)
                  Text(`${AppController.get().vocabulary.terms.length} 个词条`).fontSize(12).fontColor(this.p().secondary)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Text('›').fontSize(20).fontColor(this.p().tertiary)
              }.width('100%').padding(16)
              .onClick(() => { this.activeSubPage = 'vocab'; })
            }
            .width('100%').backgroundColor(this.p().card).borderRadius(22)

            /* Section 3: Obsidian Folder Export & Floating Subtitle */
            Column({ space: 0 }) {
              Row() {
                Column({ space: 2 }) {
                  Text(Strings.L('会后存到文件夹（Obsidian 联动）')).fontSize(15).fontColor(this.p().ink)
                  Text(AppController.get().settings.exportOn && AppController.get().settings.exportName.length > 0
                    ? `已开启 · ${AppController.get().settings.exportName}`
                    : Strings.L('未开启'))
                    .fontSize(12).fontColor(AppController.get().settings.exportOn ? this.p().ok : this.p().secondary)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Text('›').fontSize(20).fontColor(this.p().tertiary)
              }.width('100%').padding(16)
              .onClick(() => { this.activeSubPage = 'export'; })

              Divider().color(this.p().divider).margin({ left: 16 })

              Row() {
                Column({ space: 2 }) {
                  Text(Strings.L('开始听时显示悬浮字幕窗')).fontSize(15).fontColor(this.p().ink)
                  Text(Strings.L('支持拖拽与收起，推荐配合鸿蒙分屏/自由多窗使用')).fontSize(12).fontColor(this.p().secondary)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: AppController.get().settings.overlay })
                  .selectedColor(this.p().accent)
                  .onChange((on: boolean) => { AppController.get().settings.overlay = on; AppController.get().saveSettings(); })
              }.width('100%').padding(16)

              Divider().color(this.p().divider).margin({ left: 16 })

              Row() {
                Column({ space: 2 }) {
                  Text(Strings.L('共享屏幕时让对方看到悬浮字幕')).fontSize(15).fontColor(this.p().ink)
                  Text(Strings.L('关闭时启用窗口隐私保护，截屏与投屏自动隐藏')).fontSize(12).fontColor(this.p().secondary)
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: AppController.get().settings.showInCapture })
                  .selectedColor(this.p().accent)
                  .onChange((on: boolean) => { AppController.get().settings.showInCapture = on; AppController.get().saveSettings(); })
              }.width('100%').padding(16)
            }
            .width('100%').backgroundColor(this.p().card).borderRadius(22)

            /* Section 4: UI Language & Onboarding */
            Column({ space: 10 }) {
              Text(Strings.L('界面语言'))
                .fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.p().secondary)
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach([['system', '跟随系统'], ['zh-Hans', '简体中文'], ['en', 'English'], ['ja', '日本語'], ['ko', '한국어']], (item: string[]) => {
                  Text(item[1])
                    .fontSize(13)
                    .fontColor(AppController.get().settings.uiLanguage === item[0] ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().ink)
                    .backgroundColor(AppController.get().settings.uiLanguage === item[0] ? this.p().ink : this.p().ground)
                    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                    .borderRadius(16)
                    .margin({ right: 8, bottom: 6 })
                    .onClick(() => {
                      AppController.get().settings.uiLanguage = item[0];
                      AppController.get().saveSettings();
                    })
                }, (item: string[]) => item[0])
              }

              Button(Strings.L('重看新手引导'))
                .width('100%').height(42).borderRadius(21).backgroundColor(this.p().ground).fontColor(this.p().ink).fontSize(14)
                .onClick(() => this.onReopenOnboarding())
            }
            .width('100%').padding(16).backgroundColor(this.p().card).borderRadius(22).alignItems(HorizontalAlign.Start)

            /* License & Upstream Attribution */
            Column({ space: 4 }) {
              Text(`知了 Cicada-ohos v${AppController.get().version} · HarmonyOS NEXT`)
                .fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.p().secondary)
              Text('基于 wquguru/cicada 移植 · Apache-2.0 开源协议')
                .fontSize(12).fontColor(this.p().tertiary)
              Text('端侧声纹模型：WeSpeaker ResNet34-LM (VoxCeleb, CC BY 4.0)')
                .fontSize(12).fontColor(this.p().tertiary)
            }
            .width('100%').padding({ top: 6, bottom: 20 }).alignItems(HorizontalAlign.Center)
          }
        }
        .width('100%')
        .constraintSize({ maxWidth: 680 })
        .padding({ left: 16, right: 16, top: this.topSafe + 10, bottom: this.bottomSafe + 96 })
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.p().ground)
    .alignItems(HorizontalAlign.Center)
  }
}
