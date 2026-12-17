/*
 * User-authorized Markdown export & Obsidian Vault integration on HarmonyOS NEXT:
 * - Mode 1 ('folder'): DocumentViewPicker(DocumentSelectMode.FOLDER) + fileShare.persistPermission / activatePermission
 *   (ideal for Obsidian Vault folders on tablets / 2-in-1 / devices supporting persistent folder grants).
 * - Mode 2 ('download'): DocumentViewPicker.save(DocumentSaveMode.DOWNLOAD) granting a persistent app folder
 *   inside Download/<bundleName>/ on ALL HarmonyOS NEXT phones (zero restricted ACL needed; point Obsidian or
 *   Syncthing / Huawei Drive at Download/com.wquguru.cicada/).
 * - One-tap manual export (.md / .srt / .docx) anywhere via DocumentViewPicker.save().
 */

import { common } from '@kit.AbilityKit';
import { fileIo, fileShare, fileUri, picker } from '@kit.CoreFileKit';
import { TranscriptExport } from '../core/Export';
import { FolderExportFormat, FolderExportIndex } from '../core/FolderExport';
import { Session } from '../core/Models';
import { SessionStore } from '../core/SessionStore';
import { AppSettings } from '../core/Settings';
import { Log, Utf8Codec } from '../core/Support';
import { HarmonyFileSystem } from './HarmonyFileSystem';

export class FolderPickResult {
  readonly ok: boolean;
  readonly uri: string;
  readonly displayName: string;
  readonly mode: string;
  readonly message: string;

  constructor(ok: boolean, uri: string, displayName: string, mode: string, message: string) {
    this.ok = ok;
    this.uri = uri;
    this.displayName = displayName;
    this.mode = mode;
    this.message = message;
  }
}

export class FolderExportService {
  private readonly context: common.UIAbilityContext;
  private readonly fs: HarmonyFileSystem;
  private readonly store: SessionStore;
  private readonly settings: AppSettings;
  private index: FolderExportIndex;

  lastError: string | null = null;
  private listeners: (() => void)[] = [];

  constructor(context: common.UIAbilityContext, fs: HarmonyFileSystem, store: SessionStore, settings: AppSettings) {
    this.context = context;
    this.fs = fs;
    this.store = store;
    this.settings = settings;
    const saved = fs.readText(fs.folderExportIndexPath());
    this.index = saved !== null ? FolderExportIndex.fromJsonText(saved) : new FolderExportIndex();
  }

  onChange(listener: () => void): void {
    this.listeners.push(listener);
  }

  private changed(): void {
    const snap = this.listeners.slice();
    for (let i = 0; i < snap.length; i++) snap[i]();
  }

  get lastFile(): string | null {
    return this.index.lastFile;
  }

  get lastAtMs(): number | null {
    return this.index.lastAtMs;
  }

  exportedFileFor(sessionId: string): string | null {
    return this.index.files.get(sessionId) ?? null;
  }

  unexportedCount(): number {
    const all = this.store.all();
    let n = 0;
    for (let i = 0; i < all.length; i++) {
      if (all[i].endedAtMs !== null && all[i].lines.length > 0 && !this.index.files.has(all[i].id)) {
        n++;
      }
    }
    return n;
  }

  private saveIndex(): void {
    this.fs.writeAtomic(this.fs.folderExportIndexPath(), this.index.toJsonText());
  }

  async pickAuthorizedFolder(): Promise<FolderPickResult> {
    try {
      const docPicker = new picker.DocumentViewPicker(this.context);
      const opts = new picker.DocumentSelectOptions();
      opts.selectMode = picker.DocumentSelectMode.FOLDER;
      const uris = await docPicker.select(opts);
      if (uris.length === 0) {
        return new FolderPickResult(false, '', '', 'folder', '已取消选择');
      }
      const folderUri = uris[0];
      try {
        const policy: fileShare.PolicyInfo = {
          uri: folderUri,
          operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
        };
        await fileShare.persistPermission([policy]);
      } catch (_e) {
        Log.d('folder export: persistPermission unavailable on this device; will use active session grant or Download mode');
      }
      const name = this.folderDisplayName(folderUri);
      this.settings.exportFolder = folderUri;
      this.settings.exportName = name;
      this.settings.exportMode = 'folder';
      this.settings.exportOn = true;
      this.index.folder = folderUri;
      this.saveIndex();
      this.lastError = null;
      this.changed();
      return new FolderPickResult(true, folderUri, name, 'folder', '已授权文件夹');
    } catch (err) {
      Log.d(`folder export: pick folder failed ${err instanceof Error ? err.message : 'err'}`);
      return new FolderPickResult(false, '', '', 'folder', '当前设备不支持直接持久授权任意文件夹，请使用「授权下载联动目录」');
    }
  }

  async authorizeDownloadFolder(): Promise<FolderPickResult> {
    try {
      const docPicker = new picker.DocumentViewPicker(this.context);
      const opts = new picker.DocumentSaveOptions();
      opts.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
      const uris = await docPicker.save(opts);
      if (uris.length === 0) {
        return new FolderPickResult(false, '', '', 'download', '已取消授权');
      }
      const folderUri = uris[0];
      const name = `Download/${this.context.abilityInfo.bundleName}`;
      this.settings.exportFolder = folderUri;
      this.settings.exportName = name;
      this.settings.exportMode = 'download';
      this.settings.exportOn = true;
      this.index.folder = folderUri;
      this.saveIndex();
      this.lastError = null;
      this.changed();
      return new FolderPickResult(true, folderUri, name, 'download', '已授权 Download 联动目录（可在 Obsidian 中直接打开）');
    } catch (err) {
      Log.d(`folder export: download mode authorize failed ${err instanceof Error ? err.message : 'err'}`);
      return new FolderPickResult(false, '', '', 'download', '授权失败，请重试');
    }
  }

  async exportSessionToAuthorizedFolder(sessionId: string): Promise<boolean> {
    if (!this.settings.exportOn || this.settings.exportFolder.length === 0) {
      return false;
    }
    const s = this.store.get(sessionId);
    if (s === null || s.lines.length === 0) {
      return false;
    }
    const folderUri = this.settings.exportFolder;
    if (this.settings.exportMode === 'folder') {
      try {
        const policy: fileShare.PolicyInfo = {
          uri: folderUri,
          operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
        };
        await fileShare.activatePermission([policy]);
      } catch (_e) {
        // Proceed with current grant if activatePermission is not needed
      }
    }

    try {
      const dirPath = new fileUri.FileUri(folderUri).path;
      const existing = this.index.files.get(sessionId);
      const stem = FolderExportFormat.stem(s);
      const fileName = existing !== undefined
        ? existing
        : FolderExportFormat.fileName(stem, (cand: string): boolean => {
            try {
              return fileIo.accessSync(`${dirPath}/${cand}`);
            } catch (_e) {
              return false;
            }
          });
      const targetPath = `${dirPath}/${fileName}`;
      const doc = FolderExportFormat.document(s);
      const bytes = Utf8Codec.encode(doc);

      let f: fileIo.File | null = null;
      try {
        f = fileIo.openSync(targetPath, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
        fileIo.writeSync(f.fd, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
      } finally {
        if (f !== null) {
          try { fileIo.closeSync(f); } catch (_e) {}
        }
      }

      this.index.files.set(sessionId, fileName);
      this.index.uris.set(sessionId, fileUri.getUriFromPath(targetPath));
      this.index.pending = this.index.pending.filter((id: string) => id !== sessionId);
      this.index.lastFile = fileName;
      this.index.lastAtMs = Date.now();
      this.lastError = null;
      this.saveIndex();
      this.changed();
      Log.d(`folder export: exported ${sessionId} -> ${fileName}`);
      return true;
    } catch (err) {
      this.lastError = '写入授权目录失败，请重新选择文件夹或使用 Download 联动目录';
      if (!this.index.pending.includes(sessionId)) {
        this.index.pending.push(sessionId);
        this.saveIndex();
      }
      Log.d(`folder export: write failed ${err instanceof Error ? err.message : 'err'}`);
      this.changed();
      return false;
    }
  }

  async exportAllSettled(): Promise<number> {
    const all = this.store.all();
    let count = 0;
    for (let i = 0; i < all.length; i++) {
      const s = all[i];
      if (s.endedAtMs !== null && s.lines.length > 0) {
        if (await this.exportSessionToAuthorizedFolder(s.id)) {
          count++;
        }
      }
    }
    return count;
  }

  async saveAudio(s: Session): Promise<boolean> {
    const path = this.store.existingAudioPath(s.id);
    if (path === null) return false;
    let input: fileIo.File | null = null;
    let output: fileIo.File | null = null;
    try {
      const ext = path.endsWith('.m4a') ? 'm4a' : (path.endsWith('.aac') ? 'aac' : 'wav');
      const opts = new picker.DocumentSaveOptions();
      opts.newFileNames = [TranscriptExport.fileName(s, ext)];
      opts.fileSuffixChoices = ['.' + ext];
      const dialog = new picker.DocumentViewPicker(this.context);
      const targets = await dialog.save(opts);
      if (targets.length === 0) return false;
      input = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      const size = fileIo.statSync(input.fd).size;
      if (size <= 44) return false;
      output = fileIo.openSync(targets[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      await fileIo.copyFile(input.fd, output.fd);
      return fileIo.statSync(output.fd).size === size;
    } catch (_e) {
      return false;
    } finally {
      if (output !== null) {
        try { fileIo.closeSync(output); } catch (_e) {}
      }
      if (input !== null) {
        try { fileIo.closeSync(input); } catch (_e) {}
      }
    }
  }

  async saveSingleFile(s: Session, format: string): Promise<boolean> {
    try {
      const docPicker = new picker.DocumentViewPicker(this.context);
      const opts = new picker.DocumentSaveOptions();
      const ext = format === 'srt' ? 'srt' : (format === 'docx' ? 'docx' : 'md');
      opts.newFileNames = [TranscriptExport.fileName(s, ext)];
      opts.fileSuffixChoices = [`.${ext}`];
      const uris = await docPicker.save(opts);
      if (uris.length === 0) return false;
      const targetUri = uris[0];
      const bytes = format === 'srt'
        ? Utf8Codec.encode(TranscriptExport.srt(s))
        : (format === 'docx'
            ? TranscriptExport.docx(s)
            : Utf8Codec.encode(FolderExportFormat.document(s)));

      let f: fileIo.File | null = null;
      try {
        f = fileIo.openSync(targetUri, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
        fileIo.writeSync(f.fd, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
      } finally {
        if (f !== null) {
          try { fileIo.closeSync(f); } catch (_e) {}
        }
      }
      Log.d(`export: saved single ${ext} file`);
      return true;
    } catch (err) {
      Log.d(`export: single file save failed ${err instanceof Error ? err.message : 'err'}`);
      return false;
    }
  }

  private folderDisplayName(uri: string): string {
    const decoded = decodeURIComponent(uri);
    const parts = decoded.split('/').filter((p: string) => p.length > 0);
    return parts.length > 0 ? parts[parts.length - 1] : uri;
  }
}
