export const encodeAac: (pcm: Int16Array) => Promise<ArrayBuffer | null>;
export const openAac: (fd: number) => Object | null;
export const writeAac: (session: Object, pcm: Int16Array) => boolean;
export const finishAac: (session: Object, fd: number) => Promise<number>;

export interface ScreenAudioStatus {
  state: number;
  error: number;
  running: boolean;
}

export const voiceprintLoad: (path: string) => number;
export const voiceprintDims: (handle: number) => number;
export const voiceprintFree: (handle: number) => void;
export const voiceprintEmbedAsync: (handle: number, pcmInt16: Int16Array | ArrayBuffer) => Promise<Float32Array | null>;

export const screenAudioStart: (sampleRate?: number, channels?: number) => number;
export const screenAudioStop: () => void;
export const screenAudioState: () => ScreenAudioStatus;
export const screenAudioDrain: () => ArrayBuffer;

export const decodeAudioFileToPcm16k: (fd: number, fileSize: number) => Promise<ArrayBuffer>;
