import test from 'node:test';
import assert from 'node:assert/strict';
import { wav, wavHeader, clock, shown, srt } from '../entry/src/main/ets/core/AudioFormat.ts';
test('WAV PCM16 LE, mono, 16k and payload', () => {
 const pcm = Uint8Array.from([0,0,255,127,0,128]);
 const b = new Uint8Array(wav(pcm.buffer)); const d = new DataView(b.buffer);
 assert.equal(b.length,50); assert.equal(d.getUint32(4,true),42);
 assert.equal(d.getUint32(24,true),16000); assert.equal(d.getUint32(40,true),6);
 assert.deepEqual(b.slice(44),pcm); assert.throws(()=>wavHeader(3));
});
test('long timestamp and upstream bilingual SRT', () => {
 assert.equal(clock(3661.234),'01:01:01,234');
 assert.equal(srt([{t:10,speaker:'them',src:'we should ship it now',dst:'我们现在就该发布'},{t:15,speaker:'me',src:'好的',dst:'OK'}]),'1\n00:00:10,000 --> 00:00:15,000\nwe should ship it now\n我们现在就该发布\n\n2\n00:00:15,000 --> 00:00:19,000\n[同传] 好的\nOK\n\n');
});
test('accepted corrections only, user fixes last', () => {
 assert.equal(shown({src:'cat catalog',fixes:[{from:'cat',to:'dog',ask:true},{from:'catalog',to:'index',off:true},{from:'cat',to:'bird',user:true}]}),'bird catalog');
});
