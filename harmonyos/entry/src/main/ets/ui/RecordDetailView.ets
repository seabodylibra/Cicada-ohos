/*
 * Meeting Record Detail View:
 * - White sheet layout (matching upstream RecordActivity) with automatic dark mode
 * - Audio playback bar (Play/Pause, Seek Slider, 1x/1.5x/2x speed) synced to transcript timestamps
 * - Re-transcribe saved audio & Regenerate AI notes
 * - Speaker chips with tap-to-rename (updates transcript & notes)
 * - In-session search (with misheard term expansion), tap-to-edit line correction & vocabulary learning
 * - Export sheet: Markdown (.md), SRT (.srt), Word (.docx), Obsidian folder sync, Copy Markdown
 */

import { Session } from '../core/Models';
import { SessionStore } from '../core/SessionStore';
import { SpeakerLabels } from '../core/Speakers';
import { Strings } from '../core/Strings';
import { Languages } from '../core/Support';
import { TranscriptRow } from '../core/TranscriptRows';
import { AppController } from '../platform/AppController';
import { NotesContentView } from './NotesContentView';
import { CicadaTheme, ColorPalette } from './Theme';

@Component
export struct RecordDetailView {
  @Prop @Watch('resetDetail') sessionId: string = '';
  @Prop showBack: boolean = true;
  @StorageProp('cicadaRev') rev: number = 0;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('topSafeVp') topSafe: number = 38;
  @StorageProp('bottomSafeVp') bottomSafe: number = 24;
  @StorageProp('windowWidthVp') windowWidth: number = 390;

  @State activeTab: number = 0; // 0 = 纪要, 1 = 文字记录
  @State searchQuery: string = '';
  @State lineLimit: number = TranscriptRow.PAGE;
  @State showExportSheet: boolean = false;
  @State showRenameSheet: boolean = false;
  @State renameInput: string = '';
  @State editingSpeakerVoice: number = -1;
  @State speakerNameInput: string = '';
  @State editingLineId: string = '';
  @State editingLineText: string = '';
  @State editEverywhere: boolean = true;
  @State editLearnVocab: boolean = true;
  @State toastText: string = '';

  onBack: () => void = () => {};
  onDeleted: () => void = () => {};
  onRetranscribeStarted: () => void = () => {};

  resetDetail(): void {
    this.lineLimit = TranscriptRow.PAGE;
    this.searchQuery = '';
    this.editingSpeakerVoice = -1;
    this.editingLineId = '';
    this.showExportSheet = false;
    this.showRenameSheet = false;
    this.toastText = '';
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

  private session(): Session | null {
    const _r = this.rev;
    if (this.sessionId.length === 0) return null;
    return AppController.get().store.get(this.sessionId);
  }

  private flashToast(msg: string): void {
    this.toastText = msg;
    setTimeout(() => {
      if (this.toastText === msg) this.toastText = '';
    }, 2800);
  }

  private speakerNumbersList(s: Session): number[] {
    const out: number[] = [];
    SpeakerLabels.voiceNumbers(s.lines).forEach((num: number) => out.push(num));
    out.sort((a: number, b: number) => a - b);
    return out;
  }

  private seekAudio(sec: number): void {
    const app = AppController.get();
    const audioPath = app.store.existingAudioPath(this.sessionId);
    if (audioPath !== null) {
      app.player.openAndPlay(audioPath, sec).catch(() => {});
    }
  }

  @Builder
  ExportSheet() {
    Column({ space: 10 }) {
      Text(this.L('导出与操作'))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.p().ink)
        .padding({ bottom: 4 })

      Button(this.L('导出 Markdown (.md)'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().ink)
        .onClick(async () => {
          const s = this.session();
          this.showExportSheet = false;
          if (s !== null) {
            const ok = await this.app().folderExport.saveSingleFile(s, 'md');
            this.flashToast(ok ? this.L('已导出 Markdown') : this.L('已取消导出'));
          }
        })

      Button(this.L('导出字幕 SRT (.srt)'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().ink)
        .onClick(async () => {
          const s = this.session();
          this.showExportSheet = false;
          if (s !== null) {
            const ok = await this.app().folderExport.saveSingleFile(s, 'srt');
            this.flashToast(ok ? this.L('已导出 SRT 字幕') : this.L('已取消导出'));
          }
        })

      Button(this.L('导出 Word 文档 (.docx)'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().ink)
        .onClick(async () => {
          const s = this.session();
          this.showExportSheet = false;
          if (s !== null) {
            const ok = await this.app().folderExport.saveSingleFile(s, 'docx');
            this.flashToast(ok ? this.L('已导出 Word 文档') : this.L('已取消导出'));
          }
        })

      if (this.app().settings.exportOn && this.app().settings.exportFolder.length > 0) {
        Button(this.L('同步到 Obsidian 授权文件夹'))
          .width('100%').height(46).borderRadius(23).backgroundColor(this.p().accentPale).fontColor(this.p().link).fontWeight(FontWeight.Bold)
          .onClick(async () => {
            this.showExportSheet = false;
            const ok = await this.app().folderExport.exportSessionToAuthorizedFolder(this.sessionId);
            this.flashToast(ok ? this.L('已同步到 Obsidian 目录') : this.L('同步失败，请在设置中检查授权目录'));
          })
      }

      Button(this.L('复制 Markdown 到剪贴板'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().ink)
        .onClick(() => {
          const s = this.session();
          this.showExportSheet = false;
          if (s !== null) {
            const ok = this.app().copySessionMarkdown(s);
            this.flashToast(ok ? this.L('已复制 Markdown') : this.L('复制失败'));
          }
        })

      Button(this.L('重命名会议'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().ink)
        .onClick(() => {
          const s = this.session();
          this.showExportSheet = false;
          if (s !== null) {
            this.renameInput = SessionStore.displayTitle(s);
            this.showRenameSheet = true;
          }
        })

      if (this.app().store.existingAudioPath(this.sessionId) !== null) {
        Button(this.L('导出原始录音'))
          .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().link)
          .enabled(!this.app().listen.listening || this.app().listen.sessionId !== this.sessionId)
          .onClick(async () => {
            const s = this.session();
            this.showExportSheet = false;
            if (s !== null) {
              const ok = await this.app().folderExport.saveAudio(s);
              this.flashToast(ok ? this.L('已导出原始录音') : this.L('已取消或导出失败'));
            }
          })
        Button(this.L('联网转写为新记录（保留原件）'))
          .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().link)
          .onClick(async () => {
            this.showExportSheet = false;
            const ok = await this.app().retranscribeSession(this.sessionId).catch((): boolean => false);
            if (ok) this.onRetranscribeStarted();
            else this.flashToast(this.L('请检查联网 AI、Key、原始录音及当前任务'));
          })
      }

      Button(this.L('删除这场记录'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().dangerPale).fontColor(this.p().danger).fontWeight(FontWeight.Bold)
        .onClick(() => {
          this.showExportSheet = false;
          this.app().player.stopPlayback().catch(() => {});
          this.app().store.delete(this.sessionId);
          this.onDeleted();
        })
    }
    .width('100%')
    .padding(20)
    .backgroundColor(this.p().ground)
  }

  @Builder
  RenameSheet() {
    Column({ space: 14 }) {
      Text(this.L('重命名会议'))
        .fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
      TextInput({ placeholder: this.L('输入新标题（留空恢复自动标题）'), text: this.renameInput })
        .onChange((v: string) => { this.renameInput = v; })
        .height(48).borderRadius(14).backgroundColor(this.p().card).fontColor(this.p().ink)
      Row({ space: 10 }) {
        Button(this.L('取消'))
          .layoutWeight(1).height(44).borderRadius(22).backgroundColor(this.p().card).fontColor(this.p().secondary)
          .onClick(() => { this.showRenameSheet = false; })
        Button(this.L('保存'))
          .layoutWeight(1).height(44).borderRadius(22).backgroundColor(this.p().ink).fontColor(this.isDark ? '#15171C' : '#FFFFFF').fontWeight(FontWeight.Bold)
          .onClick(() => {
            this.app().store.rename(this.sessionId, this.renameInput);
            this.showRenameSheet = false;
          })
      }
      .width('100%')
    }
    .width('100%').padding(20).backgroundColor(this.p().ground)
  }

  @Builder
  TranscriptList() {
    Column({ space: 10 }) {
      TextInput({ placeholder: this.L('搜索本场文字与术语变体…'), text: this.searchQuery })
        .onChange((val: string) => {
          this.lineLimit = TranscriptRow.PAGE;
          this.searchQuery = val;
        })
        .height(40)
        .borderRadius(20)
        .backgroundColor(this.p().ground)
        .fontColor(this.p().ink)

      if (this.editingSpeakerVoice >= 0) {
        Row({ space: 8 }) {
          TextInput({ placeholder: this.L('输入说话人姓名'), text: this.speakerNameInput })
            .onChange((v: string) => { this.speakerNameInput = v; })
            .layoutWeight(1).height(40).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
          Button(this.L('保存'))
            .height(38).borderRadius(19).backgroundColor(this.p().ink).fontColor(this.isDark ? '#15171C' : '#FFFFFF').fontSize(13)
            .onClick(() => {
              this.app().store.setVoiceName(this.sessionId, this.editingSpeakerVoice, this.speakerNameInput.trim().length > 0 ? this.speakerNameInput : null);
              this.editingSpeakerVoice = -1;
            })
          Button(this.L('取消'))
            .height(38).borderRadius(19).backgroundColor(this.p().ground).fontColor(this.p().secondary).fontSize(13)
            .onClick(() => { this.editingSpeakerVoice = -1; })
        }
        .width('100%')
      }

      if (this.editingLineId.length > 0) {
        Column({ space: 8 }) {
          Text(this.L('修正识别文本'))
            .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
          TextInput({ text: this.editingLineText })
            .onChange((v: string) => { this.editingLineText = v; })
            .height(44).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
          Row({ space: 12 }) {
            Row({ space: 4 }) {
              Checkbox().select(this.editEverywhere).onChange((v: boolean) => { this.editEverywhere = v; })
              Text(this.L('替换整场同词')).fontSize(12).fontColor(this.p().body)
            }
            Row({ space: 4 }) {
              Checkbox().select(this.editLearnVocab).onChange((v: boolean) => { this.editLearnVocab = v; })
              Text(this.L('记进词表')).fontSize(12).fontColor(this.p().body)
            }
          }
          Row({ space: 8 }) {
            Button(this.L('取消'))
              .layoutWeight(1).height(36).borderRadius(18).backgroundColor(this.p().ground).fontColor(this.p().secondary).fontSize(13)
              .onClick(() => { this.editingLineId = ''; })
            Button(this.L('应用修正'))
              .layoutWeight(1).height(36).borderRadius(18).backgroundColor(this.p().accent).fontColor('#FFFFFF').fontSize(13).fontWeight(FontWeight.Bold)
              .onClick(() => {
                const count = this.app().fixes.edit(this.editingLineId, this.sessionId, this.editingLineText, this.editEverywhere, this.editLearnVocab);
                this.editingLineId = '';
                if (count > 0) this.flashToast(`已修正 ${count} 处`);
              })
          }
          .width('100%')
        }
        .width('100%').padding(12).backgroundColor(this.p().accentPale).borderRadius(16)
      }

      ForEach(TranscriptRow.visible(this.session()!, this.searchQuery, this.lineLimit), (row: TranscriptRow) => {
        Column({ space: 4 }) {
          Row({ space: 8 }) {
            Text(Languages.clock(row.line.t))
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.p().link)
            Text(row.name)
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor(CicadaTheme.speakerColor(row.number, this.isDark).fg)
              .backgroundColor(CicadaTheme.speakerColor(row.number, this.isDark).bg)
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
              .borderRadius(6)
            Blank()
            Text(this.L('纠错'))
              .fontSize(12)
              .fontColor(this.p().tertiary)
              .onClick(() => {
                this.editingLineId = row.line.id;
                this.editingLineText = row.line.shown;
              })
          }
          .width('100%')

          Text(row.line.shown)
            .fontSize(15)
            .lineHeight(23)
            .fontColor(this.p().ink)
            .width('100%')

          if (row.line.dst !== null && row.line.dst.length > 0 && row.line.dst !== row.line.shown) {
            Text(row.line.dst)
              .fontSize(15)
              .lineHeight(23)
              .fontColor(this.p().secondary)
              .width('100%')
          }
        }
        .width('100%')
        .padding({ top: 10, bottom: 10 })
        .border({ width: { bottom: 1 }, color: this.p().divider })
        .alignItems(HorizontalAlign.Start)
        .onClick(() => this.seekAudio(row.line.t))
        .onVisibleAreaChange([0], (visible: boolean) => {
          if (visible && row.position > this.lineLimit - 6 && this.lineLimit < (this.session()?.lines.length ?? 0)) {
            this.lineLimit += TranscriptRow.PAGE;
          }
        })
      }, (row: TranscriptRow) => `${this.sessionId}_${row.position}_${row.line.id}_${row.line.shown}_${row.line.dst ?? ''}_${row.name}_${row.number}`)
    }
    .width('100%')
  }

  build() {
    Column() {
      if (this.session() === null) {
        Column({ space: 12 }) {
          Image($r('app.media.app_icon'))
            .width(56)
            .height(56)
            .borderRadius(14)
            .opacity(0.92)
          Text(this.L('选择一场会议查看纪要与文字记录'))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.p().ink)
          Text(this.L('点击上方「开始听」或「导入录音转写」开始你的第一场记录'))
            .fontSize(13)
            .fontColor(this.p().secondary)
            .textAlign(TextAlign.Center)
            .constraintSize({ maxWidth: 320 })
        }
        .width('100%')
        .height('100%')
        .padding(24)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        /* Top Bar */
        Row({ space: 8 }) {
          if (this.showBack) {
            Button('←')
              .width(40).height(40).borderRadius(20).backgroundColor(this.p().ground).fontColor(this.p().ink).fontSize(18)
              .onClick(() => this.onBack())
          }
          Text(SessionStore.displayTitle(this.session()!))
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.p().ink)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)

          Button(this.L('导出 / 更多'))
            .height(36).borderRadius(18).backgroundColor(this.p().ground).fontColor(this.p().ink).fontSize(13)
            .onClick(() => { this.showExportSheet = true; })
            .bindSheet($$this.showExportSheet, this.ExportSheet(), {
              detents: [SheetSize.LARGE],
              dragBar: true
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: this.topSafe + 8, bottom: 8 })
        .bindSheet($$this.showRenameSheet, this.RenameSheet(), {
          detents: [SheetSize.MEDIUM],
          dragBar: true
        })

        if (this.app().store.gaps(this.sessionId).length > 0) {
          Text(this.L('未转写段数及时间范围') + ' ' + this.app().store.gaps(this.sessionId))
            .fontSize(13).fontColor(this.p().warn).padding(8)
        }
        if (this.toastText.length > 0) {
          Text(this.toastText)
            .fontSize(13)
            .fontColor('#FFFFFF')
            .backgroundColor('#15171C')
            .padding({ left: 14, right: 14, top: 8, bottom: 8 })
            .borderRadius(14)
            .margin({ bottom: 6 })
        }

        Scroll() {
          Column({ space: 14 }) {
            /* Metadata & Speaker Chips */
            Column({ space: 8 }) {
              Text(SessionStore.displayTitle(this.session()!))
                .fontSize(26)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.p().ink)

              Text(`${SessionStore.stamp(this.session()!.startedAtMs)} · ${Languages.clock(this.session()!.durationSeconds)} · ${this.session()!.lines.length} 句`)
                .fontSize(13)
                .fontColor(this.p().secondary)

              /* Speaker Rename Chips */
              if (this.speakerNumbersList(this.session()!).length > 0) {
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.speakerNumbersList(this.session()!), (num: number) => {
                    Text(`${SpeakerLabels.label(num, SpeakerLabels.names(this.session()!))} ✎`)
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(CicadaTheme.speakerColor(num, this.isDark).fg)
                      .backgroundColor(CicadaTheme.speakerColor(num, this.isDark).bg)
                      .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                      .borderRadius(12)
                      .margin({ right: 8, bottom: 6 })
                      .onClick(() => {
                        const voice = SpeakerLabels.voiceOf(this.session()!.lines, num);
                        if (voice !== null) {
                          this.editingSpeakerVoice = voice;
                          this.speakerNameInput = SpeakerLabels.names(this.session()!).get(num) ?? '';
                        }
                      })
                  }, (num: number) => `sp_${num}`)
                }
              }

              /* Regenerate Notes button when empty or outdated */
              Row({ space: 8 }) {
                Button(this.app().notes.generating === this.sessionId ? this.L('正在生成纪要…') : this.L('重新生成纪要'))
                  .height(34).borderRadius(17).backgroundColor(this.p().accentPale).fontColor(this.p().link).fontSize(12).fontWeight(FontWeight.Bold)
                  .enabled(this.app().settings.onlineAI && this.app().ling.usable && this.app().notes.generating !== this.sessionId)
                  .onClick(() => {
                    this.app().notes.generate(this.sessionId).catch(() => {});
                  })
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            /* Responsive Content: 2-Column on Tablet/Landscape, Tabs on Phone */
            if (CicadaTheme.isWide(this.windowWidth)) {
              Row({ space: 18 }) {
                Column({ space: 8 }) {
                  Text(this.L('AI 纪要'))
                    .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.p().secondary)
                  NotesContentView({
                    notes: this.session()!.notes !== null ? SpeakerLabels.named(this.session()!.notes!, SpeakerLabels.names(this.session()!)) : null,
                    isLive: false,
                    isUpdating: this.app().notes.generating === this.sessionId,
                    onSeekTime: (sec: number): void => this.seekAudio(sec)
                  })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Column({ space: 8 }) {
                  Text(`${this.L('文字记录')} · ${this.session()!.lines.length} 句`)
                    .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.p().secondary)
                  this.TranscriptList()
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
            } else {
              Row({ space: 8 }) {
                Button(this.L('纪要'))
                  .layoutWeight(1).height(38).borderRadius(19).fontSize(14)
                  .fontWeight(this.activeTab === 0 ? FontWeight.Bold : FontWeight.Normal)
                  .backgroundColor(this.activeTab === 0 ? this.p().ink : this.p().ground)
                  .fontColor(this.activeTab === 0 ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().secondary)
                  .onClick(() => { this.activeTab = 0; })
                Button(`${this.L('文字记录')} · ${this.session()!.lines.length}`)
                  .layoutWeight(1).height(38).borderRadius(19).fontSize(14)
                  .fontWeight(this.activeTab === 1 ? FontWeight.Bold : FontWeight.Normal)
                  .backgroundColor(this.activeTab === 1 ? this.p().ink : this.p().ground)
                  .fontColor(this.activeTab === 1 ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().secondary)
                  .onClick(() => { this.activeTab = 1; })
              }
              .width('100%')

              if (this.activeTab === 0) {
                NotesContentView({
                  notes: this.session()!.notes !== null ? SpeakerLabels.named(this.session()!.notes!, SpeakerLabels.names(this.session()!)) : null,
                  isLive: false,
                  isUpdating: this.app().notes.generating === this.sessionId,
                  onSeekTime: (sec: number): void => this.seekAudio(sec)
                })
              } else {
                this.TranscriptList()
              }
            }
          }
          .width('100%')
          .padding({ left: 18, right: 18, top: 6, bottom: 96 })
        }
        .align(Alignment.Top)
        .layoutWeight(1)
        .width('100%')

        /* Bottom Floating Audio Playback Bar */
        if (this.app().store.existingAudioPath(this.sessionId) !== null) {
          Row({ space: 10 }) {
            Button({ type: ButtonType.Circle, stateEffect: true }) {
              if (this.app().player.isCurrent(this.app().store.existingAudioPath(this.sessionId)) && this.app().player.playing) {
                Row({ space: 4 }) {
                  Column()
                    .width(4)
                    .height(14)
                    .borderRadius(1.5)
                    .backgroundColor('#FFFFFF')
                  Column()
                    .width(4)
                    .height(14)
                    .borderRadius(1.5)
                    .backgroundColor('#FFFFFF')
                }
                .justifyContent(FlexAlign.Center)
                .alignItems(VerticalAlign.Center)
              } else {
                Polygon({ width: 13, height: 15 })
                  .points([[0, 0], [13, 7.5], [0, 15]])
                  .fill('#FFFFFF')
                  .margin({ left: 2 })
              }
            }
              .width(42)
              .height(42)
              .padding(0)
              .backgroundColor(this.p().accent)
              .onClick(() => {
                const path = this.app().store.existingAudioPath(this.sessionId);
                if (path !== null) this.app().player.togglePlayPause(path).catch(() => {});
              })

            Text(Languages.clock(this.app().player.isCurrent(this.app().store.existingAudioPath(this.sessionId)) ? this.app().player.positionMs / 1000 : 0))
              .fontSize(12).fontColor(this.p().secondary)

            Slider({
              value: this.app().player.isCurrent(this.app().store.existingAudioPath(this.sessionId)) ? this.app().player.positionMs : 0,
              min: 0,
              max: Math.max(1000, this.app().player.isCurrent(this.app().store.existingAudioPath(this.sessionId)) ? this.app().player.durationMs : Math.round(this.session()!.durationSeconds * 1000))
            })
              .layoutWeight(1)
              .selectedColor(this.p().accent)
              .onChange((val: number, mode: SliderChangeMode) => {
                if (mode === SliderChangeMode.End && this.app().player.isCurrent(this.app().store.existingAudioPath(this.sessionId))) {
                  this.app().player.seekToSeconds(val / 1000);
                }
              })

            Text(Languages.clock(this.app().player.isCurrent(this.app().store.existingAudioPath(this.sessionId)) && this.app().player.durationMs > 0 ? this.app().player.durationMs / 1000 : this.session()!.durationSeconds))
              .fontSize(12).fontColor(this.p().tertiary)

            Button(`${this.app().player.speed}×`)
              .height(32).borderRadius(16).backgroundColor(this.p().ground).fontColor(this.p().ink).fontSize(12)
              .onClick(() => { this.app().player.cycleSpeed(); })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 10, bottom: this.bottomSafe + 10 })
          .backgroundColor(this.p().card)
          .border({ width: { top: 1 }, color: this.p().divider })
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.p().card)
  }
}
