/*
 * HarmonyOS NEXT HTTP transport (@kit.NetworkKit http) + live network connectivity watcher
 * (@kit.NetworkKit connection) for automatic recovery when Wi-Fi or cellular reconnects.
 */

import { BusinessError } from '@kit.BasicServicesKit';
import { connection, http } from '@kit.NetworkKit';
import { HttpResponse, HttpTransport } from '../core/LingClient';
import { Log, Utf8Codec } from '../core/Support';

export class HarmonyHttpTransport implements HttpTransport {
  allowed: () => boolean = (): boolean => false;

  async send(
    url: string,
    method: string,
    body: string | null,
    headers: Map<string, string>,
    timeoutMs: number,
    expectBinary: boolean = false
  ): Promise<HttpResponse> {
    if (!this.allowed()) throw new Error('online_ai_disabled');
    const client = http.createHttp();
    try {
      const hdrObj: Record<string, string> = {};
      headers.forEach((v: string, k: string) => {
        hdrObj[k] = v;
      });
      const reqMethod = method.toUpperCase() === 'GET' ? http.RequestMethod.GET : http.RequestMethod.POST;
      const options: http.HttpRequestOptions = {
        method: reqMethod,
        header: hdrObj,
        usingCache: false,
        usingProxy: true,
        connectTimeout: Math.min(timeoutMs, 10000),
        readTimeout: timeoutMs,
        expectDataType: expectBinary ? http.HttpDataType.ARRAY_BUFFER : http.HttpDataType.STRING
      };
      if (body !== null) {
        options.extraData = body;
      }
      let res: http.HttpResponse;
      try {
        res = await client.request(url, options);
      } catch (err) {
        const be = err as BusinessError;
        Log.d(`http: request failed code=${be.code ?? 'err'}`);
        throw new Error(`HTTP error ${be.code ?? 'unknown'}`);
      }
      const status = res.responseCode;
      let retryAfter: string | null = null;
      let contentType = 'application/json';

      if (res.header !== undefined && res.header !== null) {
        const hdrRecord = res.header as Record<string, Object>;
        const keys = Object.keys(hdrRecord);
        for (let i = 0; i < keys.length; i++) {
          const k = keys[i];
          const kl = k.toLowerCase();
          if (kl === 'retry-after') {
            retryAfter = String(hdrRecord[k]);
          } else if (kl === 'content-type') {
            contentType = String(hdrRecord[k]);
          }
        }
      }

      if (res.result instanceof ArrayBuffer) {
        const bytes = new Uint8Array(res.result);
        const text = expectBinary ? '' : Utf8Codec.decode(bytes);
        return new HttpResponse(status, text, retryAfter, contentType, bytes);
      }
      const textBody = typeof res.result === 'string' ? res.result : String(res.result ?? '');
      return new HttpResponse(status, textBody, retryAfter, contentType, null);
    } finally {
      client.destroy();
    }
  }
}

export class NetworkMonitor {
  private netCon: connection.NetConnection | null = null;
  online: boolean = true;
  private onRecover: (() => void) | null = null;
  private onStatusChange: ((online: boolean) => void) | null = null;

  start(onRecover: () => void, onStatusChange: (online: boolean) => void): void {
    this.onRecover = onRecover;
    this.onStatusChange = onStatusChange;
    try {
      const con = connection.createNetConnection();
      this.netCon = con;
      con.register((err) => {
        if (err) {
          Log.d(`net: register failed ${err.code}`);
        }
      });
      con.on('netAvailable', () => {
        const wasOffline = !this.online;
        this.online = true;
        Log.d('net: available');
        if (this.onStatusChange !== null) this.onStatusChange(true);
        if (wasOffline && this.onRecover !== null) this.onRecover();
      });
      con.on('netLost', () => {
        this.online = false;
        Log.d('net: lost');
        if (this.onStatusChange !== null) this.onStatusChange(false);
      });
      con.on('netUnavailable', () => {
        this.online = false;
        if (this.onStatusChange !== null) this.onStatusChange(false);
      });
    } catch (_e) {
      Log.d('net: monitor unavailable');
    }
  }

  stop(): void {
    if (this.netCon !== null) {
      try {
        this.netCon.unregister(() => {});
      } catch (_e) {}
      this.netCon = null;
    }
  }
}
