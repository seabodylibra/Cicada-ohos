/*
 * 3-step first-run onboarding matching official Cicada flow:
 * Step 0: Configure AI Service (Ling / OpenRouter / ZenMux / Custom OpenAI) & live verify API key
 * Step 1: Choose Audio Source & request Microphone permission
 * Step 2: Test bundled sample.wav & start using Cicada
 */

import { StepStateKind } from '../core/AICheck';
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

  aboutToAppear(): void {
    const app = AppController.get();
    this.providerId = app.settings.aiProvider;
    this.customBaseInput = app.settings.aiCustomBase;
    this.customTextModel = app.settings.aiModels.get('custom') ?? '';
    this.customHearModel = app.settings.aiHearModels.get('custom') ?? '';
    this.micGranted = PermissionHelper.checkGranted('ohos.permission.MICROPHONE');
  }

  private p(): ColorPalette {
    return CicadaTheme.of(this.isDark);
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
      app.ling.saveKey(this.providerId, this.apiKeyInput.trim());
      this.apiKeyInput = '';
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
        Column({ space: 18 }) {
          if (this.step === 0) {
            Text(Strings.L('欢迎使用知了 · Cicada'))
              .fontSize(28)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.p().ink)
            Text(Strings.L('原生鸿蒙实时双语字幕、同声传译与 AI 会议纪要客户端。先选择并配置你的 AI 服务，API Key 将仅存于鸿蒙系统硬件安全存储（AssetStoreKit）。'))
              .fontSize(15)
              .lineHeight(22)
              .fontColor(this.p().secondary)

            /* Provider selector */
            Column({ space: 10 }) {
              Text(Strings.L('选择 AI 服务'))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.p().secondary)
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(Providers.ALL, (prov: Provider) => {
                  Text(prov.name)
                    .fontSize(14)
                    .fontWeight(this.providerId === prov.id ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor(this.providerId === prov.id ? '#FFFFFF' : this.p().ink)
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

              TextInput({ placeholder: Strings.L('粘贴 API Key（安全加密存储）'), text: this.apiKeyInput })
                .type(InputType.Password)
                .onChange((val: string) => { this.apiKeyInput = val; })
                .height(48)
                .borderRadius(14)
                .backgroundColor(this.p().ground)
                .fontColor(this.p().ink)

              Button(this.checking ? Strings.L('正在验证…') : Strings.L('保存并测试连接'))
                .width('100%')
                .height(48)
                .borderRadius(24)
                .backgroundColor(this.p().ink)
                .fontColor(this.isDark ? '#15171C' : '#FFFFFF')
                .fontWeight(FontWeight.Bold)
                .enabled(!this.checking)
                .onClick(() => {
                  this.saveAndCheckKey();
                })

              if (this.statusMsg.length > 0) {
                Text(this.statusMsg)
                  .fontSize(13)
                  .fontColor(AppController.get().ling.aiCheck.passed ? this.p().ok : this.p().link)
              }
            }
            .width('100%')
            .padding(18)
            .backgroundColor(this.p().card)
            .borderRadius(24)
            .alignItems(HorizontalAlign.Start)
          } else if (this.step === 1) {
            Text(Strings.L('声音来源与权限'))
              .fontSize(28)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.p().ink)
            Text(Strings.L('课堂连续录音、面对面双语同传需要麦克风权限，支持锁屏与后台 90–120 分钟连续录音。'))
              .fontSize(15)
              .lineHeight(22)
              .fontColor(this.p().secondary)

            Column({ space: 12 }) {
              Row() {
                Column({ space: 4 }) {
                  Text(Strings.L('麦克风权限'))
                    .fontSize(16)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.p().ink)
                  Text(this.micGranted ? Strings.L('已授权，可开始课堂录音与面对面翻译') : Strings.L('用于采集现场发言与课堂录音'))
                    .fontSize(13)
                    .fontColor(this.micGranted ? this.p().ok : this.p().secondary)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Button(this.micGranted ? Strings.L('已开启') : Strings.L('去授权'))
                  .height(38)
                  .borderRadius(19)
                  .backgroundColor(this.micGranted ? this.p().okPale : this.p().accentPale)
                  .fontColor(this.micGranted ? this.p().ok : this.p().link)
                  .onClick(async () => {
                    this.micGranted = await PermissionHelper.requestMicrophone(AppController.get().context);
                  })
              }
              .width('100%')

              Divider().color(this.p().divider)

              Column({ space: 4 }) {
                Text(Strings.L('关于手机内部声音采集'))
                  .fontSize(15)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.p().ink)
                Text(Strings.L('知了通过原生 OH_AVScreenCapture 采集播放音频，开始时会弹出系统授权框；通话与版权加密应用可能被系统静音，此时可一键切换为麦克风模式。'))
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
            Text(Strings.L('准备就绪'))
              .fontSize(28)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.p().ink)
            Text(Strings.L('你可以直接试听内置示例音频，或立即进入主界面开始录音、导入音频与配置 Obsidian 自动同步。'))
              .fontSize(15)
              .lineHeight(22)
              .fontColor(this.p().secondary)

            Column({ space: 12 }) {
              Button(Strings.L('试听 / 转写内置示例会议'))
                .width('100%')
                .height(48)
                .borderRadius(24)
                .backgroundColor(this.p().accentPale)
                .fontColor(this.p().link)
                .fontWeight(FontWeight.Bold)
                .onClick(() => {
                  const app = AppController.get();
                  app.settings.onboarded = true;
                  app.saveSettings();
                  this.onFinish();
                  app.playBundledSample().catch(() => {});
                })

              Text(Strings.L('提示：若暂未填写 API Key，点击示例将直接播放内置演示音频；配置 Key 后将完整演示实时字幕与 AI 纪要生成。'))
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
      .layoutWeight(1)
      .width('100%')

      /* Footer nav */
      Row({ space: 12 }) {
        if (this.step > 0) {
          Button(Strings.L('上一步'))
            .height(50)
            .layoutWeight(1)
            .borderRadius(25)
            .backgroundColor(this.p().card)
            .fontColor(this.p().ink)
            .onClick(() => { this.step--; })
        } else {
          Button(Strings.L('稍后配置'))
            .height(50)
            .layoutWeight(1)
            .borderRadius(25)
            .backgroundColor(this.p().card)
            .fontColor(this.p().secondary)
            .onClick(() => {
              const app = AppController.get();
              app.settings.onboarded = true;
              app.saveSettings();
              this.onFinish();
            })
        }

        Button(this.step < 2 ? Strings.L('下一步') : Strings.L('开始使用'))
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
              const app = AppController.get();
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
