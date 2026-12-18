import { Strings } from '../core/Strings';
import { AppController } from '../platform/AppController';
import { CicadaTheme } from './Theme';

@Component
export struct PrivacyChoice {
  @StorageProp('isDarkMode') dark: boolean = false;
  @Prop enabledAI: boolean = false;

  build() {
    Column({ space: 8 }) {
      Row({ space: 12 }) {
        Text(Strings.L('允许联网 AI'))
          .layoutWeight(1).fontSize(16).fontWeight(FontWeight.Bold).fontColor(CicadaTheme.of(this.dark).ink)
        Toggle({ type: ToggleType.Switch, isOn: this.enabledAI })
          .selectedColor(CicadaTheme.of(this.dark).accent)
          .onChange((on: boolean) => {
            const app = AppController.get();
            app.settings.onlineAI = on;
            app.saveSettings();
          })
      }
      Text(Strings.L('开启后，录音片段、导入音频和文字会发给所选服务商，翻译可能使用 Google。自备 Key，可能收费。'))
        .fontSize(14).fontColor(CicadaTheme.of(this.dark).ink).width('100%')
      Text(Strings.L('声纹在本机处理。请先征得参与者同意。关闭后停止新请求，可在记录的「导出 / 更多」中删除本机数据。'))
        .fontSize(13).fontColor(CicadaTheme.of(this.dark).secondary).width('100%')
    }
    .width('100%').padding(16).backgroundColor(CicadaTheme.of(this.dark).card).borderRadius(20)
  }
}
