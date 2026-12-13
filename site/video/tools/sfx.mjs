// Synthesized placeholder sound for the promo film: every effect is made here from sines and filtered noise (no
// samples, no licences) and placed on the frame where it happens in the picture. Writes a 48 kHz stereo WAV.
//   node tools/sfx.mjs out/sound/promo-zh-sfx.wav
// Shot starts must match src/promo/PromoFilm.tsx (S2's own timeline starts 12 frames in).
import {writeFileSync, mkdirSync} from 'node:fs';
import path from 'node:path';

const FPS = 30, SR = 48000, FRAMES = 1462;
const N = Math.ceil((FRAMES / FPS + 1.5) * SR);
const L = new Float32Array(N), R = new Float32Array(N);
let seed = 7;
const rnd = () => ((seed = (seed * 16807) % 2147483647) / 2147483647) * 2 - 1;
const S = {s1: 0, s2: 288 - 12, s3: 526, s4: 698, s5: 944, s6: 1124, s7: 1248};

/** Mix a mono buffer in at a frame, with gain (linear) and pan (-1 left … 1 right). */
const put = (frame, buf, gain = 1, pan = 0) => {
  const i0 = Math.round((frame / FPS) * SR), gl = gain * Math.cos((pan + 1) * Math.PI / 4), gr = gain * Math.sin((pan + 1) * Math.PI / 4);
  for (let i = 0; i < buf.length && i0 + i < N; i++) { L[i0 + i] += buf[i] * gl; R[i0 + i] += buf[i] * gr; }
};
const len = s => Math.round(s * SR);
// one-pole filters
const lp = (x, fc) => { const a = Math.exp(-2 * Math.PI * fc / SR); let y = 0; return x.map(v => (y = (1 - a) * v + a * y)); };
const hp = (x, fc) => { const l = lp(x, fc); return x.map((v, i) => v - l[i]); };
const noise = n => Float32Array.from({length: n}, rnd);

// ── the sounds ──
/** UI click: a tiny bright tick with a little body. */
const click = (pitch = 1) => { const n = len(0.05); const b = new Float32Array(n);
  for (let i = 0; i < n; i++) { const t = i / SR; b[i] = Math.sin(2 * Math.PI * 2400 * pitch * t) * Math.exp(-t * 180) * 0.6 + Math.sin(2 * Math.PI * 900 * pitch * t) * Math.exp(-t * 90) * 0.35; }
  const nz = hp(noise(n), 3000); for (let i = 0; i < n; i++) b[i] = (b[i] + nz[i] * Math.exp(-i / SR * 400) * 0.5) * 0.55; return b; };
/** Soft tick for things that settle into place. */
const tick = (hz = 1700, d = 0.08) => { const n = len(d); return Float32Array.from({length: n}, (_, i) => { const t = i / SR; return Math.sin(2 * Math.PI * hz * t) * Math.exp(-t * 55) * Math.min(1, t * 2000); }); };
/** Air whoosh: noise through a lowpass that opens and closes; `up` makes it rise. */
const whoosh = (d = 0.45, lo = 300, hi = 2600, peak = 0.55) => { const n = len(d), x = noise(n), b = new Float32Array(n); let y = 0, y2 = 0;
  for (let i = 0; i < n; i++) { const u = i / n, env = u < peak ? Math.sin(u / peak * Math.PI / 2) ** 2 : Math.cos((u - peak) / (1 - peak) * Math.PI / 2) ** 2;
    const fc = lo + (hi - lo) * env, a = Math.exp(-2 * Math.PI * fc / SR); y = (1 - a) * x[i] + a * y; y2 = (1 - a) * y + a * y2; b[i] = (y - y2 * 0.6) * env * 1.6; }
  return b; };
/** Low soft thud (something landing, a flap shutting). */
const thud = (hz = 90, d = 0.32, body = 0.5) => { const n = len(d), nz = lp(noise(n), 900); return Float32Array.from({length: n}, (_, i) => { const t = i / SR, f = hz * (1 + 0.8 * Math.exp(-t * 30));
  return Math.sin(2 * Math.PI * f * t) * Math.exp(-t * 14) * 0.9 + nz[i] * Math.exp(-t * 45) * body; }); };
/** Cardboard: a thud with papery noise. */
const card = (d = 0.4) => { const n = len(d), nz = lp(hp(noise(n), 500), 3500), th = thud(120, d, 0.2); return th.map((v, i) => v * 0.6 + nz[i] * Math.exp(-i / SR * 16) * 0.7); };
/** Card flick: a short papery snap. */
const flick = () => { const n = len(0.07), nz = hp(noise(n), 2200); return nz.map((v, i) => v * Math.exp(-i / SR * 70) * 0.8); };
/** Digital glitch: gated, bit-crushed buzz for `d` seconds. */
const glitch = (d = 0.8) => { const n = len(d), b = new Float32Array(n); let gate = 1, hold = 0, ph = 0, hz = 140;
  for (let i = 0; i < n; i++) { if (--hold <= 0) { gate = rnd() > -0.3 ? 1 : 0; hold = len(0.015 + Math.abs(rnd()) * 0.05); hz = 90 + Math.abs(rnd()) * 600; }
    ph += hz / SR; const sq = (ph % 1) < 0.5 ? 1 : -1, crushed = Math.round((sq * 0.5 + rnd() * 0.5) * 4) / 4; const env = Math.min(1, i / len(0.01)) * (1 - i / n) ** 0.7;
    b[i] = crushed * gate * env * 0.55; }
  return lp(b, 5000); };
/** X-ray scan: a bright sweeping hum. */
const scan = (d = 0.8) => { const n = len(d), nz = lp(noise(n), 4000); return Float32Array.from({length: n}, (_, i) => { const t = i / SR, u = i / n, env = Math.sin(u * Math.PI) ** 0.6;
  const f = 520 + 900 * u; return (Math.sin(2 * Math.PI * f * t) * 0.35 + Math.sin(2 * Math.PI * f * 1.5 * t) * 0.15 + nz[i] * 0.25) * env; }); };
/** A key on a keyboard. */
const key = () => { const n = len(0.045), nz = lp(hp(noise(n), 1500), 6000), p = 1 + rnd() * 0.08;
  return nz.map((v, i) => { const t = i / SR; return v * Math.exp(-t * 160) * 0.7 + Math.sin(2 * Math.PI * 1300 * p * t) * Math.exp(-t * 120) * 0.25; }); };
/** Metal clink (the padlock arriving, the shackle). */
const clink = (hz = 2600, d = 0.35) => { const n = len(d); return Float32Array.from({length: n}, (_, i) => { const t = i / SR;
  return (Math.sin(2 * Math.PI * hz * t) * 0.5 + Math.sin(2 * Math.PI * hz * 2.76 * t) * 0.25 + Math.sin(2 * Math.PI * hz * 5.4 * t) * 0.12) * Math.exp(-t * 18) * Math.min(1, t * 3000); }); };
/** The unlock: a latch and the shackle springing. */
const unlock = () => { const a = click(0.7), b = clink(3100, 0.5), n = len(0.6), o = new Float32Array(n);
  a.forEach((v, i) => (o[i] += v * 0.8)); const off = len(0.06); b.forEach((v, i) => off + i < n && (o[off + i] += v)); return o; };
/** Lock rattle: a few quick clinks. */
const rattle = () => { const n = len(0.6), o = new Float32Array(n);
  for (let k = 0; k < 5; k++) { const c = clink(1900 + k * 140, 0.12), off = len(k * 0.1); c.forEach((v, i) => off + i < n && (o[off + i] += v * (1 - k * 0.15) * 0.5)); } return o; };
/** A soft rising pop (the ZIP taken in by the badge, a chip lifting). */
const pop = (a = 420, b = 980, d = 0.14) => { const n = len(d); let ph = 0; return Float32Array.from({length: n}, (_, i) => { const u = i / n; ph += (a + (b - a) * u) / SR;
  return Math.sin(2 * Math.PI * ph) * Math.sin(u * Math.PI) ** 0.5 * (1 - u) * 0.9; }); };
/** Glassy shimmer: a few high partials fading in and out. */
const shimmer = (d = 0.9, base = 1320) => { const n = len(d), parts = [1, 1.5, 2, 2.67, 3]; return Float32Array.from({length: n}, (_, i) => { const t = i / SR, u = i / n;
  return parts.reduce((s, p, j) => s + Math.sin(2 * Math.PI * base * p * t + j) * Math.sin(Math.min(1, u * (1.5 + j * 0.4)) * Math.PI) * 0.12 / (j + 1), 0) * (1 - u); }); };
/** The brand hit: a warm bell chord with a soft low body. */
const chime = (d = 2.6) => { const n = len(d), notes = [523.25, 659.25, 783.99, 1046.5], o = new Float32Array(n);
  for (let i = 0; i < n; i++) { const t = i / SR; let s = 0;
    notes.forEach((f, j) => { s += (Math.sin(2 * Math.PI * f * t) + 0.3 * Math.sin(2 * Math.PI * f * 2.01 * t) * Math.exp(-t * 4)) * Math.exp(-t * (1.3 + j * 0.25)) * 0.16; });
    s += Math.sin(2 * Math.PI * 130.8 * t) * Math.exp(-t * 2.2) * 0.25; o[i] = s * Math.min(1, t * 400); }
  return o; };
/** A gentle data "swell" (the photo revealing its two parts). */
const swell = (d = 1.0) => { const n = len(d), nz = lp(noise(n), 1200); return Float32Array.from({length: n}, (_, i) => { const t = i / SR, u = i / n;
  return (Math.sin(2 * Math.PI * (180 + 120 * u) * t) * 0.3 + nz[i] * 0.4) * Math.sin(u * Math.PI) ** 2; }); };

// ── the cue sheet (film frames) ──
const s2 = f => S.s2 + f;   // shot 2's own timeline
// a very quiet bed under everything (so the gaps between effects aren't dead air): a slow, airy A-major pad
{ const n = Math.round((FRAMES / FPS) * SR), air = lp(noise(n), 700), notes = [110, 164.81, 220, 277.18, 329.63];
  const bed = Float32Array.from({length: n}, (_, i) => { const t = i / SR, fade = Math.min(1, t / 2.5) * Math.min(1, (FRAMES / FPS - t) / 3);
    const lfo = 0.75 + 0.25 * Math.sin(2 * Math.PI * t / 9);
    return (notes.reduce((a, f, j) => a + Math.sin(2 * Math.PI * f * t + j * 1.7) * (0.5 + 0.5 * Math.sin(2 * Math.PI * t / (5 + j * 1.3) + j)) / (j + 2), 0) * 0.5 + air[i] * 0.5) * lfo * fade; });
  put(0, lp(bed, 1400), 0.09); }
// S1: the photo
put(15, thud(80, 0.4, 0.35), 0.7);
put(40, swell(0.9), 0.35);
put(64, click(0.6), 0.5); put(66, whoosh(0.4, 400, 2200), 0.3, 0.2);
put(150, whoosh(0.9, 200, 1400, 0.4), 0.35, -0.3);
put(188, whoosh(0.35, 500, 3200, 0.6), 0.5, -0.1);
put(213, pop(500, 1100), 0.45); put(214, shimmer(0.7, 1568), 0.4);
put(258, whoosh(0.8, 250, 1200), 0.2);
// S2: the video that isn't one
put(s2(38), click(), 0.6, 0.2); put(s2(64), click(), 0.6, 0.3);
put(s2(66), whoosh(0.7, 300, 2800, 0.45), 0.5, 0.1);
put(s2(112), click(0.8), 0.55);
put(s2(118), glitch(0.75), 0.55);
put(s2(130), scan(0.85), 0.45);
put(s2(154), shimmer(0.8, 1175), 0.4);
put(s2(158), tick(1500), 0.3, 0.4);
put(s2(193), rattle(), 0.45, 0.2);
// S3: the password
put(S.s3 + 4, whoosh(0.8, 400, 3000, 0.5), 0.4);
put(S.s3 + 30, clink(2200, 0.4), 0.45);
for (let i = 0; i < 8; i++) put(S.s3 + 42 + i * 3, key(), 0.5, -0.1 + i * 0.02);
put(S.s3 + 72, click(), 0.6, 0.2);
put(S.s3 + 73, unlock(), 0.6);
put(S.s3 + 82, whoosh(0.4, 600, 2600, 0.4), 0.3);
put(S.s3 + 114, pop(380, 760, 0.16), 0.4, -0.3);
put(S.s3 + 128, whoosh(1.2, 220, 1800, 0.5), 0.45);
// S4: the unboxing (V3)
put(S.s4 + 4, card(0.5), 0.6);
put(S.s4 + 28, card(0.35), 0.4, -0.15); put(S.s4 + 30, whoosh(0.3, 500, 2400), 0.2);
put(S.s4 + 50, card(0.3), 0.35, 0.15);
for (let i = 0; i < 9; i++) put(S.s4 + 64 + i * 4, flick(), 0.45, -0.6 + i * 0.15);
put(S.s4 + 104, whoosh(0.9, 300, 1600, 0.5), 0.3);
put(S.s4 + 146, tick(1900), 0.4);
put(S.s4 + 150, whoosh(1.3, 200, 1500, 0.35), 0.4);
put(S.s4 + 172, thud(110, 0.3, 0.3), 0.25); put(S.s4 + 192, card(0.3), 0.25);
put(S.s4 + 206, click(), 0.55);
// S5: previews
put(S.s5 + 4, whoosh(0.6, 400, 2000, 0.5), 0.3, 0.3);
for (const f of [36, 86, 136]) put(S.s5 + f, click(), 0.55, 0.1);
// S6: both platforms
put(S.s6 + 20, click(), 0.55);
put(S.s6 + 30, whoosh(1.4, 200, 1800, 0.35), 0.45, -0.6);
put(S.s6 + 64, pop(600, 1000, 0.1), 0.35, -0.5); put(S.s6 + 70, pop(700, 1150, 0.1), 0.35, 0.5);
// S7: into the box, the brand
put(S.s7 + 0, whoosh(0.9, 250, 2200, 0.5), 0.45);
put(S.s7 + 38, thud(100, 0.25, 0.3), 0.35, -0.2); put(S.s7 + 42, thud(95, 0.25, 0.3), 0.35, 0.2);
put(S.s7 + 54, card(0.35), 0.5, -0.1); put(S.s7 + 62, card(0.4), 0.6, 0.1);
put(S.s7 + 68, shimmer(0.8, 1046), 0.3);
put(S.s7 + 92, whoosh(0.5, 400, 2000, 0.45), 0.3);
put(S.s7 + 114, chime(2.8), 0.7);
put(S.s7 + 145, pop(700, 1200, 0.1), 0.3); put(S.s7 + 151, whoosh(0.6, 800, 3000, 0.3), 0.15, 0.4);

// ── master: gentle tail fade, normalise to -3 dBFS peak, write 16-bit WAV ──
const end = Math.round((FRAMES / FPS) * SR);
let peak = 0; for (let i = 0; i < N; i++) { if (i > end - SR * 0.3) { const g = Math.max(0, (end - i) / (SR * 0.3)); L[i] *= g; R[i] *= g; } peak = Math.max(peak, Math.abs(L[i]), Math.abs(R[i])); }
const gain = 0.708 / peak, n = end;
const buf = Buffer.alloc(44 + n * 4);
buf.write('RIFF', 0); buf.writeUInt32LE(36 + n * 4, 4); buf.write('WAVEfmt ', 8); buf.writeUInt32LE(16, 16); buf.writeUInt16LE(1, 20); buf.writeUInt16LE(2, 22);
buf.writeUInt32LE(SR, 24); buf.writeUInt32LE(SR * 4, 28); buf.writeUInt16LE(4, 32); buf.writeUInt16LE(16, 34); buf.write('data', 36); buf.writeUInt32LE(n * 4, 40);
for (let i = 0; i < n; i++) { buf.writeInt16LE(Math.round(Math.max(-1, Math.min(1, L[i] * gain)) * 32767), 44 + i * 4); buf.writeInt16LE(Math.round(Math.max(-1, Math.min(1, R[i] * gain)) * 32767), 46 + i * 4); }
const out = process.argv[2] || 'out/sound/promo-zh-sfx.wav';
mkdirSync(path.dirname(out), {recursive: true});
writeFileSync(out, buf);
console.log('wrote', out, (n / SR).toFixed(2) + ' s', 'gain', gain.toFixed(2));
