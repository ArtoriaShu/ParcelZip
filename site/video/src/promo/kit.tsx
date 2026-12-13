// Shared kit for the promo film: brand colours, the light studio (Three.js), camera rigs, textures,
// big readable overlays (captions, callouts, key hints). Layout is 1920×1080; renders at 2× for 4K.
import React, {useMemo} from 'react';
import * as THREE from 'three';
import {useThree} from '@react-three/fiber';
import {Easing, interpolate} from 'remotion';
import {FONT, MONO, W, H, k, mix} from '../stage';

export const ORANGE = '#F4713D';     // new logo
export const INK = '#1E2022';
export const MUTED = '#6B6E73';
export const BG = '#F4F4F5';
export const inOut = Easing.bezier(0.65, 0, 0.35, 1);
export {FONT, MONO, W, H, k, mix};

// ───────── 3D camera rig: [frame, position, target, fov] keys ─────────
export type V3 = [number, number, number];
export type Shot3 = [number, V3, V3, number];
export const shot3 = (keys: Shot3[]) => (f: number) => {
  let i = 0;
  while (i < keys.length - 2 && f >= keys[i + 1][0]) i++;
  const a = keys[i], b = keys[i + 1];
  const t = interpolate(f, [a[0], b[0]], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: inOut});
  const lerp3 = (p: V3, q: V3) => p.map((v, j) => mix(v, q[j], t)) as V3;
  return {pos: lerp3(a[1], b[1]), target: lerp3(a[2], b[2]), fov: mix(a[3], b[3], t)};
};
type ShotAt = ReturnType<typeof shot3>;
export const CameraRig: React.FC<{at: ShotAt; f: number}> = ({at, f}) => {
  const {camera: cam} = useThree();
  const s = at(f);
  cam.position.set(...s.pos);
  (cam as THREE.PerspectiveCamera).fov = s.fov;
  cam.lookAt(...s.target);
  (cam as THREE.PerspectiveCamera).updateProjectionMatrix();
  return null;
};
/** Project a world point with the rig's camera, for HTML overlays (layout px). */
export const toScreen = (at: ShotAt, f: number, p: V3) => {
  const s = at(f);
  const c = new THREE.PerspectiveCamera(s.fov, W / H, 0.1, 100);
  c.position.set(...s.pos); c.lookAt(...s.target); c.updateMatrixWorld(); c.updateProjectionMatrix();
  const v = new THREE.Vector3(...p).project(c);
  return {x: (v.x + 1) / 2 * W, y: (1 - v.y) / 2 * H};
};

// ───────── textures ─────────
export const canvasTex = (w: number, h: number, draw: (g: CanvasRenderingContext2D) => void) => {
  const c = document.createElement('canvas'); c.width = w; c.height = h; draw(c.getContext('2d')!);
  const t = new THREE.CanvasTexture(c); t.colorSpace = THREE.SRGBColorSpace; t.anisotropy = 8; return t;
};
export const drawSunset = (g: CanvasRenderingContext2D, x0: number, y0: number, w: number, h: number) => {
  const sky = g.createLinearGradient(0, y0, 0, y0 + h);
  sky.addColorStop(0, '#2B2350'); sky.addColorStop(0.42, '#B9506A'); sky.addColorStop(0.62, '#F08A55'); sky.addColorStop(0.66, '#FFD29A'); sky.addColorStop(1, '#3B2A4A');
  g.fillStyle = sky; g.fillRect(x0, y0, w, h);
  const sx = x0 + w * 0.66, sy = y0 + h * 0.58, sr = h * 0.14;
  const sun = g.createRadialGradient(sx, sy, 0, sx, sy, sr); sun.addColorStop(0, '#FFF3D6'); sun.addColorStop(0.35, '#FFD08A'); sun.addColorStop(1, 'rgba(255,190,120,0)');
  g.fillStyle = sun; g.beginPath(); g.arc(sx, sy, sr, 0, 7); g.fill();
  g.fillStyle = '#2A1E3C'; g.beginPath(); g.moveTo(x0, y0 + h * 0.66);
  [[0.1, 0.55], [0.22, 0.6], [0.32, 0.5], [0.45, 0.62], [0.55, 0.59], [1, 0.64]].forEach(([x, y]) => g.lineTo(x0 + w * x, y0 + h * y));
  g.lineTo(x0 + w, y0 + h); g.lineTo(x0, y0 + h); g.fill();
  g.fillStyle = 'rgba(255,214,160,.55)';
  for (let i = 0; i < 14; i++) g.fillRect(sx - w * 0.05 + Math.sin(i * 1.7) * w * 0.04, sy + h * 0.1 + i * h * 0.02, w * (0.1 - i * 0.005), Math.max(2, h * 0.004));
};
export const usePhotoTex = () => useMemo(() => canvasTex(3200, 2400, g => {
  g.fillStyle = '#FBFBF9'; g.fillRect(0, 0, 3200, 2400);
  drawSunset(g, 112, 112, 2976, 2176);
}), []);
export const useDataTex = (dark: boolean) => useMemo(() => canvasTex(512, 256, g => {
  g.fillStyle = dark ? '#2E2F33' : '#E9E9EC'; g.fillRect(0, 0, 512, 256);
  g.fillStyle = dark ? 'rgba(255,255,255,.22)' : 'rgba(30,32,34,.16)';
  for (let y = 10; y < 256; y += 14) for (let x = 6 + (y % 28 ? 0 : 6); x < 512; x += 12) g.fillRect(x, y, 6, 3);
}), [dark]);
export const useGridTex = () => useMemo(() => {
  const t = canvasTex(1024, 1024, g => {
    const r = g.createRadialGradient(512, 512, 0, 512, 512, 512); r.addColorStop(0, '#F7F7F8'); r.addColorStop(1, '#EDEDEF');
    g.fillStyle = r; g.fillRect(0, 0, 1024, 1024);
    g.strokeStyle = 'rgba(30,32,34,.026)'; g.lineWidth = 2;   // a quiet floor: enough to read space, no more
    for (let i = 0; i <= 1024; i += 64) { g.beginPath(); g.moveTo(i, 0); g.lineTo(i, 1024); g.stroke(); g.beginPath(); g.moveTo(0, i); g.lineTo(1024, i); g.stroke(); }
  });
  t.wrapS = t.wrapT = THREE.RepeatWrapping; t.repeat.set(30, 30); return t;
}, []);
export const useBlobTex = () => useMemo(() => canvasTex(256, 256, g => {
  const r = g.createRadialGradient(128, 128, 10, 128, 128, 128); r.addColorStop(0, 'rgba(0,0,0,.5)'); r.addColorStop(1, 'rgba(0,0,0,0)');
  g.fillStyle = r; g.fillRect(0, 0, 256, 256);
}), []);
export const labelTex = (text: string, opts: {w?: number; h?: number; bg: string; fg: string; size?: number; font?: string}) => canvasTex(opts.w ?? 1024, opts.h ?? 360, g => {
  const w = opts.w ?? 1024, h = opts.h ?? 360;
  g.fillStyle = opts.bg; g.fillRect(0, 0, w, h);
  g.fillStyle = opts.fg; g.font = `800 ${opts.size ?? 172}px ${opts.font ?? MONO}`; g.textAlign = 'center'; g.textBaseline = 'middle'; g.fillText(text, w / 2, h / 2 + 8);
});

/** The studio's lights on their own (for a layer drawn without the desk). */
export const StudioLights: React.FC = () => (
  <>
    <hemisphereLight args={['#ffffff', '#d9d9de', 1.1]} />
    <directionalLight position={[-3, 7, 4]} intensity={2.0} castShadow shadow-mapSize={[2048, 2048]} shadow-camera-left={-7} shadow-camera-right={7}
      shadow-camera-top={7} shadow-camera-bottom={-7} shadow-radius={14} shadow-bias={-0.0004} />
    <directionalLight position={[5, 3, -2]} intensity={0.6} color="#FFE6DC" />
    {/* a soft rim from behind so edges read against the pale studio */}
    <directionalLight position={[0, 5, -9]} intensity={0.55} color="#FFFFFF" />
  </>
);
/** Desk, lights and soft shadows shared by every 3D shot. */
/** `floor` 0 leaves only the lights and the fog: objects float in the plain studio. */
export const Studio3: React.FC<{floor?: number}> = ({floor = 1}) => {
  const grid = useGridTex();
  return (
    <>
      <StudioLights />
      {/* a seamless studio: the floor runs far and fades into the backdrop colour, so there is no horizon line */}
      <fog attach="fog" args={[BG, 26, 70]} />
      <mesh rotation={[-Math.PI / 2, 0, 0]}><planeGeometry args={[300, 300]} /><meshStandardMaterial map={grid} roughness={1} transparent={floor < 1} opacity={floor} /></mesh>
      <mesh rotation={[-Math.PI / 2, 0, 0]} position={[0, 0.002, 0]} receiveShadow><planeGeometry args={[300, 300]} /><shadowMaterial opacity={0.16 * floor} /></mesh>
    </>
  );
};
export const Blob: React.FC<{x: number; z: number; w: number; d: number; o: number}> = ({x, z, w, d, o}) => {
  const blob = useBlobTex();
  return <mesh rotation={[-Math.PI / 2, 0, 0]} position={[x, 0.004, z]} scale={[w, d, 1]}><planeGeometry /><meshBasicMaterial map={blob} transparent opacity={o} depthWrite={false} /></mesh>;
};

// ───────── overlays (sized to be read on a laptop without going full screen) ─────────
export const Caption: React.FC<{f: number; from: number; to: number; text: string; dark?: boolean}> = ({f, from, to, text, dark}) => {
  const a = k(f, from, from + 14) * (1 - k(f, to - 10, to));
  if (a <= 0) return null;
  return (
    <div style={{position: 'absolute', left: 0, right: 0, bottom: 84, textAlign: 'center', opacity: a, transform: `translateY(${(1 - k(f, from, from + 18)) * 18}px)`, zIndex: 40}}>
      <span style={{display: 'inline-block', font: `700 64px ${FONT}`, color: dark ? '#fff' : INK, letterSpacing: 1.5, padding: '10px 34px', borderRadius: 18,
        background: dark ? 'rgba(30,32,34,.62)' : 'rgba(255,255,255,.9)', boxShadow: '0 6px 20px rgba(30,32,34,.06)'}}>{text}</span>
    </div>
  );
};
export const Callout: React.FC<{p: {x: number; y: number}; dx: number; dy: number; a: number; title: string; sub: string; hot?: boolean}> = ({p, dx, dy, a, title, sub, hot}) => {
  if (a <= 0) return null;
  const q = {x: p.x + dx, y: p.y + dy}, left = dx < 0;
  const col = hot ? ORANGE : '#5B5E63';
  return (
    <>
      <svg width={W} height={H} style={{position: 'absolute', inset: 0, opacity: a, zIndex: 30}}>
        <circle cx={p.x} cy={p.y} r={9} fill={col} />
        <path d={`M${p.x} ${p.y} L${q.x} ${q.y} L${q.x + (left ? -48 : 48)} ${q.y}`} stroke={col} strokeWidth={3} fill="none" strokeDasharray={800} strokeDashoffset={800 * (1 - a)} />
      </svg>
      <div style={{position: 'absolute', left: q.x + (left ? -64 : 64), top: q.y, transform: `translate(${left ? '-100%' : '0'}, -50%)`, opacity: a, textAlign: left ? 'right' : 'left', zIndex: 30}}>
        <div style={{font: `800 46px ${FONT}`, color: hot ? ORANGE : INK, whiteSpace: 'nowrap', letterSpacing: 0.5}}>{title}</div>
        <div style={{font: `600 38px ${MONO}`, color: '#55585D', marginTop: 6, whiteSpace: 'nowrap'}}>{sub}</div>
      </div>
    </>
  );
};
/** A keycap that presses on the given frames (browsing with ↓). */
export const KeyCap: React.FC<{f: number; presses: number[]; a: number; label?: string}> = ({f, presses, a, label = '↓'}) => {
  if (a <= 0) return null;
  const down = presses.some(p => f >= p && f < p + 6);
  return (
    <div style={{position: 'absolute', right: 96, bottom: 96, opacity: a, zIndex: 40}}>
      <div style={{width: 112, height: 104, borderRadius: 22, display: 'grid', placeItems: 'center', font: `800 54px ${FONT}`,
        background: down ? '#E3E4E7' : '#fff', color: INK, transform: `translateY(${down ? 7 : 0}px)`,
        boxShadow: down ? '0 3px 0 #B9BBC0, 0 8px 18px rgba(0,0,0,.14)' : '0 10px 0 #C9CACE, 0 18px 30px rgba(0,0,0,.16)'}}>{label}</div>
    </div>
  );
};
export const Backdrop: React.FC<{opacity?: number}> = ({opacity = 1}) => (
  <div style={{position: 'absolute', inset: 0, opacity, background: BG}} />
);

/**
 * Brand captions, lower left: an orange bar, a title and a supporting line. The bar is seen only together with its
 * text (no bar left on its own); consecutive lines overlap by a few frames so the bar carries across a change.
 * Text changes with a short fade and a small rise; nothing bounces or types.
 */
export type Line = {from: number; to: number; title: string; sub?: string};
export const BrandCaption: React.FC<{f: number; lines: Line[]; barFrom?: number; barTo?: number}> = ({f, lines}) => {
  const vis = lines.map(l => k(f, l.from, l.from + 12) * (1 - k(f, l.to - 8, l.to)));
  // the bar bridges a change of line (the next one starts within a few frames), and otherwise leaves with its text
  const sorted = [...lines].sort((a, b) => a.from - b.from);
  const bar = Math.max(0, ...sorted.map((l, i) => {
    const next = sorted[i + 1], end = next && next.from - l.to <= 12 ? next.from + 12 : l.to;
    return k(f, l.from, l.from + 12) * (1 - k(f, end - 8, end));
  }));
  if (bar <= 0.001) return null;
  const first = Math.min(...lines.map(l => l.from));
  return (
    <div style={{position: 'absolute', left: 112, bottom: 104, zIndex: 40}}>
      {/* a soft wash, only noticeable where the caption sits over busy UI */}
      <div style={{position: 'absolute', left: -112, bottom: -104, width: 1150, height: 460, opacity: bar, pointerEvents: 'none',
        background: 'radial-gradient(ellipse 100% 100% at 0% 100%, rgba(244,244,245,.94) 0%, rgba(244,244,245,.8) 38%, rgba(244,244,245,0) 72%)'}} />
      <div style={{position: 'relative', width: 52 * k(f, first, first + 16), height: 5, borderRadius: 3, background: ORANGE, opacity: bar, marginBottom: 20}} />
      <div style={{position: 'relative', height: 118}}>
        {lines.map((l, i) => {
          const a = vis[i];
          if (a <= 0) return null;
          return (
            <div key={i} style={{position: 'absolute', left: 0, top: 0, opacity: a, transform: `translateY(${(1 - k(f, l.from, l.from + 14)) * 10}px)`, whiteSpace: 'nowrap'}}>
              <div style={{font: `700 56px ${FONT}`, color: INK, letterSpacing: 0.5, lineHeight: 1.1}}>{l.title}</div>
              {l.sub && <div style={{font: `500 28px ${FONT}`, color: '#5B5F66', marginTop: 10, letterSpacing: 0.3}}>{l.sub}</div>}
            </div>
          );
        })}
      </div>
    </div>
  );
};
