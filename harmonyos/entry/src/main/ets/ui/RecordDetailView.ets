/*
 * Meeting Record Detail View:
 * - White sheet layout (matching upstream RecordActivity) with automatic dark mode
 * - Audio playback bar (Play/Pause, Seek Slider, 1x/1.5x/2x speed) synced to transcript timestamps
 * - Re-transcribe saved audio & Regenerate AI notes
 * - Speaker chips with tap-to-rename (updates transcript & notes)
 * - In-session search (with misheard term expansion), tap-to-edit line correction & vocabulary learning
 * - Export sheet: Markdown (.md), SRT (.srt), Word (.docx), Obsidian folder sync, Copy Markdown
 */

import { Session, TranscriptLine } from '../core/Models';
import { SessionStore } from '../core/SessionStore';
import { SpeakerLabels } from '../core/Speakers';
import { Strings } from '../core/Strings';
import { Languages } from '../core/Support';
import { TranscriptSearch } from '../core/TranscriptSearch';
import { AppController } from '../platform/AppController';
import { NotesContentView } from './NotesContentView';
import { CicadaTheme, ColorPalette } from './Theme';

@Component
export struct RecordDetailView {
  @Prop sessionId: string = '';
  @Prop showBack: boolean = true;
  @StorageProp('cicadaRev') rev: number = 0;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('topSafeVp') topSafe: number = 38;
  @StorageProp('bottomSafeVp') bottomSafe: number = 24;
  @StorageProp('windowWidthVp') windowWidth: number = 390;

  @State activeTab: number = 0; // 0 = 纪要, 1 = 文字记录
  @State searchQuery: string = '';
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

  private displayedLines(s: Session): TranscriptLine[] {
    const q = this.searchQuery.trim();
    if (q.length === 0) return s.lines;
    const terms = TranscriptSearch.terms(q, s.notes?.terms ?? []);
    return s.lines.filter((l: TranscriptLine) => TranscriptSearch.matchesLine(l, terms));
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
      Text(Strings.L('导出与操作'))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.p().ink)
        .padding({ bottom: 4 })

      Button(Strings.L('导出 Markdown (.md)'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().ink)
        .onClick(async () => {
          const s = this.session();
          this.showExportSheet = false;
          if (s !== null) {
            const ok = await AppController.get().folderExport.saveSingleFile(s, 'md');
            this.flashToast(ok ? Strings.L('已导出 Markdown') : Strings.L('已取消导出'));
          }
        })

      Button(Strings.L('导出字幕 SRT (.srt)'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().ink)
        .onClick(async () => {
          const s = this.session();
          this.showExportSheet = false;
          if (s !== null) {
            const ok = await AppController.get().folderExport.saveSingleFile(s, 'srt');
            this.flashToast(ok ? Strings.L('已导出 SRT 字幕') : Strings.L('已取消导出'));
          }
        })

      Button(Strings.L('导出 Word 文档 (.docx)'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().ink)
        .onClick(async () => {
          const s = this.session();
          this.showExportSheet = false;
          if (s !== null) {
            const ok = await AppController.get().folderExport.saveSingleFile(s, 'docx');
            this.flashToast(ok ? Strings.L('已导出 Word 文档') : Strings.L('已取消导出'));
          }
        })

      if (AppController.get().settings.exportOn && AppController.get().settings.exportFolder.length > 0) {
        Button(Strings.L('同步到 Obsidian 授权文件夹'))
          .width('100%').height(46).borderRadius(23).backgroundColor(this.p().accentPale).fontColor(this.p().link).fontWeight(FontWeight.Bold)
          .onClick(async () => {
            this.showExportSheet = false;
            const ok = await AppController.get().folderExport.exportSessionToAuthorizedFolder(this.sessionId);
            this.flashToast(ok ? Strings.L('已同步到 Obsidian 目录') : Strings.L('同步失败，请在设置中检查授权目录'));
          })
      }

      Button(Strings.L('复制 Markdown 到剪贴板'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().ink)
        .onClick(() => {
          const s = this.session();
          this.showExportSheet = false;
          if (s !== null) {
            const ok = AppController.get().copySessionMarkdown(s);
            this.flashToast(ok ? Strings.L('已复制 Markdown') : Strings.L('复制失败'));
          }
        })

      Button(Strings.L('重命名会议'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().ink)
        .onClick(() => {
          const s = this.session();
          this.showExportSheet = false;
          if (s !== null) {
            this.renameInput = SessionStore.displayTitle(s);
            this.showRenameSheet = true;
          }
        })

      if (AppController.get().store.existingAudioPath(this.sessionId) !== null) {
        Button(Strings.L('使用原始录音重新转写'))
          .width('100%').height(46).borderRadius(23).backgroundColor(this.p().card).fontColor(this.p().link)
          .onClick(async () => {
            this.showExportSheet = false;
            const ok = await AppController.get().retranscribeSession(this.sessionId);
            if (ok) this.onRetranscribeStarted();
            else this.flashToast(Strings.L('无法开始重新转写，请检查 API Key 或当前是否有任务运行'));
          })
      }

      Button(Strings.L('删除这场记录'))
        .width('100%').height(46).borderRadius(23).backgroundColor(this.p().dangerPale).fontColor(this.p().danger).fontWeight(FontWeight.Bold)
        .onClick(() => {
          this.showExportSheet = false;
          AppController.get().player.stopPlayback().catch(() => {});
          AppController.get().store.delete(this.sessionId);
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
      Text(Strings.L('重命名会议'))
        .fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
      TextInput({ placeholder: Strings.L('输入新标题（留空恢复自动标题）'), text: this.renameInput })
        .onChange((v: string) => { this.renameInput = v; })
        .height(48).borderRadius(14).backgroundColor(this.p().card).fontColor(this.p().ink)
      Row({ space: 10 }) {
        Button(Strings.L('取消'))
          .layoutWeight(1).height(44).borderRadius(22).backgroundColor(this.p().card).fontColor(this.p().secondary)
          .onClick(() => { this.showRenameSheet = false; })
        Button(Strings.L('保存'))
          .layoutWeight(1).height(44).borderRadius(22).backgroundColor(this.p().ink).fontColor(this.isDark ? '#15171C' : '#FFFFFF').fontWeight(FontWeight.Bold)
          .onClick(() => {
            AppController.get().store.rename(this.sessionId, this.renameInput);
            this.showRenameSheet = false;
          })
      }
      .width('100%')
    }
    .width('100%').padding(20).backgroundColor(this.p().ground)
  }

  @Builder
  TranscriptList(s: Session) {
    Column({ space: 10 }) {
      TextInput({ placeholder: Strings.L('搜索本场文字与术语变体…'), text: this.searchQuery })
        .onChange((val: string) => { this.searchQuery = val; })
        .height(40)
        .borderRadius(20)
        .backgroundColor(this.p().ground)
        .fontColor(this.p().ink)

      if (this.editingSpeakerVoice >= 0) {
        Row({ space: 8 }) {
          TextInput({ placeholder: Strings.L('输入说话人姓名'), text: this.speakerNameInput })
            .onChange((v: string) => { this.speakerNameInput = v; })
            .layoutWeight(1).height(40).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
          Button(Strings.L('保存'))
            .height(38).borderRadius(19).backgroundColor(this.p().ink).fontColor(this.isDark ? '#15171C' : '#FFFFFF').fontSize(13)
            .onClick(() => {
              AppController.get().store.setVoiceName(s.id, this.editingSpeakerVoice, this.speakerNameInput.trim().length > 0 ? this.speakerNameInput : null);
              this.editingSpeakerVoice = -1;
            })
          Button(Strings.L('取消'))
            .height(38).borderRadius(19).backgroundColor(this.p().ground).fontColor(this.p().secondary).fontSize(13)
            .onClick(() => { this.editingSpeakerVoice = -1; })
        }
        .width('100%')
      }

      if (this.editingLineId.length > 0) {
        Column({ space: 8 }) {
          Text(Strings.L('修正识别文本'))
            .fontSize(13).fontWeight(FontWeight.Bold).fontColor(this.p().ink)
          TextInput({ text: this.editingLineText })
            .onChange((v: string) => { this.editingLineText = v; })
            .height(44).borderRadius(12).backgroundColor(this.p().ground).fontColor(this.p().ink)
          Row({ space: 12 }) {
            Row({ space: 4 }) {
              Checkbox().select(this.editEverywhere).onChange((v: boolean) => { this.editEverywhere = v; })
              Text(Strings.L('替换整场同词')).fontSize(12).fontColor(this.p().body)
            }
            Row({ space: 4 }) {
              Checkbox().select(this.editLearnVocab).onChange((v: boolean) => { this.editLearnVocab = v; })
              Text(Strings.L('记进词表')).fontSize(12).fontColor(this.p().body)
            }
          }
          Row({ space: 8 }) {
            Button(Strings.L('取消'))
              .layoutWeight(1).height(36).borderRadius(18).backgroundColor(this.p().ground).fontColor(this.p().secondary).fontSize(13)
              .onClick(() => { this.editingLineId = ''; })
            Button(Strings.L('应用修正'))
              .layoutWeight(1).height(36).borderRadius(18).backgroundColor(this.p().accent).fontColor('#FFFFFF').fontSize(13).fontWeight(FontWeight.Bold)
              .onClick(() => {
                const count = AppController.get().fixes.edit(this.editingLineId, s.id, this.editingLineText, this.editEverywhere, this.editLearnVocab);
                this.editingLineId = '';
                if (count > 0) this.flashToast(`已修正 ${count} 处`);
              })
          }
          .width('100%')
        }
        .width('100%').padding(12).backgroundColor(this.p().accentPale).borderRadius(16)
      }

      ForEach(this.displayedLines(s), (l: TranscriptLine) => {
        Column({ space: 4 }) {
          Row({ space: 8 }) {
            Text(Languages.clock(l.t))
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.p().link)
            Text(SpeakerLabels.speakerName(l, SpeakerLabels.numbers(s.lines), SpeakerLabels.names(s)))
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor(CicadaTheme.speakerColor(SpeakerLabels.numbers(s.lines).get(l.id) ?? null, this.isDark).fg)
              .backgroundColor(CicadaTheme.speakerColor(SpeakerLabels.numbers(s.lines).get(l.id) ?? null, this.isDark).bg)
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
              .borderRadius(6)
            Blank()
            Text(Strings.L('纠错'))
              .fontSize(12)
              .fontColor(this.p().tertiary)
              .onClick(() => {
                this.editingLineId = l.id;
                this.editingLineText = l.shown;
              })
          }
          .width('100%')

          Text(l.shown)
            .fontSize(15)
            .lineHeight(23)
            .fontColor(this.p().ink)
            .width('100%')

          if (l.dst !== null && l.dst.length > 0 && l.dst !== l.shown) {
            Text(l.dst)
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
        .onClick(() => this.seekAudio(l.t))
      }, (l: TranscriptLine) => `${l.id}_${l.shown}_${l.dst ?? ''}`)
    }
    .width('100%')
  }

  build() {
    Column() {
      if (this.session() === null) {
        Column({ space: 8 }) {
          Text(Strings.L('选择一场会议查看纪要与文字记录'))
            .fontSize(15)
            .fontColor(this.p().secondary)
        }
        .width('100%')
        .height('100%')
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

          Button(Strings.L('导出 / 更多'))
            .height(36).borderRadius(18).backgroundColor(this.p().ground).fontColor(this.p().ink).fontSize(13)
            .onClick(() => { this.showExportSheet = true; })
            .bindSheet($$this.showExportSheet, this.ExportSheet(), {
              detents: [SheetSize.MEDIUM, SheetSize.LARGE],
              dragBar: true
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: this.topSafe + 8, bottom: 8 })
        .bindSheet($$this.showRenameSheet, this.RenameSheet(), {
          detents: [SheetSize.MEDIUM],
          dragBar: true
        })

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
                Button(AppController.get().notes.generating === this.sessionId ? Strings.L('正在生成纪要…') : Strings.L('重新生成纪要'))
                  .height(34).borderRadius(17).backgroundColor(this.p().accentPale).fontColor(this.p().link).fontSize(12).fontWeight(FontWeight.Bold)
                  .enabled(AppController.get().notes.generating !== this.sessionId)
                  .onClick(() => {
                    AppController.get().notes.generate(this.sessionId).catch(() => {});
                  })
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            /* Responsive Content: 2-Column on Tablet/Landscape, Tabs on Phone */
            if (CicadaTheme.isWide(this.windowWidth)) {
              Row({ space: 18 }) {
                Column({ space: 8 }) {
                  Text(Strings.L('AI 纪要'))
                    .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.p().secondary)
                  NotesContentView({
                    notes: this.session()!.notes !== null ? SpeakerLabels.named(this.session()!.notes!, SpeakerLabels.names(this.session()!)) : null,
                    isLive: false,
                    isUpdating: AppController.get().notes.generating === this.sessionId,
                    onSeekTime: (sec: number): void => this.seekAudio(sec)
                  })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Column({ space: 8 }) {
                  Text(`${Strings.L('文字记录')} · ${this.session()!.lines.length} 句`)
                    .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.p().secondary)
                  this.TranscriptList(this.session()!)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
            } else {
              Row({ space: 8 }) {
                Button(Strings.L('纪要'))
                  .layoutWeight(1).height(38).borderRadius(19).fontSize(14)
                  .fontWeight(this.activeTab === 0 ? FontWeight.Bold : FontWeight.Normal)
                  .backgroundColor(this.activeTab === 0 ? this.p().ink : this.p().ground)
                  .fontColor(this.activeTab === 0 ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().secondary)
                  .onClick(() => { this.activeTab = 0; })
                Button(`${Strings.L('文字记录')} · ${this.session()!.lines.length}`)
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
                  isUpdating: AppController.get().notes.generating === this.sessionId,
                  onSeekTime: (sec: number): void => this.seekAudio(sec)
                })
              } else {
                this.TranscriptList(this.session()!)
              }
            }
          }
          .width('100%')
          .padding({ left: 18, right: 18, top: 6, bottom: 96 })
        }
        .layoutWeight(1)
        .width('100%')

        /* Bottom Floating Audio Playback Bar */
        if (AppController.get().store.existingAudioPath(this.sessionId) !== null) {
          Row({ space: 10 }) {
            Button(AppController.get().player.playing ? '❚❚' : '▶')
              .width(42).height(42).borderRadius(21)
              .backgroundColor(this.p().accent).fontColor('#FFFFFF').fontSize(15)
              .onClick(() => {
                const path = AppController.get().store.existingAudioPath(this.sessionId);
                if (path !== null) AppController.get().player.togglePlayPause(path).catch(() => {});
              })

            Text(Languages.clock(AppController.get().player.positionMs / 1000))
              .fontSize(12).fontColor(this.p().secondary)

            Slider({
              value: AppController.get().player.positionMs,
              min: 0,
              max: Math.max(1000, AppController.get().player.durationMs)
            })
              .layoutWeight(1)
              .selectedColor(this.p().accent)
              .onChange((val: number, mode: SliderChangeMode) => {
                if (mode === SliderChangeMode.End) {
                  AppController.get().player.seekToSeconds(val / 1000);
                }
              })

            Text(Languages.clock(AppController.get().player.durationMs / 1000))
              .fontSize(12).fontColor(this.p().tertiary)

            Button(`${AppController.get().player.speed}×`)
              .height(32).borderRadius(16).backgroundColor(this.p().ground).fontColor(this.p().ink).fontSize(12)
              .onClick(() => { AppController.get().player.cycleSpeed(); })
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
