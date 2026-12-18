/*
 * Active Live Listening & Face-to-Face Interpreting Workspace:
 * - Adaptive 1-column (phone) and 2-column side-by-side (tablet / landscape / 2-in-1) layout
 * - Live bilingual bubbles with speaker badges & dotted-fix revert chips
 * - Live incremental AI notes + pending terminology confirmation card + undo toast
 * - Network offline queue banner, silence auto-end countdown banner, floating subtitle toggle
 * - Tactile Hold-to-Speak ("按住说话") interpreting button & 180-degree Face-to-Face split mode
 */

import { Correction } from '../core/Correction';
import { LineFix, TranscriptLine } from '../core/Models';
import { NotesState } from '../core/NotesEngine';
import { SpeakerLabels } from '../core/Speakers';
import { Strings } from '../core/Strings';
import { Languages } from '../core/Support';
import { AppController } from '../platform/AppController';
import { NotesContentView } from './NotesContentView';
import { CicadaTheme, ColorPalette } from './Theme';

@Component
export struct LiveListeningView {
  @StorageProp('cicadaRev') rev: number = 0;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('topSafeVp') topSafe: number = 38;
  @StorageProp('bottomSafeVp') bottomSafe: number = 24;
  @StorageProp('windowWidthVp') windowWidth: number = 390;

  @State activeSubTab: number = 1; // 0 = 实时纪要, 1 = 双语字幕
  @State faceSplitMode: boolean = false;

  onBack: () => void = () => {};
  onEnded: (sessionId: string | null) => void = () => {};

  aboutToAppear(): void {
    const app = AppController.get();
    this.activeSubTab = app.listen.sourceKind === 'mic' ? 1 : 0;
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

  private currentLines(): TranscriptLine[] {
    const _r = this.rev;
    const app = AppController.get();
    const id = app.listen.sessionId;
    if (id === null) return [];
    const s = app.store.get(id);
    if (s === null) return [];
    return s.lines.slice(Math.max(0, s.lines.length - 40));
  }

  private latestBySpeaker(speaker: string): TranscriptLine | null {
    const lines = this.currentLines();
    for (let i = lines.length - 1; i >= 0; i--) {
      if (lines[i].speaker === speaker) return lines[i];
    }
    return null;
  }

  private speakerLabelFor(l: TranscriptLine): string {
    const app = AppController.get();
    const id = app.listen.sessionId;
    const s = id !== null ? app.store.get(id) : null;
    if (s === null) return l.speaker === 'me' ? Strings.L('你') : Strings.L('对方');
    const numbers = SpeakerLabels.numbers(s.lines);
    const names = SpeakerLabels.names(s);
    return SpeakerLabels.speakerName(l, numbers, names);
  }

  private speakerNumFor(l: TranscriptLine): number | null {
    const app = AppController.get();
    const id = app.listen.sessionId;
    const s = id !== null ? app.store.get(id) : null;
    if (s === null) return null;
    return SpeakerLabels.numbers(s.lines).get(l.id) ?? null;
  }

  @Builder
  SubtitlesStream() {
    Scroll() {
      Column({ space: 10 }) {
        if (this.currentLines().length === 0) {
          Column({ space: 8 }) {
            Text(this.L('正在聆听…'))
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.p().ink)
            Text(this.app().listen.sourceKind === 'playback'
              ? this.L('请开始播放课程、会议或视频声音')
              : this.L('发言将自动分段识别并显示双语字幕'))
              .fontSize(14)
              .fontColor(this.p().secondary)
          }
          .width('100%')
          .padding({ top: 48, bottom: 48 })
          .alignItems(HorizontalAlign.Center)
        } else {
          ForEach(this.currentLines(), (l: TranscriptLine) => {
            Column({ space: 6 }) {
              Row({ space: 8 }) {
                Text(this.speakerLabelFor(l))
                  .fontSize(12)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(l.speaker === 'me' ? this.p().link : CicadaTheme.speakerColor(this.speakerNumFor(l), this.isDark).fg)
                  .backgroundColor(l.speaker === 'me' ? this.p().accentPale : CicadaTheme.speakerColor(this.speakerNumFor(l), this.isDark).bg)
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .borderRadius(8)
                Text(Languages.clock(l.t))
                  .fontSize(11)
                  .fontColor(this.p().tertiary)
              }
              .width('100%')

              Text(l.shown)
                .fontSize(15)
                .lineHeight(22)
                .fontColor(this.p().body)
                .width('100%')

              if (l.dst !== null && l.dst.length > 0 && l.dst !== l.shown) {
                Text(l.dst)
                  .fontSize(17)
                  .lineHeight(25)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.p().ink)
                  .width('100%')
              }

              /* Applied automatic fix chips with one-tap revert */
              if (l.fixes !== null && l.fixes.some((f: LineFix) => f.applied)) {
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(l.fixes.filter((f: LineFix) => f.applied), (fix: LineFix) => {
                    Text(`已改 ${Correction.label(fix).first} → ${Correction.label(fix).second} · 撤回`)
                      .fontSize(11)
                      .fontColor(this.p().link)
                      .backgroundColor(this.p().accentPale)
                      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                      .borderRadius(8)
                      .margin({ right: 6, top: 4 })
                      .onClick(() => {
                        const sid = this.app().listen.sessionId;
                        if (sid !== null) {
                          this.app().fixes.revert(fix, l.id, sid);
                        }
                      })
                  }, (fix: LineFix) => `${l.id}_${fix.from}_${fix.to}`)
                }
              }
            }
            .width('100%')
            .padding(14)
            .backgroundColor(this.p().card)
            .borderRadius(18)
            .alignItems(HorizontalAlign.Start)
          }, (l: TranscriptLine) => `${l.id}_${l.shown}_${l.dst ?? ''}_${l.voice ?? -1}`)
        }
      }
      .width('100%')
      .padding({ bottom: 20 })
    }
    .align(Alignment.Top)
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  FaceToFaceSplitBody() {
    Column({ space: 10 }) {
      /* Top card rotated 180 degrees for the person across the table */
      Column({ space: 8 }) {
        Text(Languages.targetDisplayName(this.app().listen.theirLanguage))
          .fontSize(13)
          .fontColor(this.p().secondary)
        Text(this.latestBySpeaker('me')?.dst ?? this.L('对方看到的翻译会显示在这里'))
          .fontSize(26)
          .lineHeight(36)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.p().ink)
      }
      .width('100%')
      .layoutWeight(1.1)
      .padding(20)
      .backgroundColor(this.p().card)
      .borderRadius(24)
      .alignItems(HorizontalAlign.Start)
      .justifyContent(FlexAlign.Center)
      .rotate({ angle: 180 })

      /* Middle status bar */
      Row() {
        Text(this.app().listen.holding
          ? this.L('正在听你说…')
          : (this.app().listen.saying ? this.L('正在翻译并朗读…') : this.L('正在听对方说话')))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.p().secondary)
          .layoutWeight(1)
        Button(this.L('退出面对面'))
          .height(34)
          .borderRadius(17)
          .backgroundColor(this.p().card)
          .fontColor(this.p().ink)
          .fontSize(13)
          .onClick(() => { this.faceSplitMode = false; })
      }
      .width('100%')
      .padding({ left: 4, right: 4 })

      /* Bottom card for local user */
      Column({ space: 8 }) {
        Text(Languages.targetDisplayName(this.app().settings.targetCode))
          .fontSize(13)
          .fontColor(this.p().secondary)
        Text(this.latestBySpeaker('them')?.dst ?? this.latestBySpeaker('them')?.shown ?? this.L('对方说的话会翻译并显示在这里'))
          .fontSize(22)
          .lineHeight(32)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.p().ink)
      }
      .width('100%')
      .layoutWeight(0.9)
      .padding(20)
      .backgroundColor(this.p().card)
      .borderRadius(24)
      .alignItems(HorizontalAlign.Start)
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: 16, right: 16 })
  }

  build() {
    Column() {
      /* Top Bar */
      Row({ space: 6 }) {
        Button('←')
          .width(36)
          .height(36)
          .borderRadius(18)
          .backgroundColor(this.p().card)
          .fontColor(this.p().ink)
          .fontSize(16)
          .onClick(() => this.onBack())

        Row({ space: 6 }) {
          Row().width(8).height(8).borderRadius(4).backgroundColor(this.p().accent)
          Text(`${this.L('正在听')} · ${Languages.clock(this.app().listen.heardSeconds)}`)
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.p().ink)
            .maxLines(1)
        }
        .padding({ left: 10, right: 10, top: 7, bottom: 7 })
        .backgroundColor(this.p().card)
        .borderRadius(18)

        Blank()

        if (this.app().listen.canSay) {
          Button(this.faceSplitMode ? this.L('列表') : this.L('对屏'))
            .height(34)
            .padding({ left: 10, right: 10 })
            .borderRadius(17)
            .backgroundColor(this.faceSplitMode ? this.p().accentPale : this.p().card)
            .fontColor(this.faceSplitMode ? this.p().link : this.p().ink)
            .fontSize(12)
            .onClick(() => { this.faceSplitMode = !this.faceSplitMode; })
        }

        Button(this.app().floatingWindow.visible ? this.L('收悬浮') : this.L('悬浮窗'))
          .height(34)
          .padding({ left: 10, right: 10 })
          .borderRadius(17)
          .backgroundColor(this.app().floatingWindow.visible ? this.p().accentPale : this.p().card)
          .fontColor(this.app().floatingWindow.visible ? this.p().link : this.p().ink)
          .fontSize(12)
          .onClick(() => {
            this.app().toggleFloatingWindow().catch(() => {});
          })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: this.topSafe + 8, bottom: 8 })
      .alignItems(VerticalAlign.Center)

      /* Audio level meter */
      Progress({
        value: Math.min(100, Math.round(Math.sqrt(Math.max(0, this.app().listen.level)) * 180)),
        total: 100,
        type: ProgressType.Linear
      })
        .color(this.p().accent)
        .backgroundColor(this.p().divider)
        .height(4)
        .width('100%')

      /* Status Banners (Offline recovery, Mic silenced, Problem, Silence Countdown) */
      Column({ space: 8 }) {
        if (this.app().listen.gapSummary.length > 0) {
          Text(this.L('未转写段数及时间范围') + ' ' + this.app().listen.gapSummary)
            .fontSize(13).fontColor(this.p().warn).width('100%')
        }
        if (!this.app().listen.localOnly && (!this.app().networkOnline || this.app().listen.offlinePendingCount > 0)) {
          Text(this.L('待重试段数（停止后不再重试）') + ' ' + this.app().listen.offlinePendingCount)
            .fontSize(13)
            .fontColor(this.p().warn)
            .backgroundColor(this.p().warnPale)
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .borderRadius(12)
            .width('100%')
        }

        if (this.app().listen.listening && !this.app().importStatus.active && !this.app().keepAlive.isActive) {
          Text(this.L('后台录音不可用，请保持应用在前台'))
            .fontSize(13)
            .fontColor(this.p().warn)
            .backgroundColor(this.p().warnPale)
            .padding(10)
            .borderRadius(12)
            .width('100%')
        }

        if (this.app().micSilenced) {
          Text(this.L('麦克风当前被通话或其他应用占用，空闲后将自动恢复采集'))
            .fontSize(13)
            .fontColor(this.p().warn)
            .backgroundColor(this.p().warnPale)
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .borderRadius(12)
            .width('100%')
        }

        if (this.app().listen.problem !== null) {
          Text(this.app().listen.problem!)
            .fontSize(13)
            .fontColor(this.p().danger)
            .backgroundColor(this.p().dangerPale)
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .borderRadius(12)
            .width('100%')
        }

        if (this.app().endWatch !== null && this.app().endWatch!.pending !== null) {
          Row({ space: 8 }) {
            Text(`长时间静音，${Math.max(0, Math.ceil(this.app().endWatch!.pending!.deadline - Date.now() / 1000))} 秒后自动结束`)
              .fontSize(13)
              .fontColor(this.p().link)
              .layoutWeight(1)
            Button(this.L('继续记录'))
              .height(32)
              .borderRadius(16)
              .backgroundColor(this.p().card)
              .fontColor(this.p().ink)
              .fontSize(12)
              .onClick(() => this.app().keepListeningOnCountdown())
          }
          .width('100%')
          .padding(10)
          .backgroundColor(this.p().accentPale)
          .borderRadius(14)
        }

        /* Live Pending Fix Confirmation Card */
        if (this.app().listen.sessionId !== null && this.app().fixes.asking(this.app().listen.sessionId!) !== null) {
          Row({ space: 8 }) {
            Column({ space: 2 }) {
              Text(this.L('这样改对吗？'))
                .fontSize(12)
                .fontColor(this.p().secondary)
              Text(`${Correction.label(this.app().fixes.asking(this.app().listen.sessionId!)!.fix).first} → ${Correction.label(this.app().fixes.asking(this.app().listen.sessionId!)!.fix).second}`)
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.p().ink)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Button(this.L('对'))
              .height(32).borderRadius(16).backgroundColor(this.p().ink).fontColor(this.isDark ? '#15171C' : '#FFFFFF').fontSize(12)
              .onClick(() => {
                const sid = this.app().listen.sessionId!;
                const ask = this.app().fixes.asking(sid);
                if (ask !== null) this.app().fixes.answer(ask.fix, true, sid);
              })
            Button(this.L('不对'))
              .height(32).borderRadius(16).backgroundColor(this.p().ground).fontColor(this.p().ink).fontSize(12)
              .onClick(() => {
                const sid = this.app().listen.sessionId!;
                const ask = this.app().fixes.asking(sid);
                if (ask !== null) this.app().fixes.answer(ask.fix, false, sid);
              })
          }
          .width('100%')
          .padding(12)
          .backgroundColor(this.p().card)
          .borderRadius(16)
          .border({ width: 1, color: this.p().accentPale })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8 })

      /* Main Content */
      if (this.app().listen.localOnly) {
        Column({ space: 12 }) {
          Text(this.L('仅录音到本机')).fontSize(24).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
          Text(this.L('请手动停止录音。稍后可从记录中重新转写。')).fontSize(14).fontColor(this.p().secondary)
        }
        .layoutWeight(1).width('100%').justifyContent(FlexAlign.Center).padding(20)
      } else if (this.faceSplitMode && this.app().listen.canSay) {
        this.FaceToFaceSplitBody()
      } else if (CicadaTheme.isWide(this.windowWidth)) {
        /* Tablet / Landscape / 2-in-1 2-column live dashboard */
        Row({ space: 14 }) {
          Column({ space: 8 }) {
            Text(this.L('双语字幕'))
              .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.p().secondary)
            this.SubtitlesStream()
          }
          .layoutWeight(1)
          .height('100%')
          .alignItems(HorizontalAlign.Start)

          Column({ space: 8 }) {
            Text(this.L('实时纪要'))
              .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.p().secondary)
            Scroll() {
              NotesContentView({
                notes: this.app().notes.notes,
                isLive: true,
                isUpdating: this.app().notes.status === NotesState.Updating
              })
                .padding(16)
                .backgroundColor(this.p().card)
                .borderRadius(22)
            }
            .align(Alignment.Top)
            .width('100%')
            .layoutWeight(1)
          }
          .layoutWeight(1)
          .height('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 8 })
      } else {
        /* Phone single-column segmented view */
        Row({ space: 6 }) {
          Button(this.L('实时纪要'))
            .layoutWeight(1).height(38).borderRadius(19).fontSize(14)
            .fontWeight(this.activeSubTab === 0 ? FontWeight.Bold : FontWeight.Normal)
            .backgroundColor(this.activeSubTab === 0 ? this.p().ink : this.p().card)
            .fontColor(this.activeSubTab === 0 ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().secondary)
            .onClick(() => { this.activeSubTab = 0; })
          Button(this.L('字幕'))
            .layoutWeight(1).height(38).borderRadius(19).fontSize(14)
            .fontWeight(this.activeSubTab === 1 ? FontWeight.Bold : FontWeight.Normal)
            .backgroundColor(this.activeSubTab === 1 ? this.p().ink : this.p().card)
            .fontColor(this.activeSubTab === 1 ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().secondary)
            .onClick(() => { this.activeSubTab = 1; })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 8 })

        if (this.activeSubTab === 0) {
          Scroll() {
            NotesContentView({
              notes: this.app().notes.notes,
              isLive: true,
              isUpdating: this.app().notes.status === NotesState.Updating
            })
              .padding(18)
              .backgroundColor(this.p().card)
              .borderRadius(24)
          }
          .align(Alignment.Top)
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 16, right: 16 })
        } else {
          Column() {
            this.SubtitlesStream()
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 16, right: 16 })
        }
      }

      /* Fix Undo Toast */
      if (this.app().fixes.toastNow() !== null) {
        Row({ space: 10 }) {
          Text(this.app().fixes.toastNow()!.text)
            .fontSize(13)
            .fontColor('#FFFFFF')
            .layoutWeight(1)
          if (this.app().fixes.canUndo) {
            Text(this.L('撤销'))
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFB59B')
              .onClick(() => this.app().fixes.undo())
          }
        }
        .width('92%')
        .padding({ left: 14, right: 14, top: 10, bottom: 10 })
        .backgroundColor('#15171C')
        .borderRadius(14)
        .margin({ bottom: 6 })
      }

      /* Bottom Bar: Stop + Hold-to-Speak Interpreting */
      Column({ space: 6 }) {
        if (this.app().listen.sayProblem !== null) {
          Text(this.app().listen.sayProblem!)
            .fontSize(12)
            .fontColor(this.p().link)
        } else if (this.app().listen.canSay && this.app().settings.speakBack) {
          Text(`按住说话，松开后用 ${Languages.targetDisplayName(this.app().listen.theirLanguage)} 读给对方`)
            .fontSize(12)
            .fontColor(this.p().secondary)
        }

        Row({ space: 12 }) {
          Button(this.L('结束'))
            .height(56)
            .layoutWeight(1)
            .borderRadius(28)
            .backgroundColor(this.p().card)
            .fontColor(this.p().danger)
            .fontWeight(FontWeight.Bold)
            .fontSize(16)
            .onClick(async () => {
              const sid = await this.app().stopListening();
              this.onEnded(sid);
            })

          if (this.app().listen.canSay && this.app().settings.speakBack) {
            Button(this.app().listen.holding
              ? this.L('松开发送翻译…')
              : (this.app().listen.saying ? this.L('正在翻译并朗读…') : this.L('按住说话')))
              .height(56)
              .layoutWeight(2.2)
              .borderRadius(28)
              .backgroundColor(this.app().listen.holding || this.app().listen.saying ? this.p().accent : this.p().ink)
              .fontColor((this.app().listen.holding || this.app().listen.saying) ? '#FFFFFF' : (this.isDark ? '#15171C' : '#FFFFFF'))
              .fontWeight(FontWeight.Bold)
              .fontSize(16)
              .onTouch((ev: TouchEvent) => {
                if (ev.type === TouchType.Down) {
                  this.app().listen.hold();
                } else if (ev.type === TouchType.Up || ev.type === TouchType.Cancel) {
                  this.app().listen.release();
                }
              })
          }
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: this.bottomSafe + 14 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.p().ground)
  }
}
