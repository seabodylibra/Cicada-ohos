/* SPDX-License-Identifier: Apache-2.0 */
export interface LineFix { from: string; to: string; ask?: boolean; off?: boolean; user?: boolean; }
export interface TranscriptLine { id?: string; t: number; speaker: string; src: string; dst?: string; srcLang?: string; dstLang?: string; voice?: number; via?: string; fixes?: LineFix[]; }
export function wavHeader(bytes: number,rate: number=16000): ArrayBuffer{
  if(!Number.isSafeInteger(bytes)||bytes<0||bytes%2!==0||bytes>0xffffffff-36||!Number.isInteger(rate)||rate<1||rate>192000) throw new Error("invalid PCM format");
  const b=new ArrayBuffer(44);const v=new DataView(b);
  v.setUint32(0,0x52494646);v.setUint32(4,36+bytes,true);v.setUint32(8,0x57415645);v.setUint32(12,0x666d7420);
  v.setUint32(16,16,true);v.setUint16(20,1,true);v.setUint16(22,1,true);v.setUint32(24,rate,true);v.setUint32(28,rate*2,true);
  v.setUint16(32,2,true);v.setUint16(34,16,true);v.setUint32(36,0x64617461);v.setUint32(40,bytes,true);return b;
}
export function wav(pcm: ArrayBuffer): ArrayBuffer{
  const out=new Uint8Array(44+pcm.byteLength);out.set(new Uint8Array(wavHeader(pcm.byteLength)));out.set(new Uint8Array(pcm),44);return out.buffer;
}
export function clock(t: number): string{
  if(!Number.isFinite(t))throw new Error("invalid timestamp");
  const ms=Math.round(Math.max(0,t)*1000);
  return String(Math.floor(ms/3600000)).padStart(2,"0")+":"+String(Math.floor(ms/60000)%60).padStart(2,"0")+":"+String(Math.floor(ms/1000)%60).padStart(2,"0")+","+String(ms%1000).padStart(3,"0");
}
export function shown(line: TranscriptLine): string{
  let text=line.src;const fixes=line.fixes??[];
  const ordered=fixes.filter(f=>f.user!==true).concat(fixes.filter(f=>f.user===true));
  for(const f of ordered){
    if(f.ask===true||f.off===true||!f.from)continue;
    let index=-1;let start=0;
    while(start<text.length){
      const at=text.indexOf(f.from,start);if(at<0)break;
      const end=at+f.from.length;
      if(!(/[A-Za-z0-9]/.test(f.from[0])&&at>0&&/[A-Za-z0-9]/.test(text[at-1]))&&!(/[A-Za-z0-9]/.test(f.from[f.from.length-1])&&end<text.length&&/[A-Za-z0-9]/.test(text[end]))){index=at;break;}
      start=at+1;
    }
    if(index<0)index=text.indexOf(f.from);
    if(index>=0)text=text.substring(0,index)+f.to+text.substring(index+f.from.length);
  }
  return text;
}
export function srt(lines: TranscriptLine[],interpretingLabel: string="同传"): string{
  let out="";
  for(let i=0;i<lines.length;i++){
    const l=lines[i];const next=i+1<lines.length?lines[i+1].t:l.t+4;
    const end=Math.max(l.t+1,Math.min(next,l.t+8));const src=shown(l);
    out+=(i+1)+"\n"+clock(l.t)+" --> "+clock(end)+"\n"+(l.speaker==="me"?"["+interpretingLabel+"] ":"")+src+"\n";
    if(l.dst&&l.dst!==src)out+=l.dst+"\n";
    out+="\n";
  }return out;
}
