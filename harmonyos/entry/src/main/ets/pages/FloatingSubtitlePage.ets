/*
 * Floating Subtitle SubWindow UI:
 * - Draggable dark scrim overlay showing live bilingual subtitles & elapsed recording clock
 * - Collapsible between compact live pill and 2-line bilingual subtitle bar
 * - Displays "对方可见" amber badge when screen-share privacy protection is disabled
 */

import { display } from '@kit.ArkUI';
import { TranscriptLine } from '../core/Models';
import { Strings } from '../core/Strings';
import { Languages } from '../core/Support';
import { AppController } from '../platform/AppController';

@Entry
@Component
struct FloatingSubtitlePage {
  @StorageProp('cicadaRev') rev: number = 0;
  @State collapsed: boolean = false;
  private lastDragX: number = 0;
  private lastDragY: number = 0;

  private latestLine(): TranscriptLine | null {
    if (!AppController.hasInstance()) return null;
    const app = this.app();
    const id = app.listen.sessionId;
    if (id === null) return null;
    const s = app.store.get(id);
    if (s === null || s.lines.length === 0) return null;
    return s.lines[s.lines.length - 1];
  }

  private elapsedText(): string {
    if (!AppController.hasInstance()) return '00:00';
    return Languages.clock(this.app().listen.heardSeconds);
  }

  private showInCapture(): boolean {
    if (!AppController.hasInstance()) return false;
    return this.app().settings.showInCapture;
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

  build() {
    Column({ space: 6 }) {
      /* Drag bar + live indicator + controls */
      Row({ space: 8 }) {
        Row().width(8).height(8).borderRadius(4).backgroundColor('#E8552B')
        Text(`${this.L('正在听')} · ${this.elapsedText()}`)
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')

        if (this.showInCapture()) {
          Text(this.L('对方可见'))
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFF4D6')
            .backgroundColor('#8A5900')
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(6)
        }

        Blank()

        Text(this.collapsed ? '展开' : '收起')
          .fontSize(12)
          .fontColor('#D7D9DE')
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
          .onClick(() => {
            this.collapsed = !this.collapsed;
            if (AppController.hasInstance()) {
              this.app().floatingWindow.toggleCollapse().catch(() => {});
            }
          })

        Text('✕')
          .fontSize(13)
          .fontColor('#D7D9DE')
          .padding({ left: 6, right: 4, top: 2, bottom: 2 })
          .onClick(() => {
            if (AppController.hasInstance()) {
              AppController.get().floatingWindow.hide().then(() => {
                AppController.get().notifyUi();
              }).catch(() => {});
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (!this.collapsed) {
        if (this.latestLine() !== null) {
          Text(this.latestLine()!.shown)
            .fontSize(13)
            .fontColor('#D7D9DE')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')

          if (this.latestLine()!.dst !== null && this.latestLine()!.dst !== this.latestLine()!.shown) {
            Text(this.latestLine()!.dst!)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
        } else {
          Text(this.L('正在等待语音输入…'))
            .fontSize(14)
            .fontColor('#9AA0AD')
            .width('100%')
        }
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .backgroundColor('#EB15171C')
    .borderRadius(20)
    .border({ width: 1, color: '#33FFFFFF' })
    .gesture(
      PanGesture()
        .onActionStart((ev: GestureEvent) => {
          this.lastDragX = ev.offsetX;
          this.lastDragY = ev.offsetY;
        })
        .onActionUpdate((ev: GestureEvent) => {
          let density = 3.0;
          try {
            const dp = display.getDefaultDisplaySync().densityPixels;
            if (dp > 0) density = dp;
          } catch (_e) {}
          const dx = (ev.offsetX - this.lastDragX) * density;
          const dy = (ev.offsetY - this.lastDragY) * density;
          this.lastDragX = ev.offsetX;
          this.lastDragY = ev.offsetY;
          if (AppController.hasInstance()) {
            AppController.get().floatingWindow.moveBy(dx, dy).catch(() => {});
          }
        })
    )
  }
}
