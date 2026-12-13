// Tutorial film: "a video that is really a nested archive".
// Real Windows UI captures (capture/shoot.cjs → public/nested-zh) are textures in a lit 3D scene:
//   1 drop   — the .mp4 lands on a dark desk
//   2 x-ray  — a scan from the end of the file finds the hidden ZIP64
//   3 layers — the window splits into an exploded stack of archive layers
//   4 dive   — the camera flies through each layer; the breadcrumb grows
//   5 land   — extract all layers; the files rain into a folder
// 18 s at 30 fps, 1920×1080. Step starts for the page captions are in NESTED_STEPS.
import React from 'react';
import {AbsoluteFill, Easing, Img, interpolate, random, spring, staticFile, useCurrentFrame, useVideoConfig} from 'remotion';
import targets from '../public/nested-zh/targets.json';

export const NESTED_FRAMES = 540;
export const NESTED_STEPS = [0, 96, 196, 404];
/** Frame used as the poster image on the page (the exploded view). */
export const NESTED_POSTER = 280;

const FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'PingFang SC', 'Segoe UI', sans-serif";
const MONO = "ui-monospace, 'SF Mono', Menlo, monospace";
const ORANGE = '#FF6B47';
const W = 1920, H = 1080, P = 1200;           // stage and CSS perspective distance
const UI_W = 1600, UI_H = 975, S = 0.9;       // captured UI size (CSS px) and its world scale
const WIN_W = UI_W * S, WIN_H = UI_H * S;
const D = 1300;                                // spacing between archive layers along z

const ease = Easing.bezier(0.22, 1, 0.36, 1);
const inOut = Easing.bezier(0.65, 0, 0.35, 1);
const k = (f: number, a: number, b: number, e = ease) => interpolate(f, [a, b], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: e});
const mix = (a: number, b: number, t: number) => a + (b - a) * t;
const rad = (d: number) => (d * Math.PI) / 180;

/** Camera: look-at point (x,y,z), tilt (rx down, ry sideways), focal distance p, and a 2D zoom. */
type Cam = {x: number; y: number; z: number; rx: number; ry: number; p: number; zoom: number};
const BASE: Cam = {x: 0, y: 0, z: 0, rx: 0, ry: 0, p: P, zoom: 1};
const KEYS: [number, Partial<Cam>][] = [
  [0, {y: 170, z: 260, rx: 28, zoom: 1.2}], [80, {y: 230, z: 40, rx: 32, zoom: 1.3}],   // desk, looking down at the file
  [102, {rx: 5, zoom: 1}], [160, {rx: 3, zoom: 1}],                                       // x-ray strip, frontal
  [192, {rx: 6, ry: -8, zoom: 0.84}], [226, {rx: 6, ry: -8, zoom: 0.84}],               // window lands, slight tilt
  [264, {x: -40, y: 30, z: -D, rx: 12, ry: -56, p: 4200, zoom: 0.47}],                    // exploded side view of the stack
  [292, {x: -40, y: 30, z: -D, rx: 12, ry: -54, p: 4200, zoom: 0.47}],
  [314, {z: -30, rx: 4, ry: -6, zoom: 0.84}],                                             // back in front of the outer layer
  [338, {x: -50, z: -D - 30, rx: 4, ry: -6, zoom: 0.84}], [364, {x: -50, z: -D - 30, rx: 4, ry: -6, zoom: 0.84}], // dive 1 → payload.zip
  [390, {z: -2 * D - 30, rx: 5, ry: -8, zoom: 0.84}], [440, {z: -2 * D - 30, rx: 5, ry: -8, zoom: 0.84}],         // dive 2 → inner.7z
  [456, {x: -130, y: 350, z: -2 * D - 30, rx: 3, ry: -5, zoom: 2.1}], [476, {x: -130, y: 350, z: -2 * D - 30, rx: 3, ry: -5, zoom: 2.1}], // progress
  [504, {y: 120, z: -2 * D + 560, rx: 16, ry: -8, zoom: 0.9}], [540, {y: 130, z: -2 * D + 620, rx: 18, ry: -10, zoom: 0.88}], // pull back
];
const camAt = (f: number): Cam => {
  let i = 0;
  while (i < KEYS.length - 2 && f >= KEYS[i + 1][0]) i++;
  const [fa, A] = KEYS[i], [fb, B] = KEYS[i + 1];
  const t = interpolate(f, [fa, fb], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: inOut});
  const a = {...BASE, ...A}, b = {...BASE, ...B};
  return Object.fromEntries((Object.keys(BASE) as (keyof Cam)[]).map(key => [key, mix(a[key], b[key], t)])) as Cam;
};

/** CSS transform for a full-stage element whose content is centred at world (x,y,z). */
const place = (c: Cam, x: number, y: number, z: number, extra = '') =>
  `scale(${c.zoom}) perspective(${c.p}px) rotateX(${-c.rx}deg) rotateY(${c.ry}deg) translate3d(${x - c.x}px, ${y - c.y}px, ${z - c.z}px) ${extra}`;
/** Same projection in JS, for the cursor and labels (screen px). */
const project = (c: Cam, x: number, y: number, z: number) => {
  let px = x - c.x, py = y - c.y, pz = z - c.z;
  const ay = rad(c.ry), ax = rad(-c.rx);
  [px, pz] = [px * Math.cos(ay) + pz * Math.sin(ay), -px * Math.sin(ay) + pz * Math.cos(ay)];
  [py, pz] = [py * Math.cos(ax) - pz * Math.sin(ax), py * Math.sin(ax) + pz * Math.cos(ax)];
  const s = c.p / (c.p - pz);
  return {x: W / 2 + px * s * c.zoom, y: H / 2 + py * s * c.zoom, s: s * c.zoom, z: pz};
};
const uiPoint = (u: number, v: number, z: number) => ({x: (u - UI_W / 2) * S, y: (v - UI_H / 2) * S, z});

// ───────────────────────── environment ─────────────────────────
const Studio: React.FC<{f: number; c: Cam}> = ({f, c}) => (
  <>
    <AbsoluteFill style={{background: 'radial-gradient(60% 70% at 78% 8%, rgba(255,120,70,.28), transparent 60%), radial-gradient(50% 60% at 10% 100%, rgba(90,110,255,.14), transparent 65%), radial-gradient(120% 90% at 50% 40%, #26262C 0%, #141417 55%, #0A0A0C 100%)'}} />
    {/* desk: a large plane under everything */}
    <AbsoluteFill style={{transform: place(c, 0, 520, -1400, 'rotateX(90deg)'), transformOrigin: '50% 50%'}}>
      <div style={{position: 'absolute', left: W / 2 - 3000, top: H / 2 - 3000, width: 6000, height: 6000,
        background: 'radial-gradient(closest-side, rgba(255,255,255,.07), rgba(255,255,255,.02) 60%, transparent), repeating-linear-gradient(0deg, rgba(255,255,255,.045) 0 2px, transparent 2px 120px), repeating-linear-gradient(90deg, rgba(255,255,255,.045) 0 2px, transparent 2px 120px)'}} />
    </AbsoluteFill>
    <Grain f={f} />
  </>
);
const Grain: React.FC<{f: number}> = ({f}) => (
  <AbsoluteFill style={{zIndex: 50, pointerEvents: 'none', mixBlendMode: 'overlay', opacity: 0.2}}>
    <svg width={W} height={H}><filter id="g"><feTurbulence type="fractalNoise" baseFrequency=".85" numOctaves={2} seed={f % 12} /></filter><rect width={W} height={H} filter="url(#g)" /></svg>
  </AbsoluteFill>
);
const Vignette = () => <AbsoluteFill style={{zIndex: 49, background: 'radial-gradient(85% 85% at 50% 45%, transparent 55%, rgba(0,0,0,.6))'}} />;

// ───────────────────────── shot 1: the file ─────────────────────────
const FileCard: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  const {fps} = useVideoConfig();
  const drop = spring({frame: f - 6, fps, config: {damping: 11, stiffness: 120, mass: 0.9}});
  const y = mix(-900, 300, drop);
  const out = k(f, 82, 104, inOut);                 // stretches into the byte strip
  if (f > 106) return null;
  const tilt = mix(-14, 0, out);
  return (
    <>
      {/* contact shadow on the desk */}
      <AbsoluteFill style={{transform: place(c, 0, 520, 0, 'rotateX(90deg)'), opacity: (1 - out) * mix(0.15, 0.75, drop)}}>
        <div style={{position: 'absolute', left: W / 2 - 230, top: H / 2 - 120, width: 460, height: 240, borderRadius: '50%', background: 'rgba(0,0,0,.85)', filter: 'blur(40px)'}} />
      </AbsoluteFill>
      <AbsoluteFill style={{transform: place(c, 0, mix(y, 0, out), 0, `rotateZ(${tilt}deg) scale(${mix(1, 1.0, out)}, ${mix(1, 0.24, out)})`), opacity: 1 - k(f, 98, 106)}}>
        <div style={{position: 'absolute', left: W / 2 - 170, top: H / 2 - 220, width: 340, height: 440, borderRadius: 22,
          background: 'linear-gradient(160deg, #FAFAFB, #D9D9E0)', boxShadow: '8px 10px 0 #A7A7B2, 0 50px 60px -20px rgba(0,0,0,.8)', overflow: 'hidden'}}>
          <div style={{position: 'absolute', left: 34, right: 34, top: 40, height: 200, borderRadius: 14, overflow: 'hidden', background: 'linear-gradient(180deg,#2B1B4A,#7A2E52 45%,#F07A4A 75%,#FFC27A)'}}>
            <div style={{position: 'absolute', left: '58%', top: '40%', width: 62, height: 62, borderRadius: '50%', background: 'radial-gradient(circle,#FFE3B0,#FFB067 60%,transparent 62%)'}} />
            <div style={{position: 'absolute', inset: 'auto 0 0 0', height: '42%', background: '#1B1230', clipPath: 'polygon(0 60%,14% 38%,26% 52%,42% 22%,58% 46%,72% 30%,86% 50%,100% 36%,100% 100%,0 100%)'}} />
            <div style={{position: 'absolute', left: '50%', top: '50%', width: 64, height: 64, margin: -32, borderRadius: '50%', background: 'rgba(255,255,255,.85)', display: 'grid', placeItems: 'center'}}>
              <div style={{width: 0, height: 0, borderLeft: '22px solid #2B1B4A', borderTop: '14px solid transparent', borderBottom: '14px solid transparent', marginLeft: 6}} />
            </div>
          </div>
          <div style={{position: 'absolute', left: 0, right: 0, top: 270, textAlign: 'center', font: `700 26px ${FONT}`, color: '#62626B', letterSpacing: 2}}>MP4</div>
          <div style={{position: 'absolute', left: 0, right: 0, top: 330, textAlign: 'center', font: `600 24px ${FONT}`, color: '#18181B'}}>Demo_Pack.mp4</div>
          <div style={{position: 'absolute', left: 0, right: 0, top: 368, textAlign: 'center', font: `500 19px ${MONO}`, color: '#9A9AA3'}}>1.68 GB</div>
        </div>
      </AbsoluteFill>
    </>
  );
};

// ───────────────────────── shot 2: x-ray ─────────────────────────
const SEG = 48, ZIP_FROM = 38;                       // the last 10 segments are the hidden ZIP64
const XRay: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  if (f < 96 || f > 192) return null;
  const show = k(f, 96, 106);
  const scan = k(f, 108, 140, inOut);                 // beam runs from the end of the file backwards
  const beamSeg = mix(SEG, ZIP_FROM - 0.5, scan);
  const lift = k(f, 150, 186, inOut);                 // ZIP region becomes the window
  const fade = 1 - k(f, 150, 166);
  const stripW = 1500, sw = stripW / SEG;
  const left = W / 2 - stripW / 2, top = H / 2 - 50;
  const zx = left + ZIP_FROM * sw, zw = (SEG - ZIP_FROM) * sw;
  const tag = k(f, 138, 150);
  return (
    <AbsoluteFill style={{transform: place(c, 0, 0, 0)}}>
      <div style={{opacity: show * fade}}>
        {Array.from({length: SEG}, (_, i) => {
          const hit = i >= ZIP_FROM && beamSeg <= i + 0.5;
          return <div key={i} style={{position: 'absolute', left: left + i * sw + 2, top, width: sw - 4, height: 100, borderRadius: 4,
            background: hit ? ORANGE : `rgba(255,255,255,${0.1 + 0.06 * random(`s${i}`)})`, boxShadow: hit ? `0 0 24px ${ORANGE}` : 'none'}} />;
        })}
        <div style={{position: 'absolute', left: left - 4, top: top - 46, font: `600 22px ${FONT}`, color: 'rgba(255,255,255,.55)'}}>Demo_Pack.mp4</div>
        <div style={{position: 'absolute', left, top: top + 128, width: stripW, font: `500 22px ${MONO}`, color: 'rgba(255,255,255,.4)', whiteSpace: 'nowrap'}}>
          … 6D 64 61 74 00 1A 3F 9C 2E 41 … <span style={{color: scan > 0.9 ? '#FFB39E' : 'inherit', fontWeight: 700}}>50 4B 06 06</span> 2C 00 00 00 …
        </div>
        {/* scan beam */}
        <div style={{position: 'absolute', left: left + beamSeg * sw - 2, top: top - 70, width: 4, height: 240, background: '#fff', opacity: scan > 0 && scan < 1 ? 1 : k(f, 106, 110) * (1 - k(f, 140, 146)),
          boxShadow: '0 0 22px 8px rgba(120,200,255,.65), 0 0 90px 30px rgba(120,200,255,.25)'}} />
        <div style={{position: 'absolute', left: zx, top: top - 84, width: zw, textAlign: 'center', opacity: tag, transform: `translateY(${(1 - tag) * 12}px)`}}>
          <span style={{font: `700 22px ${MONO}`, color: '#fff', background: 'rgba(255,107,71,.22)', border: `1.5px solid ${ORANGE}`, padding: '6px 14px', borderRadius: 999}}>ZIP64 · +1.45 MB</span>
        </div>
      </div>
      {/* the found ZIP grows into the window */}
      {f >= 150 && (
        <div style={{position: 'absolute', borderRadius: mix(4, 14, lift), background: `rgba(255,107,71,${mix(1, 0.16, lift)})`, border: `3px solid ${ORANGE}`, opacity: 1 - k(f, 172, 186),
          left: mix(zx, W / 2 - WIN_W / 2, lift), top: mix(top, H / 2 - WIN_H / 2, lift), width: mix(zw, WIN_W, lift), height: mix(100, WIN_H, lift),
          boxShadow: `0 0 ${mix(40, 120, lift)}px rgba(255,107,71,${mix(0.7, 0.45, lift)}), inset 0 0 60px rgba(255,107,71,${0.5 * lift})`}} />
      )}
    </AbsoluteFill>
  );
};

// ───────────────────────── shots 3–5: the archive layers ─────────────────────────
const Win: React.FC<{src: string; c: Cam; z: number; opacity?: number; blur?: number; glow?: number}> = ({src, c, z, opacity = 1, blur = 0, glow = 0}) => {
  if (opacity <= 0.001) return null;
  return (
    <AbsoluteFill style={{transform: place(c, 0, 0, z), opacity}}>
      <div style={{position: 'absolute', left: W / 2 - WIN_W / 2, top: H / 2 - WIN_H / 2, width: WIN_W, height: WIN_H, borderRadius: 14, overflow: 'hidden',
        boxShadow: `0 0 0 1px rgba(255,255,255,.22), 0 90px 110px -50px rgba(0,0,0,.9)${glow ? `, 0 0 0 3px rgba(255,107,71,${glow}), 0 0 60px rgba(255,107,71,${glow * 0.6})` : ''}`,
        filter: blur ? `blur(${blur}px)` : undefined}}>
        <Img src={staticFile(`nested-zh/${src}.png`)} style={{width: '100%', height: '100%', display: 'block'}} />
        <div style={{position: 'absolute', inset: 0, background: 'linear-gradient(115deg, transparent 30%, rgba(255,255,255,.22) 44%, transparent 52%)', mixBlendMode: 'soft-light'}} />
      </div>
    </AbsoluteFill>
  );
};

/** Which capture each layer shows at frame f. */
const layerSrc = (layer: number, f: number) => {
  if (layer === 0) return 'l1';
  if (layer === 1) return 'l2';
  if (f < 418) return 'l3';
  if (f < 430) return 'l4';
  if (f < 446) return 'menu';
  return 'p' + String(Math.min(10, Math.floor((f - 446) / 3))).padStart(2, '0');
};

const Layers: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  if (f < 176) return null;
  const appear = k(f, 170, 186);
  const spread = k(f, 222, 262, inOut);              // back layers fade in for the exploded view
  const items = [0, 1, 2].map(i => {
    const z = -i * D;
    const pz = project(c, 0, 0, z).z;                  // depth after the camera turn; >0 is in front of the pivot
    const passing = interpolate(pz, [c.p * 0.2, c.p * 0.6], [1, 0], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp'});
    const dof = Math.min(8, Math.max(0, -pz - 250) / 150);   // deeper layers fall out of focus
    const gone = f > [344, 396, 1e9][i] ? 0 : 1;      // layers already flown through stay behind the camera
    const dim = i === 2 ? 1 - 0.55 * k(f, 480, 502) : 1; // the window steps back for the result
    return {i, z, opacity: (i === 0 ? appear : spread) * passing * gone * dim, blur: dof + (i === 2 ? 5 * k(f, 480, 502) : 0)};
  });
  // a faint motion-blur echo while diving
  const speed = Math.abs(camAt(f).z - camAt(f - 1).z);
  const echo = Math.min(1, speed / 45);
  return (
    <>
      {items.slice().reverse().map(({i, z, opacity, blur}) => (
        <React.Fragment key={i}>
          {echo > 0.05 && [1, 2].map(j => <Win key={j} src={layerSrc(i, f)} c={camAt(f - j * 0.45)} z={z} opacity={opacity * 0.28 * echo} blur={blur + 2} />)}
          <Win src={layerSrc(i, f)} c={c} z={z} opacity={opacity} blur={blur} />
        </React.Fragment>
      ))}
    </>
  );
};

// layer labels for the exploded view
const LABELS = [
  {t: 'Demo_Pack.mp4', s: 'MP4 · 1.68 GB', hot: false},
  {t: 'payload.zip', s: 'ZIP64 · 781 MB', hot: false},
  {t: 'inner.7z', s: '128 个文件', hot: true},
];
const LayerTags: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  const a = k(f, 250, 264) * (1 - k(f, 292, 300));
  if (a <= 0) return null;
  return (
    <>
      {LABELS.map((l, i) => {
        const p = project(c, 0, -WIN_H / 2, -i * D);
        return (
          <div key={i} style={{position: 'absolute', left: p.x, top: p.y - 64, opacity: a, transform: `translate(-50%, ${(1 - a) * 10}px)`, display: 'flex', gap: 10, alignItems: 'center',
            padding: '8px 16px 8px 10px', borderRadius: 999, background: 'rgba(20,20,24,.66)', border: `1.5px solid ${l.hot ? 'rgba(255,107,71,.7)' : 'rgba(255,255,255,.16)'}`, color: '#fff', font: `600 22px ${FONT}`, whiteSpace: 'nowrap', zIndex: 20}}>
            <span style={{width: 30, height: 30, borderRadius: '50%', display: 'grid', placeItems: 'center', fontSize: 16, background: l.hot ? ORANGE : 'rgba(255,255,255,.16)'}}>{i + 1}</span>
            {l.t}<span style={{font: `500 18px ${MONO}`, color: 'rgba(255,255,255,.55)'}}>{l.s}</span>
          </div>
        );
      })}
    </>
  );
};

// breadcrumb that grows by one chip per layer passed
const Crumbs: React.FC<{f: number}> = ({f}) => {
  const steps = [{t: 'Demo_Pack.mp4', at: 188, mp4: true}, {t: 'payload.zip', at: 334}, {t: 'inner.7z', at: 386}];
  const a = k(f, 186, 196) * (1 - k(f, 440, 450));
  if (a <= 0) return null;
  return (
    <div style={{position: 'absolute', left: 64, top: 52, display: 'flex', gap: 10, alignItems: 'center', opacity: a, zIndex: 30, font: `600 24px ${FONT}`}}>
      {steps.map((s, i) => {
        const t = k(f, s.at, s.at + 12);
        if (t <= 0) return null;
        const last = i === steps.length - 1 ? true : f < steps[i + 1].at;
        return (
          <React.Fragment key={i}>
            {i > 0 && <span style={{color: 'rgba(255,255,255,.35)', opacity: t}}>›</span>}
            <span style={{padding: '7px 16px', borderRadius: 999, transform: `scale(${mix(0.6, 1, t)})`, opacity: t,
              background: s.mp4 ? 'rgba(255,107,71,.2)' : last ? '#fff' : 'rgba(255,255,255,.1)', color: s.mp4 ? '#FFB39E' : last ? '#18181B' : 'rgba(255,255,255,.82)',
              border: `1.5px solid ${s.mp4 ? 'rgba(255,107,71,.45)' : 'rgba(255,255,255,.14)'}`, boxShadow: last && !s.mp4 ? '0 0 30px rgba(255,255,255,.35)' : 'none'}}>{s.t}</span>
          </React.Fragment>
        );
      })}
    </div>
  );
};

// ───────────────────────── cursor ─────────────────────────
type T = keyof typeof targets;
const tp = (name: T) => targets[name] as number[];
/** Cursor keys: [frame, layer z index or -1 for screen, u, v] — u,v in UI px (or screen px for -1). */
const CUR: [number, number, number, number][] = [
  [30, -1, 1500, 900], [48, -1, 980, 560], [66, -1, 980, 560],
  [196, 0, 1180, 700], [212, 0, tp('l1.row')[0], tp('l1.row')[1]], [230, 0, tp('l1.row')[0], tp('l1.row')[1]],
  [338, 1, 1100, 600], [352, 1, tp('l2.row')[0], tp('l2.row')[1]], [366, 1, tp('l2.row')[0], tp('l2.row')[1]],
  [404, 2, 900, 400], [414, 2, tp('l3.row')[0], tp('l3.row')[1]], [422, 2, tp('caret')[0], tp('caret')[1]],
  [432, 2, tp('recursive')[0], tp('recursive')[1]], [470, 2, 1300, 760],
];
const CLICKS = [56, 62, 216, 222, 356, 362, 414, 418, 426, 440];
const Cursor: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  const vis = k(f, 30, 40) * (1 - k(f, 72, 80)) + k(f, 194, 200) * (1 - k(f, 232, 240)) + k(f, 338, 344) * (1 - k(f, 444, 450));
  if (vis <= 0.01) return null;
  let i = 0;
  while (i < CUR.length - 2 && f >= CUR[i + 1][0]) i++;
  const a = CUR[i], b = CUR[i + 1];
  const t = interpolate(f, [a[0], b[0]], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: inOut});
  const toScreen = (k2: [number, number, number, number]) => {
    if (k2[1] < 0) return {x: k2[2], y: k2[3]};
    const w = uiPoint(k2[2], k2[3], -k2[1] * D);
    return project(c, w.x, w.y, w.z);
  };
  const pa = toScreen(a), pb = b[1] === a[1] || a[1] < 0 ? toScreen(b) : toScreen(b);
  const x = mix(pa.x, pb.x, t), y = mix(pa.y, pb.y, t);
  const press = Math.max(0, ...CLICKS.map(cf => (f >= cf && f < cf + 8 ? 1 - (f - cf) / 8 : 0)));
  const ring = CLICKS.map(cf => (f >= cf && f < cf + 16 ? (f - cf) / 16 : -1)).filter(v => v >= 0);
  return (
    <div style={{position: 'absolute', left: x, top: y, zIndex: 40, opacity: vis}}>
      {ring.map((r, j) => <div key={j} style={{position: 'absolute', left: -34 * r - 6, top: -34 * r - 6, width: 68 * r + 12, height: 68 * r + 12, borderRadius: '50%', border: `3px solid rgba(255,255,255,${0.9 * (1 - r)})`}} />)}
      <svg width={40} height={40} viewBox="0 0 24 24" style={{position: 'absolute', left: -4, top: -3, transform: `scale(${1 - press * 0.16})`, transformOrigin: '4px 3px', filter: 'drop-shadow(0 6px 8px rgba(0,0,0,.55))'}}>
        <path d="M5 3l14 8-6 1.6L9.8 19z" fill="#fff" stroke="#18181B" strokeWidth={1.4} strokeLinejoin="round" />
      </svg>
    </div>
  );
};

// ───────────────────────── shot 5: files land in a folder ─────────────────────────
const PAL = [['#1F2A44', '#E8875A', '#FFD3A1'], ['#0F3B3A', '#5FB3A1', '#F4E7C5'], ['#2B1B4A', '#D9577A', '#FFC27A'], ['#1E2B1C', '#9BBF6A', '#F2F0D8'], ['#16233B', '#6C8FD9', '#F5E6E8']];
const Landing: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  if (f < 486) return null;
  const folderIn = k(f, 486, 500);
  const n = Math.round(412 * k(f, 494, 532, Easing.out(Easing.cubic)));
  const target = project(c, 0, 330, -2 * D + 260);
  const src = project(c, 0, -60, -2 * D);
  return (
    <>
      {Array.from({length: 14}, (_, i) => {
        const t0 = 490 + i * 2.6, t = k(f, t0, t0 + 20, Easing.in(Easing.quad));
        if (t <= 0 || t >= 1) return null;
        const sx = src.x + (random(`x${i}`) - 0.5) * 900, sy = src.y + (random(`y${i}`) - 0.5) * 360;
        const x = mix(sx, target.x + (random(`t${i}`) - 0.5) * 80, t), y = mix(sy, target.y - 40, t) - Math.sin(t * Math.PI) * 220;
        const p = PAL[i % PAL.length], doc = i % 4 === 3;
        return <div key={i} style={{position: 'absolute', left: x - 54, top: y - 40, width: 108, height: doc ? 130 : 80, borderRadius: 8, zIndex: 25,
          transform: `rotate(${(random(`r${i}`) - 0.5) * 70 * (1 - t)}deg) scale(${mix(1.1, 0.55, t)})`, boxShadow: '0 14px 20px -6px rgba(0,0,0,.6)', border: '3px solid #fff',
          background: doc ? '#F4F4F5' : `linear-gradient(170deg, ${p[0]}, ${p[1]} 60%, ${p[2]})`}} />;
      })}
      <div style={{position: 'absolute', left: target.x - 150, top: target.y - 70, width: 300, height: 190, zIndex: 26, opacity: folderIn, transform: `translateY(${(1 - folderIn) * 40}px) scale(${1.3 * (1 + Math.max(0, 1 - Math.abs(f - 512) / 10) * 0.04)})`}}>
        <div style={{position: 'absolute', left: 0, top: 0, width: 130, height: 40, borderRadius: '14px 14px 0 0', background: '#4F86F7'}} />
        <div style={{position: 'absolute', left: 0, top: 22, right: 0, bottom: 0, borderRadius: 16, background: 'linear-gradient(180deg,#5A90FA,#2F64D9)', boxShadow: '0 40px 50px -20px rgba(0,0,0,.8)', display: 'grid', placeItems: 'center'}}>
          <div style={{textAlign: 'center', color: '#fff'}}>
            <div style={{font: `700 52px ${MONO}`, lineHeight: 1}}>{n}</div>
            <div style={{font: `600 22px ${FONT}`, opacity: 0.85, marginTop: 6}}>Demo_Pack</div>
          </div>
        </div>
      </div>
    </>
  );
};

export const NestedFilm: React.FC = () => {
  const f = useCurrentFrame();
  const c = camAt(f);
  return (
    <AbsoluteFill style={{background: '#0B0B0D', overflow: 'hidden', fontFamily: FONT}}>
      <Studio f={f} c={c} />
      <FileCard f={f} c={c} />
      <XRay f={f} c={c} />
      <Layers f={f} c={c} />
      <LayerTags f={f} c={c} />
      <Crumbs f={f} />
      <Landing f={f} c={c} />
      <Cursor f={f} c={c} />
      <Vignette />
    </AbsoluteFill>
  );
};
