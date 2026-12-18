/*
 * 3-step first-run onboarding matching official Cicada flow:
 * Step 0: Configure AI Service (Ling / OpenRouter / ZenMux / Custom OpenAI) & live verify API key
 * Step 1: Choose Audio Source & request Microphone permission
 * Step 2: Test bundled sample.wav & start using Cicada
 */

import { PrivacyChoice } from './PrivacyChoice';
import { AICheck, CheckStep, StepStateKind } from '../core/AICheck';
import { Provider, Providers } from '../core/Providers';
import { Strings } from '../core/Strings';
import { AppController } from '../platform/AppController';
import { PermissionHelper } from '../platform/PermissionHelper';
import { CicadaTheme, ColorPalette } from './Theme';

@Component
export struct OnboardingView {
  @StorageProp('cicadaRev') rev: number = 0;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('topSafeVp') topSafe: number = 38;
  @StorageProp('bottomSafeVp') bottomSafe: number = 24;

  @State step: number = 0;
  @State providerId: string = 'ling';
  @State apiKeyInput: string = '';
  @State customBaseInput: string = '';
  @State customTextModel: string = '';
  @State customHearModel: string = '';
  @State checking: boolean = false;
  @State statusMsg: string = '';
  @State micGranted: boolean = false;

  onFinish: () => void = () => {};
  onOpenRecord: (id: string) => void = () => {};

  aboutToAppear(): void {
    const app = AppController.get();
    this.providerId = app.settings.aiProvider;
    this.customBaseInput = app.settings.aiCustomBase;
    this.customTextModel = app.settings.aiModels.get('custom') ?? '';
    this.customHearModel = app.settings.aiHearModels.get('custom') ?? '';
    this.micGranted = PermissionHelper.checkGranted('ohos.permission.MICROPHONE');
  }

  private app(): AppController {
    return this.rev >= 0 ? AppController.get() : AppController.get();
  }

  private L(key: string): string {
    return this.rev >= 0 ? Strings.L(key) : Strings.L(key);
  }

  private LF(key: string, ...args: Object[]): string {
    return this.rev >= 0 ? Strings.LF(key, ...args) : Strings.LF(key, ...args);
  }

  private p(): ColorPalette {
    return CicadaTheme.of(this.isDark);
  }

  private stepGlyph(st: CheckStep): string {
    if (st.state.kind === StepStateKind.Ok) return '✓';
    if (st.state.kind === StepStateKind.Running) return '…';
    if (st.state.kind === StepStateKind.Fail) return '✕';
    if (st.state.kind === StepStateKind.Busy) return '!';
    return '○';
  }

  private stepColor(st: CheckStep): string {
    if (st.state.kind === StepStateKind.Ok) return this.p().ok;
    if (st.state.kind === StepStateKind.Fail) return this.p().danger;
    if (st.state.kind === StepStateKind.Busy) return this.p().warn;
    return this.p().tertiary;
  }

  private currentProvider(): Provider {
    return Providers.named(this.providerId);
  }

  private async saveAndCheckKey(): Promise<void> {
    const app = AppController.get();
    app.settings.aiProvider = this.providerId;
    if (this.providerId === 'custom') {
      app.settings.aiCustomBase = this.customBaseInput.trim();
      if (this.customTextModel.trim().length > 0) app.settings.aiModels.set('custom', this.customTextModel.trim());
      if (this.customHearModel.trim().length > 0) app.settings.aiHearModels.set('custom', this.customHearModel.trim());
    }
    app.saveSettings();
    if (this.apiKeyInput.trim().length > 0) {
      const saved = app.ling.saveKey(this.providerId, this.apiKeyInput.trim());
      if (!saved) {
        this.statusMsg = Strings.L('保存失败') + (app.keyStore.lastError.length > 0 ? ` (${app.keyStore.lastError})` : '');
        return;
      }
      this.apiKeyInput = '';
    }
    if (!app.ling.hasKey) {
      this.statusMsg = Strings.L('请先填入 API Key');
      return;
    }
    this.checking = true;
    this.statusMsg = Strings.L('正在检查连接…');
    try {
      await app.ling.check();
      this.statusMsg = app.ling.checkMessage() ?? (app.ling.aiCheck.passed ? Strings.L('连接成功，可以使用') : '');
    } finally {
      this.checking = false;
    }
  }

  build() {
    Column() {
      /* Progress bar */
      Row({ space: 8 }) {
        ForEach([0, 1, 2], (idx: number) => {
          Row()
            .height(4)
            .layoutWeight(1)
            .borderRadius(2)
            .backgroundColor(idx <= this.step ? this.p().accent : this.p().line)
        }, (idx: number) => `ob_step_${idx}`)
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: this.topSafe + 16, bottom: 12 })

      Scroll() {
        Column({ space: 12 }) {
          if (this.step === 0) {
            Row({ space: 12 }) {
              Image($r('app.media.app_icon'))
                .width(48)
                .height(48)
                .borderRadius(12)
              Column({ space: 2 }) {
                Text(this.L('欢迎使用知了 · Cicada'))
                  .fontSize(24)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.p().ink)
                Text(this.L('无需 Key 即可录音和查看示例'))
                  .fontSize(13)
                  .fontColor(this.p().secondary)
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            PrivacyChoice({ enabledAI: this.app().settings.onlineAI })
            /* Provider selector */
            Column({ space: 12 }) {
              Text(this.L('选择 AI 服务'))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.p().secondary)
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(Providers.ALL, (prov: Provider) => {
                  Text(prov.name)
                    .fontSize(14)
                    .fontWeight(this.providerId === prov.id ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor(this.providerId === prov.id ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().ink)
                    .backgroundColor(this.providerId === prov.id ? this.p().ink : this.p().ground)
                    .padding({ left: 14, right: 14, top: 8, bottom: 8 })
                    .borderRadius(20)
                    .margin({ right: 8, bottom: 8 })
                    .onClick(() => {
                      this.providerId = prov.id;
                      this.statusMsg = '';
                    })
                }, (prov: Provider) => prov.id)
              }

              /* Guided signup & API key acquisition steps matching official Android onboarding */
              if (this.providerId === 'ling') {
                Column({ space: 10 }) {
                  Row({ space: 10 }) {
                    Text('1')
                      .width(24).height(24).borderRadius(12).textAlign(TextAlign.Center)
                      .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.p().ink).backgroundColor(this.p().card)
                    Text(this.L('打开 Ling 开放平台'))
                      .fontSize(14).fontColor(this.p().ink).layoutWeight(1)
                    Button(this.L('打开') + ' ↗')
                      .height(34).borderRadius(17).backgroundColor(this.p().accentPale).fontColor(this.p().link)
                      .fontSize(13).fontWeight(FontWeight.Bold)
                      .onClick(() => {
                        const url = this.currentProvider().site;
                        if (url !== null) {
                          this.app().openExternalUrl(url).catch(() => {});
                        }
                      })
                  }
                  .width('100%')

                  Row({ space: 10 }) {
                    Text('2')
                      .width(24).height(24).borderRadius(12).textAlign(TextAlign.Center)
                      .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.p().ink).backgroundColor(this.p().card)
                    Text(this.L('点“创建令牌”，复制 sk- 开头的 Ling key'))
                      .fontSize(14).fontColor(this.p().ink).layoutWeight(1)
                  }
                  .width('100%')

                  Row({ space: 10 }) {
                    Text('3')
                      .width(24).height(24).borderRadius(12).textAlign(TextAlign.Center)
                      .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.p().ink).backgroundColor(this.p().card)
                    Text(this.L('回到这里粘贴'))
                      .fontSize(14).fontColor(this.p().ink).layoutWeight(1)
                  }
                  .width('100%')
                }
                .width('100%')
                .padding(12)
                .backgroundColor(this.p().ground)
                .borderRadius(16)
              } else if (this.currentProvider().site !== null) {
                Row({ space: 10 }) {
                  Column({ space: 2 }) {
                    Text(this.LF('打开 %@', this.currentProvider().name))
                      .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
                    Text(this.L('注册或登录后点“创建令牌”'))
                      .fontSize(12).fontColor(this.p().secondary)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  Button(this.L('打开') + ' ↗')
                    .height(34).borderRadius(17).backgroundColor(this.p().accentPale).fontColor(this.p().link)
                    .fontSize(13).fontWeight(FontWeight.Bold)
                    .onClick(() => {
                      const url = this.currentProvider().site;
                      if (url !== null) {
                        this.app().openExternalUrl(url).catch(() => {});
                      }
                    })
                }
                .width('100%')
                .padding(12)
                .backgroundColor(this.p().ground)
                .borderRadius(16)

                Text(this.L('少了：') + this.L('你自己的声音') + this.L('（只有 Ling 支持）'))
                  .fontSize(12)
                  .fontColor(this.p().secondary)
              }

              if (this.providerId === 'custom') {
                TextInput({ placeholder: 'API Base URL (如 https://api.example.com/v1)', text: this.customBaseInput })
                  .onChange((val: string) => { this.customBaseInput = val; })
                  .height(48)
                  .borderRadius(14)
                  .backgroundColor(this.p().ground)
                  .fontColor(this.p().ink)
                TextInput({ placeholder: '文本模型 ID (如 qwen3.8-flash)', text: this.customTextModel })
                  .onChange((val: string) => { this.customTextModel = val; })
                  .height(48)
                  .borderRadius(14)
                  .backgroundColor(this.p().ground)
                  .fontColor(this.p().ink)
                TextInput({ placeholder: '语音听写模型 ID (如 qwen3.8-omni-flash)', text: this.customHearModel })
                  .onChange((val: string) => { this.customHearModel = val; })
                  .height(48)
                  .borderRadius(14)
                  .backgroundColor(this.p().ground)
                  .fontColor(this.p().ink)
              }

              TextInput({ placeholder: this.L('粘贴 API Key（安全加密存储）'), text: this.apiKeyInput })
                .type(InputType.Password)
                .onChange((val: string) => { this.apiKeyInput = val; })
                .height(48)
                .borderRadius(14)
                .backgroundColor(this.p().ground)
                .fontColor(this.p().ink)

              Button(this.checking ? this.L('正在验证…') : this.L('保存并测试连接'))
                .width('100%')
                .height(48)
                .borderRadius(24)
                .backgroundColor(this.p().ink)
                .fontColor(this.isDark ? '#15171C' : '#FFFFFF')
                .fontWeight(FontWeight.Bold)
                .enabled(!this.checking && this.app().settings.onlineAI)
                .onClick(() => {
                  this.saveAndCheckKey();
                })

              if (this.app().ling.aiCheck.running || this.app().ling.aiCheck.at !== null) {
                Column({ space: 6 }) {
                  ForEach(this.app().ling.aiCheck.steps, (st: CheckStep) => {
                    Row({ space: 8 }) {
                      Text(this.stepGlyph(st))
                        .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.stepColor(st)).width(18)
                      Text(AICheck.title(st.id, this.app().ling.serviceHost))
                        .fontSize(13).fontColor(this.p().ink).layoutWeight(1)
                      if (st.state.seconds !== null) {
                        Text(`${st.state.seconds.toFixed(1)}s`).fontSize(12).fontColor(this.p().tertiary)
                      }
                    }
                    .width('100%')
                  }, (st: CheckStep) => `ob_${st.id}_${st.state.kind}_${st.state.seconds ?? -1}`)
                }
                .width('100%')
                .padding(10)
                .backgroundColor(this.p().ground)
                .borderRadius(14)
              }

              if (this.statusMsg.length > 0) {
                Text(this.statusMsg)
                  .fontSize(13)
                  .fontColor(this.app().ling.aiCheck.passed ? this.p().ok : this.p().link)
              }
            }
            .width('100%')
            .padding(18)
            .backgroundColor(this.p().card)
            .borderRadius(24)
            .alignItems(HorizontalAlign.Start)
          } else if (this.step === 1) {
            Text(this.L('声音来源与权限'))
              .fontSize(28)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.p().ink)
            Text(this.L('现场录音需要麦克风权限。后台录音可能被系统中断。'))
              .fontSize(15)
              .lineHeight(22)
              .fontColor(this.p().secondary)

            Column({ space: 12 }) {
              Row() {
                Column({ space: 4 }) {
                  Text(this.L('麦克风权限'))
                    .fontSize(16)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.p().ink)
                  Text(this.micGranted ? this.L('已授权，可开始课堂录音与面对面翻译') : this.L('用于采集现场发言与课堂录音'))
                    .fontSize(13)
                    .fontColor(this.micGranted ? this.p().ok : this.p().secondary)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Button(this.micGranted ? this.L('已开启') : this.L('去授权'))
                  .height(38)
                  .borderRadius(19)
                  .backgroundColor(this.micGranted ? this.p().okPale : this.p().accentPale)
                  .fontColor(this.micGranted ? this.p().ok : this.p().link)
                  .onClick(async () => {
                    this.micGranted = await PermissionHelper.requestMicrophone(this.app().context);
                  })
              }
              .width('100%')

              Divider().color(this.p().divider)

              Column({ space: 4 }) {
                Text(this.L('关于手机内部声音采集'))
                  .fontSize(15)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.p().ink)
                Text(this.L('知了通过原生 OH_AVScreenCapture 采集播放音频，开始时会弹出系统授权框；通话与版权加密应用可能被系统静音，此时可一键切换为麦克风模式。'))
                  .fontSize(13)
                  .lineHeight(20)
                  .fontColor(this.p().secondary)
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding(18)
            .backgroundColor(this.p().card)
            .borderRadius(24)
          } else {
            Text(this.L('准备就绪'))
              .fontSize(28)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.p().ink)
            Text(this.L('你可以直接试听内置示例音频，或立即进入主界面开始录音、导入音频与配置 Obsidian 自动同步。'))
              .fontSize(15)
              .lineHeight(22)
              .fontColor(this.p().secondary)

            Column({ space: 12 }) {
              Button(this.L('查看离线示例'))
                .width('100%')
                .height(48)
                .borderRadius(24)
                .backgroundColor(this.p().accentPale)
                .fontColor(this.p().link)
                .fontWeight(FontWeight.Bold)
                .onClick(() => {
                  const app = this.app();
                  app.settings.onboarded = true;
                  app.saveSettings();
                  this.onFinish();
                  app.playBundledSample().then((sid: string | null) => {
                    if (sid !== null) this.onOpenRecord(sid);
                  }).catch(() => {});
                })

              Text(this.L('离线示例含录音、预制双语字幕和纪要，无需 Key。'))
                .fontSize(13)
                .lineHeight(20)
                .fontColor(this.p().secondary)
            }
            .width('100%')
            .padding(18)
            .backgroundColor(this.p().card)
            .borderRadius(24)
          }
        }
        .width('100%')
        .constraintSize({ maxWidth: 600 })
        .padding({ left: 20, right: 20, top: 8, bottom: 32 })
        .alignItems(HorizontalAlign.Start)
      }
      .align(Alignment.Top)
      .layoutWeight(1)
      .width('100%')

      /* Footer nav */
      Row({ space: 12 }) {
        if (this.step > 0) {
          Button(this.L('上一步'))
            .height(50)
            .layoutWeight(1)
            .borderRadius(25)
            .backgroundColor(this.p().card)
            .fontColor(this.p().ink)
            .onClick(() => { this.step--; })
        } else {
          Button(this.L('稍后配置'))
            .height(50)
            .layoutWeight(1)
            .borderRadius(25)
            .backgroundColor(this.p().card)
            .fontColor(this.p().secondary)
            .onClick(() => {
              const app = this.app();
              app.settings.onboarded = true;
              app.saveSettings();
              this.onFinish();
            })
        }

        Button(this.step < 2 ? this.L('下一步') : this.L('开始使用'))
          .height(50)
          .layoutWeight(1.5)
          .borderRadius(25)
          .backgroundColor(this.p().accent)
          .fontColor('#FFFFFF')
          .fontWeight(FontWeight.Bold)
          .onClick(() => {
            if (this.step < 2) {
              this.step++;
            } else {
              const app = this.app();
              app.settings.onboarded = true;
              app.saveSettings();
              this.onFinish();
            }
          })
      }
      .width('100%')
      .constraintSize({ maxWidth: 600 })
      .padding({ left: 20, right: 20, top: 12, bottom: this.bottomSafe + 16 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.p().ground)
    .alignItems(HorizontalAlign.Center)
  }
}
