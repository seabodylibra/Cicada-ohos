/*
 * HarmonyOS NEXT filesystem storage backend using @kit.CoreFileKit (fileIo)
 * with atomic writes (.tmp + rename), directory traversal, and rawfile extraction.
 */

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { StorageBackend } from '../core/SessionStore';
import { Log, Utf8Codec } from '../core/Support';

export class HarmonyFileSystem implements StorageBackend {
  readonly rootDir: string;
  private readonly context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.rootDir = `${context.filesDir}/Cicada`;
    this.ensureDir(this.rootDir);
    this.ensureDir(this.sessionsRoot());
  }

  sessionsRoot(): string {
    return `${this.rootDir}/Sessions`;
  }

  settingsPath(): string {
    return `${this.rootDir}/settings.json`;
  }

  vocabularyPath(): string {
    return `${this.rootDir}/vocabulary.json`;
  }

  folderExportIndexPath(): string {
    return `${this.rootDir}/FolderExport.json`;
  }

  modelsDir(): string {
    return `${this.rootDir}/models`;
  }

  ensureDir(dirPath: string): void {
    try {
      if (!fileIo.accessSync(dirPath)) {
        fileIo.mkdirSync(dirPath, true);
      }
    } catch (_e) {
      try {
        fileIo.mkdirSync(dirPath, true);
      } catch (_e2) {
        // Directory may already exist
      }
    }
  }

  exists(path: string): boolean {
    try {
      return fileIo.accessSync(path);
    } catch (_e) {
      return false;
    }
  }

  listSessionDirs(): string[] {
    const root = this.sessionsRoot();
    this.ensureDir(root);
    try {
      const names = fileIo.listFileSync(root);
      const out: string[] = [];
      for (let i = 0; i < names.length; i++) {
        const full = `${root}/${names[i]}`;
        try {
          if (fileIo.statSync(full).isDirectory()) {
            out.push(full);
          }
        } catch (_e) {
          // skip unreadable entry
        }
      }
      return out;
    } catch (_e) {
      return [];
    }
  }

  readText(path: string): string | null {
    try {
      if (!fileIo.accessSync(path)) {
        return null;
      }
      return fileIo.readTextSync(path);
    } catch (_e) {
      return null;
    }
  }

  readBytes(path: string): Uint8Array | null {
    let f: fileIo.File | null = null;
    try {
      const stat = fileIo.statSync(path);
      if (stat.size <= 0) return new Uint8Array(0);
      f = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      const buf = new ArrayBuffer(stat.size);
      const readLen = fileIo.readSync(f.fd, buf);
      return new Uint8Array(buf, 0, readLen);
    } catch (_e) {
      return null;
    } finally {
      if (f !== null) {
        try { fileIo.closeSync(f); } catch (_e) {}
      }
    }
  }

  writeBytes(path: string, data: Uint8Array): boolean {
    const slash = path.lastIndexOf('/');
    if (slash > 0) {
      this.ensureDir(path.substring(0, slash));
    }
    let f: fileIo.File | null = null;
    try {
      f = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      const slice = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
      fileIo.writeSync(f.fd, slice);
      return true;
    } catch (_e) {
      Log.d(`fs: writeBytes failed for ${path}`);
      return false;
    } finally {
      if (f !== null) {
        try { fileIo.closeSync(f); } catch (_e) {}
      }
    }
  }

  writeAtomic(path: string, content: string): boolean {
    const slash = path.lastIndexOf('/');
    if (slash > 0) {
      this.ensureDir(path.substring(0, slash));
    }
    const tmp = `${path}.tmp`;
    const bytes = Utf8Codec.encode(content);
    if (!this.writeBytes(tmp, bytes)) {
      return false;
    }
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (_e) {
      // target may not exist yet
    }
    try {
      fileIo.renameSync(tmp, path);
      return true;
    } catch (_e) {
      return this.writeBytes(path, bytes);
    }
  }

  deleteDir(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        fileIo.rmdirSync(path);
      }
    } catch (_e) {
      Log.d(`fs: deleteDir failed for ${path}`);
    }
  }

  readRawText(rawPath: string): string | null {
    try {
      const bytes = this.context.resourceManager.getRawFileContentSync(rawPath);
      return Utf8Codec.decode(bytes);
    } catch (_e) {
      return null;
    }
  }

  readRawBytes(rawPath: string): Uint8Array | null {
    try {
      return this.context.resourceManager.getRawFileContentSync(rawPath);
    } catch (_e) {
      return null;
    }
  }

  extractRawFileIfMissing(rawPath: string, targetPath: string): string | null {
    try {
      const rawBytes = this.context.resourceManager.getRawFileContentSync(rawPath);
      if (this.exists(targetPath)) {
        const st = fileIo.statSync(targetPath);
        if (st.size === rawBytes.byteLength) {
          return targetPath;
        }
      }
      if (this.writeBytes(targetPath, rawBytes)) {
        return targetPath;
      }
      return null;
    } catch (_e) {
      Log.d(`fs: rawfile missing ${rawPath}`);
      return null;
    }
  }
}
