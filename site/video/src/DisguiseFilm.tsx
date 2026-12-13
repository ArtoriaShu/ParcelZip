// Tutorial film: "a photo that is really an encrypted archive".
// Real Windows UI captures (capture/shoot.cjs disguise → public/disguise-zh) are the textures:
//   A drop     — 素材合集.zip lands on the desk and is opened
//   B inspect  — selecting 旅行照片.jpg shows a 7-Zip signature in the hex inspector
//   C x-ray    — the photo lifts out; a scan turns it to glass and reveals a locked 7z parcel inside
//   D unlock   — the parcel's lock becomes the real password dialog; type, OK, the lock springs open
//   E inside   — the archive opens: mixed files, format badges along the filmstrip
//   F browse   — previews change in place; the photo briefly floats out of the window
// 24 s at 30 fps, 1920×1080.
import React from 'react';
import {AbsoluteFill, Easing, Img, spring, staticFile, useCurrentFrame, useVideoConfig} from 'remotion';
import T from '../public/disguise-zh/targets.json';
import {Cam, FONT, Grain, H, MONO, ORANGE, Pointer, Studio, UI_H, UI_W, Vignette, W, WIN_H, WIN_W, along, camera, inOut, k, mix, place, project, uiPoint} from './stage';

export const DISGUISE_FRAMES = 720;
/** Step starts for the page captions: open, see through, unlock, browse. */
export const DISGUISE_STEPS = [0, 100, 300, 440];
export const DISGUISE_POSTER = 262;

const img = (name: string) => staticFile(`disguise-zh/${name}.png`);
const t = (key: keyof typeof T) => T[key] as number[];
const at = (u: number, v: number) => uiPoint(u, v, 0);
const HEX_SIG = {u: 1215, v: 148}, HEX_LABEL = {u: 1168, v: 108};   // "37 7A BC AF" and "7-Zip Archive" in a1sel
const PW = t('pw.sheet'), FILM = t('b.filmstrip');
const PHOTO = [1100, 254, 488, 324];                                // preview image rect in b1

const cam = camera([
  [0, {y: 170, z: 260, rx: 28, zoom: 1.2}], [62, {y: 230, z: 40, rx: 32, zoom: 1.3}],                        // A desk
  [96, {rx: 6, ry: -8, zoom: 0.84}], [120, {rx: 6, ry: -8, zoom: 0.84}],                                      // window
  [144, {x: at(HEX_SIG.u, 0).x - 60, y: at(0, 130).y, rx: 3, ry: -4, zoom: 2.0}], [178, {x: at(HEX_SIG.u, 0).x - 60, y: at(0, 130).y, rx: 3, ry: -4, zoom: 2.0}], // B hex close-up
  [206, {y: 10, z: 0, rx: 9, ry: 14, zoom: 1.0}], [290, {y: 10, z: 0, rx: 7, ry: -10, zoom: 1.05}],         // C x-ray, slow orbit
  [318, {x: at(PW[0] + PW[2] / 2, 0).x, y: at(0, PW[1] + PW[3] / 2).y, rx: 2, ry: -3, zoom: 1.75}],           // D dialog close-up
  [392, {x: at(PW[0] + PW[2] / 2, 0).x, y: at(0, PW[1] + PW[3] / 2).y, rx: 2, ry: -3, zoom: 1.75}],
  [430, {rx: 5, ry: -7, zoom: 0.86}], [446, {rx: 5, ry: -7, zoom: 0.86}],                                     // E opened
  [470, {x: at(FILM[0] + 40, 0).x + 180, y: at(0, FILM[1] + 34).y - 120, rx: 4, ry: -14, zoom: 3.0}],         // filmstrip glide
  [520, {x: at(FILM[0] + FILM[2], 0).x - 160, y: at(0, FILM[1] + 34).y - 120, rx: 4, ry: 6, zoom: 3.0}],
  [546, {x: 210, y: -60, rx: 4, ry: -6, zoom: 1.3}], [666, {x: 230, y: -60, rx: 3, ry: 4, zoom: 1.3}],      // F browse
  [720, {y: 30, rx: 10, ry: -12, zoom: 0.8}],
]);

// ───────── A: the zip on the desk ─────────
const ZipCard: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  const {fps} = useVideoConfig();
  if (f > 98) return null;
  const drop = spring({frame: f - 4, fps, config: {damping: 11, stiffness: 120, mass: 0.9}});
  const grow = k(f, 66, 96, inOut);                   // the card becomes the window
  const y = mix(mix(-900, 300, drop), 0, grow);
  return (
    <>
      <AbsoluteFill style={{transform: place(c, 0, 520, 0, 'rotateX(90deg)'), opacity: (1 - grow) * mix(0.15, 0.75, drop)}}>
        <div style={{position: 'absolute', left: W / 2 - 230, top: H / 2 - 120, width: 460, height: 240, borderRadius: '50%', background: 'rgba(0,0,0,.85)', filter: 'blur(40px)'}} />
      </AbsoluteFill>
      <AbsoluteFill style={{transform: place(c, 0, y, 0, `rotateZ(${mix(-12, 0, grow)}deg)`), opacity: 1 - k(f, 86, 98)}}>
        <div style={{position: 'absolute', left: W / 2 - mix(170, WIN_W / 2, grow), top: H / 2 - mix(220, WIN_H / 2, grow), width: mix(340, WIN_W, grow), height: mix(440, WIN_H, grow),
          borderRadius: mix(22, 14, grow), background: 'linear-gradient(160deg, #FAFAFB, #D9D9E0)', boxShadow: '8px 10px 0 #A7A7B2, 0 50px 60px -20px rgba(0,0,0,.8)', overflow: 'hidden'}}>
          <div style={{opacity: 1 - k(f, 66, 80)}}>
            <div style={{position: 'absolute', left: 150, top: 0, width: 40, height: 250, background: `repeating-linear-gradient(180deg, ${ORANGE} 0 14px, #FFB39E 14px 28px)`}} />
            <div style={{position: 'absolute', left: 140, top: 236, width: 60, height: 60, borderRadius: 12, background: '#18181B', boxShadow: '0 6px 10px rgba(0,0,0,.3)'}} />
            <div style={{position: 'absolute', left: 0, right: 0, top: 316, textAlign: 'center', font: `700 26px ${FONT}`, color: '#62626B', letterSpacing: 2}}>ZIP</div>
            <div style={{position: 'absolute', left: 0, right: 0, top: 356, textAlign: 'center', font: `600 26px ${FONT}`, color: '#18181B'}}>素材合集.zip</div>
            <div style={{position: 'absolute', left: 0, right: 0, top: 396, textAlign: 'center', font: `500 19px ${MONO}`, color: '#9A9AA3'}}>1.19 GB</div>
          </div>
        </div>
      </AbsoluteFill>
    </>
  );
};

// ───────── the window ─────────
/** Which capture the window shows at frame f, and when it last changed (for cross-fades). */
const SCHEDULE: [number, string][] = [[0, 'a1'], [124, 'a1sel'], [300, 'pw0'],
  ...Array.from({length: 8}, (_, i) => [334 + i * 4, 'pw' + (i + 1)] as [number, string]),
  [432, 'b1'], [588, 'b2'], [616, 'b3'], [644, 'b4']];
const BROWSE = [588, 616, 644];
const screenAt = (f: number) => {
  let i = 0;
  while (i < SCHEDULE.length - 1 && f >= SCHEDULE[i + 1][0]) i++;
  return {name: SCHEDULE[i][1], since: SCHEDULE[i][0], prev: SCHEDULE[Math.max(0, i - 1)][1]};
};
const Shot: React.FC<{name: string; opacity?: number; clip?: string}> = ({name, opacity = 1, clip}) => (
  <Img src={img(name)} style={{position: 'absolute', inset: 0, width: '100%', height: '100%', opacity, clipPath: clip}} />
);
const Window: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  const show = k(f, 80, 96);
  const recede = k(f, 180, 206, inOut) * (1 - k(f, 290, 318, inOut));   // steps back during the x-ray
  if (show <= 0) return null;
  const {name: cur, since, prev} = screenAt(f);
  const fade = BROWSE.includes(since) ? k(f, since, since + 6) : 1;   // previews cross-fade while browsing
  const open = k(f, 404, 432, inOut);                                   // the archive wipes open from the clicked row
  const origin = `${(t('a1.row')[0] / UI_W) * 100}% ${(t('a1.row')[1] / UI_H) * 100}%`;
  return (
    <AbsoluteFill style={{transform: place(c, 0, 0, mix(0, -900, recede)), opacity: show * mix(1, 0.45, recede)}}>
      <div style={{position: 'absolute', left: W / 2 - WIN_W / 2, top: H / 2 - WIN_H / 2, width: WIN_W, height: WIN_H, borderRadius: 14, overflow: 'hidden',
        boxShadow: '0 0 0 1px rgba(255,255,255,.22), 0 90px 110px -50px rgba(0,0,0,.9)', filter: recede > 0.01 ? `blur(${recede * 6}px)` : undefined}}>
        {f >= 404 && f < 432 ? (
          <>
            <Shot name="pw8" />
            <Shot name="b1" clip={`circle(${open * 120}% at ${origin})`} />
          </>
        ) : (
          <>
            {fade < 1 && <Shot name={prev} />}
            <Shot name={cur} opacity={fade} />
          </>
        )}
        <div style={{position: 'absolute', inset: 0, background: 'linear-gradient(115deg, transparent 30%, rgba(255,255,255,.2) 44%, transparent 52%)', mixBlendMode: 'soft-light'}} />
      </div>
    </AbsoluteFill>
  );
};

// Hex close-up highlight: the 7z signature bytes and the detected type
const HexMarks: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  const a = k(f, 146, 156) * (1 - k(f, 180, 188));
  if (a <= 0) return null;
  const ring = (u: number, v: number, w: number, h: number, delay: number) => {
    const p0 = project(c, at(u - w / 2, 0).x, at(0, v - h / 2).y, 0), p1 = project(c, at(u + w / 2, 0).x, at(0, v + h / 2).y, 0);
    const s = k(f, 146 + delay, 158 + delay);
    return <div style={{position: 'absolute', left: p0.x, top: p0.y, width: p1.x - p0.x, height: p1.y - p0.y, borderRadius: 8, opacity: a * s, zIndex: 20,
      border: `3px solid ${ORANGE}`, boxShadow: `0 0 0 6px rgba(255,107,71,.18), 0 0 30px rgba(255,107,71,.5)`, transform: `scale(${mix(1.25, 1, s)})`}} />;
  };
  return <>{ring(HEX_SIG.u, HEX_SIG.v, 100, 18, 0)}{ring(HEX_LABEL.u, HEX_LABEL.v, 132, 20, 8)}</>;
};

// ───────── C: x-ray of the "photo" ─────────
const CUBE = 300;
const FACES: {n: [number, number, number]; tf: string}[] = [
  {n: [0, 0, 1], tf: 'translateZ(150px)'}, {n: [0, 0, -1], tf: 'rotateY(180deg) translateZ(150px)'},
  {n: [1, 0, 0], tf: 'rotateY(90deg) translateZ(150px)'}, {n: [-1, 0, 0], tf: 'rotateY(-90deg) translateZ(150px)'},
  {n: [0, -1, 0], tf: 'rotateX(90deg) translateZ(150px)'}, {n: [0, 1, 0], tf: 'rotateX(-90deg) translateZ(150px)'},
];
const Lock: React.FC<{size: number; open?: number; color?: string}> = ({size, open = 0, color = '#fff'}) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="none">
    <path d={`M7.5 10.5V8a4.5 4.5 0 0 1 9 0v${mix(2.5, -1.5, open)}`} stroke={color} strokeWidth={2.2} strokeLinecap="round" transform={`translate(0 ${-open * 2.5})`} />
    <rect x="4.5" y="10.5" width="15" height="10.5" rx="2.6" fill={color} />
  </svg>
);
const XRay: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  if (f < 176 || f > 330) return null;
  const lift = k(f, 176, 212, inOut);                          // the row's file flies out to centre stage
  const back = k(f, 292, 324, inOut);                          // and shrinks into the dialog's lock tile
  const rowW = at(t('a1.row')[0] - 280, t('a1.row')[1]);
  const dlg = at(PW[0] + 38, PW[1] + 38);
  const x = mix(mix(rowW.x, 0, lift), dlg.x, back), y = mix(mix(rowW.y, -10, lift), dlg.y, back), z = mix(mix(0, 160, lift), 0, back);
  const scale = mix(mix(0.2, 1, lift), 0.09, back);
  const spin = mix(-18, 26, k(f, 200, 300, inOut));
  const scan = k(f, 214, 246, inOut);                          // the beam turns the photo into glass
  const reveal = k(f, 222, 252);
  const tag = k(f, 246, 258) * (1 - k(f, 288, 296));
  const cardW = 560 * scale, cardH = 400 * scale;
  // cube faces, far ones first
  const faces = FACES.map(face => {
    const a = (spin * Math.PI) / 180, [nx, ny, nz] = face.n;
    const wx = nx * Math.cos(a) + nz * Math.sin(a), wz = -nx * Math.sin(a) + nz * Math.cos(a);
    return {...face, depth: project(c, x + wx * 150 * scale, y + ny * 150 * scale, z + wz * 150 * scale).z};
  }).sort((p, q) => p.depth - q.depth);
  const fadeAll = 1 - k(f, 318, 330);
  return (
    <>
      {reveal > 0 && faces.map((face, i) => (
        <AbsoluteFill key={i} style={{transform: place(c, x, y, z, `scale(${scale}) rotateY(${spin}deg) ${face.tf}`), opacity: reveal * fadeAll}}>
          <div style={{position: 'absolute', left: W / 2 - CUBE / 2, top: H / 2 - CUBE / 2, width: CUBE, height: CUBE, borderRadius: 18,
            background: 'linear-gradient(150deg, rgba(255,140,100,.55), rgba(221,79,43,.38))', border: `2px solid rgba(255,190,160,.85)`,
            boxShadow: 'inset 0 0 40px rgba(255,107,71,.5)', display: 'grid', placeItems: 'center'}}>
            {face.n[2] !== 0 && (
              <div style={{display: 'grid', placeItems: 'center', gap: 6}}>
                <Lock size={88} />
                <div style={{font: `800 34px ${MONO}`, color: '#fff', letterSpacing: 1}}>7z</div>
              </div>
            )}
            {face.n[1] !== 0 && <div style={{width: 30, height: '100%', background: `repeating-linear-gradient(180deg, #fff 0 10px, transparent 10px 20px)`, opacity: 0.6}} />}
          </div>
        </AbsoluteFill>
      ))}
      {/* the photo skin: glass where the beam has passed, picture below it */}
      <AbsoluteFill style={{transform: place(c, x, y, z + 200 * scale, `rotateY(${spin * 0.5}deg)`), opacity: fadeAll}}>
        <div style={{position: 'absolute', left: W / 2 - cardW / 2, top: H / 2 - cardH / 2, width: cardW, height: cardH, borderRadius: 16 * scale, overflow: 'hidden',
          border: `${Math.max(1, 3 * scale)}px solid rgba(255,255,255,.85)`, background: 'rgba(255,255,255,.07)', boxShadow: `0 ${60 * scale}px ${70 * scale}px -${30 * scale}px rgba(0,0,0,.7)`}}>
          <div style={{position: 'absolute', inset: 0, clipPath: `inset(${scan * 100}% 0 0 0)`,
            background: 'linear-gradient(180deg,#16233B,#6C8FD9 55%,#F5E6E8)'}}>
            <div style={{position: 'absolute', inset: 'auto 0 0 0', height: '40%', background: '#16233B', clipPath: 'polygon(0 55%,18% 30%,34% 50%,52% 18%,70% 44%,86% 26%,100% 40%,100% 100%,0 100%)'}} />
            <div style={{position: 'absolute', left: 14 * scale, top: 12 * scale, font: `700 ${18 * scale}px ${FONT}`, color: '#fff', background: 'rgba(0,0,0,.35)', padding: `${4 * scale}px ${10 * scale}px`, borderRadius: 999}}>旅行照片.jpg</div>
          </div>
          {scan > 0 && scan < 1 && <div style={{position: 'absolute', left: 0, right: 0, top: `${scan * 100}%`, height: 3, background: '#fff', boxShadow: '0 0 20px 6px rgba(120,200,255,.7), 0 0 70px 20px rgba(120,200,255,.3)'}} />}
        </div>
      </AbsoluteFill>
      {tag > 0 && (() => {
        const p = project(c, x, y + 250, z + 200);
        return <div style={{position: 'absolute', left: p.x, top: p.y, transform: `translate(-50%, ${(1 - tag) * 14}px)`, opacity: tag, zIndex: 30, display: 'flex', gap: 12, alignItems: 'center',
          padding: '10px 20px', borderRadius: 999, background: 'rgba(20,20,24,.7)', border: '1.5px solid rgba(255,107,71,.6)', color: '#fff', font: `600 24px ${FONT}`, whiteSpace: 'nowrap'}}>
          <span style={{color: 'rgba(255,255,255,.6)'}}>扩展名 .jpg</span><span style={{color: ORANGE}}>→</span>实际是 7z 压缩包 · 已加密
        </div>;
      })()}
    </>
  );
};

// ───────── D: the lock springs open after OK ─────────
const Unlock: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  const a = k(f, 384, 388) * (1 - k(f, 404, 412));
  if (a <= 0) return null;
  const p = project(c, at(PW[0] + 38, 0).x, at(0, PW[1] + 38).y, 0);
  const open = k(f, 386, 396, Easing.out(Easing.back(2)));
  const burst = k(f, 388, 404);
  return (
    <div style={{position: 'absolute', left: p.x, top: p.y, zIndex: 30, opacity: a, transform: 'translate(-50%, -50%)'}}>
      <div style={{position: 'absolute', left: -60 - 50 * burst, top: -60 - 50 * burst, width: 120 + 100 * burst, height: 120 + 100 * burst, borderRadius: '50%',
        border: `3px solid rgba(255,107,71,${1 - burst})`}} />
      <div style={{width: 76 * p.s / 1.75, height: 76 * p.s / 1.75, borderRadius: 16, background: '#2563EB', display: 'grid', placeItems: 'center', boxShadow: '0 10px 30px rgba(37,99,235,.5)'}}>
        <Lock size={48 * p.s / 1.75} open={open} />
      </div>
    </div>
  );
};

// ───────── F: the photo floats out of the window ─────────
const Breakout: React.FC<{f: number; c: Cam}> = ({f, c}) => {
  const out = k(f, 548, 566, inOut) * (1 - k(f, 572, 586, inOut));
  if (out <= 0.001) return null;
  const [u, v, w, h] = PHOTO;
  const ctr = at(u + w / 2, v + h / 2);
  return (
    <AbsoluteFill style={{transform: place(c, ctr.x, ctr.y - out * 40, out * 320, `rotateY(${-out * 12}deg) rotateX(${out * 4}deg)`), zIndex: 15}}>
      <div style={{position: 'absolute', left: W / 2 - (w * 0.9) / 2, top: H / 2 - (h * 0.9) / 2, width: w * 0.9, height: h * 0.9, borderRadius: 10, overflow: 'hidden',
        boxShadow: `0 ${50 * out}px ${70 * out}px -20px rgba(0,0,0,.75), 0 0 0 ${3 * out}px rgba(255,255,255,.9)`}}>
        <Img src={img('b1')} style={{position: 'absolute', width: WIN_W, height: WIN_H, left: -u * 0.9, top: -v * 0.9}} />
      </div>
    </AbsoluteFill>
  );
};

// keyboard hint while browsing
const Keys: React.FC<{f: number}> = ({f}) => {
  const a = k(f, 584, 592) * (1 - k(f, 660, 670));
  if (a <= 0) return null;
  const press = BROWSE.some(p => f >= p && f < p + 7);
  return (
    <div style={{position: 'absolute', left: W / 2, bottom: 60, transform: 'translateX(-50%)', opacity: a, zIndex: 30, display: 'flex', gap: 14, alignItems: 'center', color: 'rgba(255,255,255,.75)', font: `600 22px ${FONT}`}}>
      <span style={{display: 'inline-grid', placeItems: 'center', width: 54, height: 50, borderRadius: 10, background: press ? '#fff' : 'rgba(255,255,255,.14)', color: press ? '#18181B' : '#fff',
        border: '1.5px solid rgba(255,255,255,.3)', borderBottomWidth: press ? 1.5 : 5, font: `700 26px ${FONT}`, transform: `translateY(${press ? 3 : 0}px)`}}>↓</span>
      逐个预览，不用解压
    </div>
  );
};

// ───────── pointer ─────────
const pointer = (f: number, c: Cam) => {
  const scr = (u: number, v: number) => { const w = at(u, v); const p = project(c, w.x, w.y, 0); return [p.x, p.y]; };
  const keys: number[][] = [
    [20, 1500, 980], [38, 990, 600], [64, 990, 600],
    [100, ...scr(1250, 700)], [118, ...scr(t('a1.row')[0] - 120, t('a1.row')[1])], [140, ...scr(t('a1.row')[0] - 120, t('a1.row')[1])],
    [360, ...scr(1100, 420)], [376, ...scr(t('pw.ok')[0], t('pw.ok')[1])], [400, ...scr(t('pw.ok')[0], t('pw.ok')[1])],
  ];
  const vis = k(f, 20, 28) * (1 - k(f, 62, 70)) + k(f, 100, 108) * (1 - k(f, 140, 148)) + k(f, 358, 366) * (1 - k(f, 392, 400));
  return {...along(keys, f), vis};
};
const CLICKS = [44, 50, 122, 384];

export const DisguiseFilm: React.FC = () => {
  const f = useCurrentFrame();
  const c = cam(f);
  const ptr = pointer(f, c);
  return (
    <AbsoluteFill style={{background: '#0B0B0D', overflow: 'hidden', fontFamily: FONT}}>
      <Studio c={c} />
      <Window f={f} c={c} />
      <ZipCard f={f} c={c} />
      <HexMarks f={f} c={c} />
      <XRay f={f} c={c} />
      <Unlock f={f} c={c} />
      <Breakout f={f} c={c} />
      <Keys f={f} />
      <Pointer x={ptr.x} y={ptr.y} f={f} clicks={CLICKS} opacity={ptr.vis} />
      <Vignette />
      <Grain f={f} />
    </AbsoluteFill>
  );
};
