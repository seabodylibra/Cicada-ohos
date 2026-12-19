/*
 * Central application controller wiring all Cicada core engines and HarmonyOS NEXT platform services:
 * - SecureKeyStore (@kit.AssetStoreKit)
 * - HarmonyFileSystem + SessionStore + Vocabulary + PinyinTable + Strings
 * - LingClient + Translator + NotesEngine + LiveFixes + SpeakerTagger (native voiceprint.c) + SpeakerNamer
 * - MicAudioCapture + SystemAudioCapture (native OH_AVScreenCapture) + BackgroundKeepAlive + MeetingRecorder
 * - AudioPlayerService (AVPlayer + AudioRenderer + CoreSpeechKit TTS)
 * - FolderExportService (Obsidian authorized folder / Download mode / single-file export)
 * - FloatingSubtitleWindow (draggable privacy-aware SubWindow)
 * - Audio file import & Re-transcribe saved recordings
 */

import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { i18n } from '@kit.LocalizationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import native from 'libcicada_native.so';
import { AudioSource, Clip, SAMPLE_RATE, Wav } from '../core/Audio';
import { PinyinTable } from '../core/Correction';
import { TranscriptExport } from '../core/Export';
import { JsonCodec } from '../core/JsonCodec';
import { LingClient } from '../core/LingClient';
import { ListenEngine } from '../core/ListenEngine';
import { LiveFixes } from '../core/LiveFixes';
import { MeetingEndConfig, MeetingEndReason, MeetingEndWatch, silenceModeOf } from '../core/MeetingEnd';
import { MeetingNotes, NoteItem, Session, TranscriptLine } from '../core/Models';
import { NotesEngine } from '../core/NotesEngine';
import { Providers } from '../core/Providers';
import { SessionStore } from '../core/SessionStore';
import { AppSettings } from '../core/Settings';
import { SpeakerLabels, SpeakerNamer, SpeakerTagger } from '../core/Speakers';
import { Strings } from '../core/Strings';
import { Base64Codec, Log } from '../core/Support';
import { util } from '@kit.ArkTS';
import { Translator } from '../core/Translator';
import { Vocabulary } from '../core/Vocabulary';
import { VoiceCatalog } from '../core/Voices';
import { AudioPlayerService } from './AudioPlayerService';
import { BackgroundKeepAlive, MeetingRecorder } from './BackgroundRecorder';
import { FloatingSubtitleWindow } from './FloatingSubtitleWindow';
import { FolderExportService } from './FolderExportService';
import { HarmonyFileSystem } from './HarmonyFileSystem';
import { HarmonyHttpTransport, NetworkMonitor } from './HarmonyHttpTransport';
import { MicAudioCapture } from './MicAudioCapture';
import { NativeVoiceprints } from './NativeVoiceprints';
import { PermissionHelper } from './PermissionHelper';
import { SecureKeyStore } from './SecureKeyStore';
import { SystemAudioCapture } from './SystemAudioCapture';

class PcmPlaybackImportSource implements AudioSource {
  onSamples: ((pcm: Int16Array) => void) | null = null;
  onEnded: ((reason: string | null) => void) | null = null;

  private readonly samples: Int16Array;
  private readonly onProgress: (doneSec: number, totalSec: number) => void;
  private stopped: boolean = false;
  private timer: number | null = null;
  private cursor: number = 0;

  constructor(samples: Int16Array, onProgress: (doneSec: number, totalSec: number) => void) {
    this.samples = samples;
    this.onProgress = onProgress;
  }

  start(): void {
    this.stopped = false;
    this.cursor = 0;
    const totalSec = this.samples.length / SAMPLE_RATE;
    const chunk = SAMPLE_RATE / 10; // 100ms = 1600 samples
    /* Feed at 4x realtime (~25ms per 100ms chunk) so import/re-transcription finishes quickly without starving UI */
    this.timer = setInterval(() => {
      if (this.stopped) {
        this.clearTimer();
        return;
      }
      if (this.cursor >= this.samples.length) {
        this.clearTimer();
        if (this.onSamples !== null) {
          this.onSamples(new Int16Array(SAMPLE_RATE)); // 1s trailing silence flush
        }
        this.onProgress(totalSec, totalSec);
        if (this.onEnded !== null) this.onEnded(null);
        return;
      }
      const end = Math.min(this.samples.length, this.cursor + chunk);
      if (this.onSamples !== null) {
        this.onSamples(this.samples.slice(this.cursor, end));
      }
      this.cursor = end;
      this.onProgress(this.cursor / SAMPLE_RATE, totalSec);
    }, 25) as number;
  }

  stop(): void {
    this.stopped = true;
    this.clearTimer();
  }

  private clearTimer(): void {
    if (this.timer !== null) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }
}

export class ImportStatus {
  active: boolean = false;
  fileName: string = '';
  doneSec: number = 0;
  totalSec: number = 0;
  sessionId: string = '';
  error: string | null = null;
}

export class AppController {
  private static instance: AppController | null = null;

  static get(): AppController {
    if (AppController.instance === null) {
      throw new Error('AppController not initialized');
    }
    return AppController.instance;
  }

  static hasInstance(): boolean {
    return AppController.instance !== null;
  }

  static init(context: common.UIAbilityContext): AppController {
    if (AppController.instance === null) {
      AppController.instance = new AppController(context);
    }
    return AppController.instance;
  }

  readonly context: common.UIAbilityContext;
  readonly fs: HarmonyFileSystem;
  readonly keyStore: SecureKeyStore;
  readonly transport: HarmonyHttpTransport;
  readonly netMonitor: NetworkMonitor;
  readonly settings: AppSettings;
  readonly store: SessionStore;
  readonly vocabulary: Vocabulary;
  readonly ling: LingClient;
  readonly translator: Translator;
  readonly notes: NotesEngine;
  readonly fixes: LiveFixes;
  readonly voiceprints: NativeVoiceprints;
  readonly speakers: SpeakerTagger;
  readonly namer: SpeakerNamer;
  readonly listen: ListenEngine;
  readonly recorder: MeetingRecorder;
  private stopping: Promise<string | null> | null = null;
  readonly keepAlive: BackgroundKeepAlive;
  readonly player: AudioPlayerService;
  readonly folderExport: FolderExportService;
  readonly floatingWindow: FloatingSubtitleWindow;

  version: string = '1.11.0';
  networkOnline: boolean = true;
  startError: string | null = null;
  autoEndedNotice: string | null = null;
  micSilenced: boolean = false;
  importStatus: ImportStatus = new ImportStatus();
  endWatch: MeetingEndWatch | null = null;
  pendingImportUri: string | null = null;

  private endTickTimer: number | null = null;
  private liveClockTimer: number | null = null;
  private rev: number = 0;
  private lastNotifyMs: number = 0;
  private notifyPending: boolean = false;

  private constructor(context: common.UIAbilityContext) {
    this.context = context;
    const base64 = new util.Base64Helper();
    Base64Codec.platformEncode = (bytes: Uint8Array): string => base64.encodeToStringSync(bytes);
    Log.sink = (line: string): void => {
      try {
        hilog.info(0x3200, 'Cicada', '%{public}s', line);
      } catch (_e) {}
    };
    this.fs = new HarmonyFileSystem(context);
    this.keyStore = new SecureKeyStore();
    this.transport = new HarmonyHttpTransport();
    this.netMonitor = new NetworkMonitor();

    /* System language detection */
    AppSettings.systemLanguages = (): string[] => {
      try {
        const lang = i18n.System.getSystemLanguage();
        return lang && lang.length > 0 ? [lang] : ['zh-Hans'];
      } catch (_e) {
        return ['zh-Hans'];
      }
    };

    const verRaw = this.fs.readRawText('VERSION');
    if (verRaw !== null && verRaw.trim().length > 0) {
      this.version = verRaw.trim();
    }

    const savedSettings = this.fs.readText(this.fs.settingsPath());
    this.transport.allowed = (): boolean => this.settings.onlineAI;
    this.settings = savedSettings !== null ? AppSettings.fromJsonText(savedSettings) : new AppSettings();
    this.reloadLocalization();

    /* Load upstream pinyin.tsv for homophone correction */
    const pinyinRaw = this.fs.readRawText('pinyin.tsv');
    if (pinyinRaw !== null) {
      const count = PinyinTable.loadTsv(pinyinRaw);
      Log.d(`init: loaded ${count} pinyin entries`);
    }

    this.store = new SessionStore(this.fs, true);
    this.vocabulary = new Vocabulary(
      this.fs.readText(this.fs.vocabularyPath()),
      (json: string): void => {
        this.fs.writeAtomic(this.fs.vocabularyPath(), json);
      }
    );

    this.ling = new LingClient(this.keyStore, this.transport, () => Providers.configFrom(this.settings));
    this.translator = new Translator(this.ling, this.transport);
    this.translator.googleOff = this.settings.customOnly;

    this.notes = new NotesEngine(this.ling, this.store);
    this.fixes = new LiveFixes(this.store, this.vocabulary, this.settings);
    this.translator.fixContext = (text: string) => this.fixes.context(text);
    this.translator.onFixes = (text: string, edits) => this.fixes.received(text, edits);

    this.voiceprints = new NativeVoiceprints(this.fs);
    this.speakers = new SpeakerTagger(this.voiceprints.available ? this.voiceprints : null);
    SpeakerLabels.voicesEnabled = this.settings.speakerVoices;
    this.namer = new SpeakerNamer(this.ling, this.store);

    this.listen = new ListenEngine(this.ling, this.translator, this.store, this.notes, this.settings);
    this.listen.speakers = this.speakers;
    this.listen.fixes = this.fixes;
    this.listen.onVoice = (id: string): void => this.namer.guess(id, false);
    this.listen.onWords = (): void => {
      if (this.endWatch !== null) {
        this.endWatch.heard(Date.now() / 1000.0);
      }
    };
    this.listen.onSaid = (text: string, lang: string): void => {
      this.speakAloud(text, lang).catch(() => {});
    };

    this.recorder = new MeetingRecorder();
    this.recorder.onFailure = (): void => {
      this.startError = Strings.L('录音保存异常，请检查剩余空间');
      if (this.listen.listening && this.stopping === null) {
        this.stopListening().catch(() => {});
      }
      this.notifyUi();
    };
    this.listen.encoder = async (pcm: Int16Array): Promise<Clip | null> => {
      const bytes = await native.encodeAac(pcm);
      if (bytes === null || bytes.byteLength < 8) return null;
      return new Clip(new Uint8Array(bytes), 'audio/aac');
    };
    this.keepAlive = new BackgroundKeepAlive(context);
    this.keepAlive.onCanceled = (): void => this.notifyUi();
    this.player = new AudioPlayerService();
    this.folderExport = new FolderExportService(context, this.fs, this.store, this.settings);
    this.floatingWindow = new FloatingSubtitleWindow();

    this.notes.finalDone = (id: string): void => {
      if (this.settings.exportOn) {
        this.folderExport.exportSessionToAuthorizedFolder(id).catch(() => {});
      }
      this.notifyUi();
    };

    /* Reactive change fan-in */
    this.store.onChange(() => this.notifyUi());
    this.ling.onChange(() => this.notifyUi());
    this.notes.onChange(() => this.notifyUi());
    this.fixes.onChange(() => this.notifyUi());
    this.vocabulary.onChange(() => this.notifyUi());
    this.listen.onChange(() => this.notifyUi());
    this.player.onChange(() => this.notifyUi());
    this.folderExport.onChange(() => this.notifyUi());

    /* Network watcher for 90-120 min classroom offline recovery */
    this.netMonitor.start(
      () => {
        if (!this.settings.onlineAI) return;
        this.ling.networkChanged().catch(() => {});
        this.listen.onNetworkRecovered().catch(() => {});
      },
      (online: boolean) => {
        this.networkOnline = online;
        this.listen.networkOnline = online;
        this.notifyUi();
      }
    );

    AppStorage.setOrCreate('cicadaRev', 0);
    AppStorage.setOrCreate('cicadaActiveTab', 0);
    AppStorage.setOrCreate('cicadaSelectedSessionId', '');
    Log.d(`init: Cicada HarmonyOS v${this.version} ready, sessions=${this.store.all().length}, voiceprints=${this.voiceprints.available}`);
  }

  attachWindowStage(stage: window.WindowStage): void {
    this.floatingWindow.attachWindowStage(stage);
  }

  reloadLocalization(): void {
    const uiLang = this.settings.uiLanguage === 'system'
      ? (AppSettings.systemLanguages()[0] ?? 'zh-Hans')
      : this.settings.uiLanguage;
    Strings.load(uiLang, (relPath: string): string | null => this.fs.readRawText(`lproj/${relPath}`));
  }

  saveSettings(): void {
    this.translator.googleOff = this.settings.customOnly;
    SpeakerLabels.voicesEnabled = this.settings.speakerVoices;
    this.reloadLocalization();
    this.fs.writeAtomic(this.fs.settingsPath(), JsonCodec.write(this.settings.toJson(), true, true));
    this.floatingWindow.setPrivacy(this.settings.showInCapture).catch(() => {});
    this.notifyUi();
  }

  notifyUi(): void {
    const now = Date.now();
    if (!this.foreground) return;
    if (!this.notifyPending && now - this.lastNotifyMs >= 32) {
      this.lastNotifyMs = now;
      this.rev++;
      AppStorage.setOrCreate('cicadaRev', this.rev);
      return;
    }
    if (this.notifyPending) return;
    this.notifyPending = true;
    setTimeout(() => {
      this.notifyPending = false;
      if (!this.foreground) return;
      this.lastNotifyMs = Date.now();
      this.rev++;
      AppStorage.setOrCreate('cicadaRev', this.rev);
    }, 32);
  }

  get useAI(): boolean {
    return this.settings.onlineAI && this.ling.canHear;
  }

  async startListening(kind: string = this.settings.source): Promise<boolean> {
    if (this.stopping !== null) return false;
    if (this.listen.listening) return true;
    this.startError = null;
    this.autoEndedNotice = null;
    this.micSilenced = false;
    this.settings.source = kind;
    this.saveSettings();

    const localOnly = !this.useAI;
    if (localOnly && !this.settings.recordAudio) {
      this.startError = Strings.L('请先开启保存录音，或配置并允许联网 AI');
      this.notifyUi();
      return false;
    }

    if (kind === 'mic') {
      const granted = await PermissionHelper.requestMicrophone(this.context);
      if (!granted) {
        this.startError = Strings.L('需要麦克风权限才能开始听，请在系统设置中开启');
        this.notifyUi();
        return false;
      }
    }

    let source: AudioSource;
    if (kind === 'playback') {
      const sysCap = new SystemAudioCapture();
      sysCap.onEnded = (reason: string | null): void => {
        if (reason === 'canceled') {
          this.startError = Strings.L('已取消系统音频采集授权，可切换为「面对面 / 麦克风」模式');
        } else if (reason !== null) {
          this.startError = Strings.L('系统内部音频采集已停止（通话或受版权保护应用可能禁止内录），可切换为麦克风模式');
        }
        this.stopListening().catch(() => {});
      };
      source = sysCap;
    } else {
      const micCap = new MicAudioCapture();
      micCap.onSilencedChange = (silenced: boolean): void => {
        this.micSilenced = silenced;
        this.notifyUi();
      };
      micCap.onEnded = (_reason: string | null): void => {
        this.startError = Strings.L('麦克风采集已中断，请手动重新开始');
        this.stopListening().catch(() => {});
      };
      source = micCap;
    }

    let createdSessionId: string | null = null;
    try {
      if (!await this.keepAlive.start()) this.notifyUi();
      const session = this.store.begin();
      createdSessionId = session.id;
      let tap: ((pcm: Int16Array) => void) | null = null;
      if (this.settings.recordAudio) {
        const wavPath = this.store.audioWavPath(session.id);
        if (!this.recorder.start(wavPath, this.store.audioM4aPath(session.id))) {
          this.startError = Strings.L('录音保存异常，请检查剩余空间');
          throw new Error('recording_unavailable');
        }
        tap = (pcm: Int16Array): void => this.recorder.write(pcm);
      }
      await this.listen.start(source, kind, session.id, tap, localOnly);

      const watchCfg = new MeetingEndConfig(
        silenceModeOf(this.settings.silenceEnd),
        this.settings.silenceMinutes * 60.0,
        60.0
      );
      this.endWatch = localOnly ? null : new MeetingEndWatch(watchCfg, Date.now() / 1000.0);
      this.startTimers();
      if (!localOnly && this.settings.overlay && kind !== 'playback') {
        this.floatingWindow.show(this.settings.showInCapture).catch(() => {});
      }
      this.notifyUi();
      return true;
    } catch (err) {
      Log.d(`listen: startListening failed ${err instanceof Error ? err.message : 'err'}`);
      this.listen.tap = null;
      await this.recorder.stop();
      if (createdSessionId !== null) {
        this.store.end(createdSessionId);
      }
      await this.keepAlive.stop();
      this.startError = this.startError ?? (kind === 'playback'
        ? Strings.L('系统内部音频采集未能启动，可切换为「面对面 / 麦克风」模式')
        : Strings.L('无法启动麦克风采集，请检查权限或是否被其他应用占用'));
      this.notifyUi();
      return false;
    }
  }

  stopListening(): Promise<string | null> {
    if (this.stopping !== null) return this.stopping;
    const pending = this.finishListening().finally(() => {
      this.stopping = null;
    });
    this.stopping = pending;
    return pending;
  }

  private async finishListening(): Promise<string | null> {
    this.stopTimers();
    this.endWatch = null;
    this.player.stopTts();
    const id = this.listen.sessionId;
    this.listen.tap = null;
    const savedAudio = this.recorder.stop();
    if (this.listen.listening) {
      const session = id !== null ? this.store.get(id) : null;
      const endedAtMs = session !== null && this.listen.sourceKind !== 'file'
        ? session.startedAtMs + Math.round(this.listen.heardSeconds * 1000) : null;
      await this.listen.stop(endedAtMs, savedAudio);
    } else {
      await savedAudio;
    }
    if (id !== null) {
      if (!this.listen.localOnly) this.namer.guess(id, true);
      this.store.update(id, (s: Session) => {
        s.importing = null;
      });
      if (!this.notes.settling(id) && this.settings.exportOn) {
        this.folderExport.exportSessionToAuthorizedFolder(id).catch(() => {});
      }
    }
    await this.keepAlive.stop();
    await this.floatingWindow.hide();
    this.importStatus.active = false;
    this.notifyUi();
    return id;
  }

  keepListeningOnCountdown(): void {
    if (this.endWatch !== null) {
      this.endWatch.keepGoing(Date.now() / 1000.0);
      this.notifyUi();
    }
  }

  async toggleFloatingWindow(): Promise<void> {
    if (this.floatingWindow.visible) {
      await this.floatingWindow.hide();
    } else {
      await this.floatingWindow.show(this.settings.showInCapture);
    }
    this.notifyUi();
  }

  private foreground: boolean = true;

  setForeground(active: boolean): void {
    this.foreground = active;
    this.listen.meterVisible = active;
    this.listen.deferVoiceprints = !active;
    this.updateClock();
    if (active) this.notifyUi();
  }

  private updateClock(): void {
    if (this.liveClockTimer !== null) {
      clearInterval(this.liveClockTimer);
      this.liveClockTimer = null;
    }
    if (this.foreground && this.listen.listening && this.stopping === null) {
      this.liveClockTimer = setInterval(() => this.notifyUi(), 500) as number;
    }
  }

  private startTimers(): void {
    this.stopTimers();
    this.updateClock();
    if (this.endWatch === null) return;
    const tick = (): void => {
      if (!this.listen.listening || this.endWatch === null || this.importStatus.active) return;
      const now = Date.now();
      if (this.listen.offlinePendingCount > 0 || this.listen.problem !== null || this.micSilenced) {
        if (this.settings.onlineAI && this.listen.retryDue(now)) {
          this.listen.onNetworkRecovered().catch(() => {});
        }
        this.endWatch.heard(now / 1000.0);
        return;
      }
      if (this.listen.pending > 0 || this.listen.holding || this.listen.saying) return;
      const id = this.listen.sessionId;
      const s = id !== null ? this.store.get(id) : null;
      const reason = this.endWatch.tick(now / 1000.0, s !== null && s.lines.length > 0);
      if (reason !== null) {
        this.autoEndedNotice = reason === MeetingEndReason.NobodySpoke
          ? Strings.L('长时间无人说话，已自动结束')
          : Strings.L('会议已自动结束');
        this.stopListening().catch(() => {});
      } else if (this.endWatch.pending !== null) {
        this.notifyUi();
      }
    };
    const schedule = (): void => {
      if (this.endWatch === null) return;
      const delay = this.endWatch.pending !== null ? 1000 : 5000;
      this.endTickTimer = setTimeout(() => {
        tick();
        schedule();
      }, delay) as number;
    };
    schedule();
  }

  private stopTimers(): void {
    if (this.liveClockTimer !== null) {
      clearInterval(this.liveClockTimer);
      this.liveClockTimer = null;
    }
    if (this.endTickTimer !== null) {
      clearTimeout(this.endTickTimer);
      this.endTickTimer = null;
    }
  }

  async speakAloud(text: string, langCode: string): Promise<void> {
    if (!this.settings.speakBack || text.trim().length === 0) return;
    this.listen.muted = true;
    this.notifyUi();
    try {
      const cfg = this.ling.config;
      const voiceId = VoiceCatalog.chosen(this.settings.speakVoices, langCode, cfg, this.ling.speaks, false);
      if (voiceId !== VoiceCatalog.PHONE && this.ling.speaks) {
        try {
          const cleanVoice = voiceId.startsWith(VoiceCatalog.MING)
            ? voiceId.substring(VoiceCatalog.MING.length)
            : (voiceId.startsWith(VoiceCatalog.CLOUD) ? voiceId.substring(VoiceCatalog.CLOUD.length) : voiceId);
          const pcm = await this.ling.speech(text, cleanVoice, VoiceCatalog.mingLanguage(langCode));
          if (pcm.length > 0) {
            await this.player.playPcm24k(pcm);
            return;
          }
        } catch (_e) {
          Log.d('speak: cloud TTS failed, falling back to device TTS');
        }
      }
      await this.player.speakDeviceTts(text, langCode);
      await new Promise<void>((resolve: () => void) => setTimeout(resolve, Math.min(6000, Math.max(1500, text.length * 120))));
    } finally {
      setTimeout(() => {
        this.listen.muted = false;
        this.notifyUi();
      }, 400);
    }
  }

  async pickAndImportAudio(): Promise<string | null> {
    if (this.listen.listening || this.stopping !== null) return null;
    try {
      const docPicker = new picker.DocumentViewPicker(this.context);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['.wav', '.m4a', '.mp3', '.aac', '.mp4', '.flac', '.ogg'];
      const uris = await docPicker.select(opts);
      if (uris.length === 0) return null;
      return await this.importAudioUri(uris[0]);
    } catch (err) {
      Log.d(`import: picker failed ${err instanceof Error ? err.message : 'err'}`);
      return null;
    }
  }

  async importAudioUri(uri: string): Promise<string | null> {
    if (this.listen.listening || this.stopping !== null) return null;
    if (!this.useAI) {
      this.startError = Strings.L('请先允许联网 AI 并配置可用的 Key');
      this.notifyUi();
      return null;
    }
    let f: fileIo.File | null = null;
    try {
      f = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      const stat = fileIo.statSync(f.fd);
      const decodedName = decodeURIComponent(uri);
      const fileName = decodedName.substring(decodedName.lastIndexOf('/') + 1);
      const lower = fileName.toLowerCase();

      let pcm: Int16Array;
      if (lower.endsWith('.wav')) {
        const buf = new ArrayBuffer(stat.size);
        const len = fileIo.readSync(f.fd, buf);
        pcm = Wav.read(new Uint8Array(buf, 0, len));
      } else {
        const ab = await native.decodeAudioFileToPcm16k(f.fd, stat.size);
        if (ab.byteLength < 2) {
          this.importStatus.error = Strings.L('不支持或无法解码该音频文件');
          this.notifyUi();
          return null;
        }
        pcm = new Int16Array(ab);
      }

      if (this.listen.listening || this.stopping !== null || !this.useAI) return null;
      const session = this.store.begin();
      session.sourceFile = fileName;
      session.sourcePath = uri;
      session.importing = true;
      /* Persist copy of normalized 16kHz WAV for playback & future re-transcription */
      const wavPath = this.store.audioWavPath(session.id);
      if (this.fs.writeBytes(wavPath, Wav.bytes(pcm, SAMPLE_RATE))) {
        session.hasAudio = true;
      }
      this.store.flush();

      return await this.runPcmTranscription(session.id, fileName, pcm);
    } catch (err) {
      Log.d(`import: failed ${err instanceof Error ? err.message : 'err'}`);
      this.importStatus.error = Strings.L('读取音频文件失败');
      this.notifyUi();
      return null;
    } finally {
      if (f !== null) {
        try { fileIo.closeSync(f); } catch (_e) {}
      }
    }
  }

  async retranscribeSession(sessionId: string): Promise<boolean> {
    if (this.listen.listening) return false;
    if (!this.useAI) {
      this.startError = Strings.L('请先允许联网 AI 并配置可用的 Key');
      this.notifyUi();
      return false;
    }
    const audioPath = this.store.existingAudioPath(sessionId);
    if (audioPath === null) return false;

    let pcm: Int16Array;
    if (audioPath.toLowerCase().endsWith('.wav')) {
      const raw = this.fs.readBytes(audioPath);
      if (raw === null) return false;
      pcm = Wav.read(raw);
    } else {
      let f: fileIo.File | null = null;
      try {
        f = fileIo.openSync(audioPath, fileIo.OpenMode.READ_ONLY);
        const stat = fileIo.statSync(f.fd);
        const ab = await native.decodeAudioFileToPcm16k(f.fd, stat.size);
        if (ab.byteLength < 2) return false;
        pcm = new Int16Array(ab);
      } finally {
        if (f !== null) {
          try { fileIo.closeSync(f); } catch (_e) {}
        }
      }
    }

    const s = this.store.get(sessionId);
    if (s === null || pcm.length === 0 || this.listen.listening || this.stopping !== null || !this.useAI) return false;
    const copy = this.store.begin();
    copy.sourceFile = SessionStore.displayTitle(s);
    copy.importing = true;
    this.store.flush();
    await this.runPcmTranscription(copy.id, SessionStore.displayTitle(s), pcm);
    return true;
  }

  async playBundledSample(): Promise<string | null> {
    if (this.listen.listening || this.stopping !== null) return null;
    const raw = this.fs.readRawBytes('sample.wav');
    if (raw === null) return null;
    const session = this.store.begin();
    session.sourceFile = 'sample.wav';
    session.hasAudio = this.fs.writeBytes(this.store.audioWavPath(session.id), raw);
    session.title = Strings.L('离线示例 · 发布计划');
    session.lines = [
      new TranscriptLine('demo-1', 0, 'them', 'Okay, so where are we on the launch?', '发布进展如何？', 'en', 'zh-CN', 1),
      new TranscriptLine('demo-2', 2, 'them', 'Uh, I think we can ship March third, if design signs off by Friday.', '如果设计团队周五前确认，三月三日就能上线。', 'en', 'zh-CN', 2),
      new TranscriptLine('demo-3', 6.9, 'them', "Great, let's lock that in.", '好，就这么定了。', 'en', 'zh-CN', 1)
    ];
    session.notes = new MeetingNotes(session.title, Strings.L('计划于 3 月 3 日发布，前提是设计团队在周五前确认。'),
      [], [], [new NoteItem(Strings.L('周五前确认设计稿'), null, 1, 2)], [], 3, true, Date.now());
    this.store.end(session.id, session.startedAtMs + Math.round(Wav.read(raw).length * 1000 / SAMPLE_RATE));
    return session.id;
  }

  private async runPcmTranscription(sessionId: string, fileName: string, pcm: Int16Array): Promise<string> {
    this.importStatus.active = true;
    this.importStatus.fileName = fileName;
    this.importStatus.doneSec = 0;
    this.importStatus.totalSec = pcm.length / SAMPLE_RATE;
    this.importStatus.sessionId = sessionId;
    this.importStatus.error = null;
    this.notifyUi();

    const src = new PcmPlaybackImportSource(pcm, (done: number, total: number) => {
      this.importStatus.doneSec = done;
      this.importStatus.totalSec = total;
      this.notifyUi();
    });
    src.onEnded = (): void => {
      this.stopListening().catch(() => {});
    };
    await this.listen.start(src, 'file', sessionId);
    this.notifyUi();
    return sessionId;
  }

  copySessionMarkdown(s: Session): boolean {
    try {
      const md = TranscriptExport.markdown(s);
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, md);
      pasteboard.getSystemPasteboard().setDataSync(data);
      return true;
    } catch (_e) {
      return false;
    }
  }

  async openExternalUrl(url: string): Promise<boolean> {
    if (!url || url.trim().length === 0) return false;
    try {
      await this.context.openLink(url, { appLinkingOnly: false });
      return true;
    } catch (e1) {
      Log.d(`openExternalUrl: openLink failed (${e1 instanceof Error ? e1.message : 'err'}), trying startAbility`);
      try {
        await this.context.startAbility({
          action: 'ohos.want.action.viewData',
          entities: ['entity.system.browsable'],
          uri: url
        });
        return true;
      } catch (e2) {
        Log.d(`openExternalUrl: startAbility failed (${e2 instanceof Error ? e2.message : 'err'})`);
        return false;
      }
    }
  }

  async shutdown(): Promise<void> {
    this.stopTimers();
    if (this.listen.listening || this.stopping !== null) {
      await this.stopListening();
    }
    await this.player.stopPlayback();
    await this.floatingWindow.destroy();
    this.netMonitor.stop();
    this.store.flush();
    this.voiceprints.release();
  }
}
