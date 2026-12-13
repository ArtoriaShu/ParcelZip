// Promo shot 1 — "识破图种": a travel photo that looks perfectly normal turns out to be a block of data
// with a ZIP appended to its tail. The ZIP's orange face match-cuts into the real ParcelZip badge
// "检测到伪装 ZIP（JPEG 图片）". Light studio, physical materials (Three.js), real UI at the end.
// 9.5 s at 30 fps, 1920×1080.
import React, {useMemo} from 'react';
import * as THREE from 'three';
import {ThreeCanvas} from '@remotion/three';
import {useThree} from '@react-three/fiber';
import {AbsoluteFill, Easing, interpolate, staticFile, useCurrentFrame, useVideoConfig} from 'remotion';
import T from '../public/seed-zh/targets.json';
import {Cam, FONT, Lift, MONO, UIWindow, W, H, camera, k, mix, project, uiPoint} from './stage';

export const SEED_FRAMES = 395;
const ORANGE = '#E85D3F';
const INK = '#18181B';
const inOut = Easing.bezier(0.65, 0, 0.35, 1);

// ───────── 3D camera: [frame, position, target, fov] ─────────
type V3 = [number, number, number];
const SHOTS: [number, V3, V3, number][] = [
  [0, [0, 7.2, 5.6], [0, 0, 0], 30],
  [70, [0.8, 6.0, 5.0], [0, 0, 0], 30],
  [112, [-1.4, 2.6, 6.2], [0.3, 0.25, 0], 30],
  [140, [-0.7, 1.6, 7.6], [0.2, 0.3, 0], 30],
  [192, [0.3, 2.2, 8.8], [0.15, 0.3, 0], 30],
  [228, [0.35, 2.15, 8.6], [0.15, 0.3, 0], 30],                 // hold while the labels are read
  [258, [2.7, 0.75, 2.7], [2.35, 0.32, 0], 32],
  [272, [2.42, 0.36, 0.92], [2.42, 0.32, 0], 34],
];
const shotAt = (f: number) => {
  let i = 0;
  while (i < SHOTS.length - 2 && f >= SHOTS[i + 1][0]) i++;
  const a = SHOTS[i], b = SHOTS[i + 1];
  const t = interpolate(f, [a[0], b[0]], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: inOut});
  const lerp3 = (p: V3, q: V3) => p.map((v, j) => mix(v, q[j], t)) as V3;
  return {pos: lerp3(a[1], b[1]), target: lerp3(a[2], b[2]), fov: mix(a[3], b[3], t)};
};
const CameraRig: React.FC<{f: number}> = ({f}) => {
  const {camera: cam} = useThree();
  const s = shotAt(f);
  cam.position.set(...s.pos);
  (cam as THREE.PerspectiveCamera).fov = s.fov;
  cam.lookAt(...s.target);
  (cam as THREE.PerspectiveCamera).updateProjectionMatrix();
  return null;
};
/** Project a world point with the same camera, for HTML overlays. */
const toScreen = (f: number, p: V3) => {
  const s = shotAt(f);
  const c = new THREE.PerspectiveCamera(s.fov, W / H, 0.1, 100);
  c.position.set(...s.pos); c.lookAt(...s.target); c.updateMatrixWorld(); c.updateProjectionMatrix();
  const v = new THREE.Vector3(...p).project(c);
  return {x: (v.x + 1) / 2 * W, y: (1 - v.y) / 2 * H};
};

// ───────── geometry over time ─────────
const PW = 3.2, PD = 2.4;                        // photo width (x) and depth (z)
const ZW = 1.55;                                 // ZIP block width
const layout = (f: number, fps: number) => {
  // falls under gravity, touches down at frame 16, then two small bounces — never below the desk
  const fall = k(f, 0, 16, Easing.in(Easing.quad));
  const bounce = f > 16 ? 0.16 * Math.abs(Math.sin(((f - 16) / 9) * Math.PI)) * Math.exp(-(f - 16) / 7) : 0;
  const land = fall;
  void fps;
  const thick = k(f, 104, 136, inOut);             // the print turns out to be a block of data
  const h = mix(0.05, 0.55, thick);
  const split = k(f, 142, 186, Easing.bezier(0.3, 0, 0.1, 1));
  const photoX = mix(0, -0.85, split);
  const seamW = mix(0, 0.34, split);
  const zipX = photoX + PW / 2 - ZW / 2 + mix(0, ZW + seamW, split);   // slides out of the photo's tail
  const lift = k(f, 230, 258, inOut);
  return {land, h, photoX, seamW, zipX, split, lift, dropY: mix(2.0, 0, fall) + bounce, spin: mix(-0.35, 0, k(f, 0, 30))};
};

// ───────── textures (drawn once, deterministic) ─────────
const canvasTex = (w: number, h: number, draw: (g: CanvasRenderingContext2D) => void) => {
  const c = document.createElement('canvas'); c.width = w; c.height = h; draw(c.getContext('2d')!);
  const t = new THREE.CanvasTexture(c); t.colorSpace = THREE.SRGBColorSpace; t.anisotropy = 8; return t;
};
const usePhoto = () => useMemo(() => canvasTex(3200, 2400, g => {
  g.scale(2, 2);
  g.fillStyle = '#FBFBF9'; g.fillRect(0, 0, 1600, 1200);
  const x0 = 56, y0 = 56, w = 1488, h = 1088;
  const sky = g.createLinearGradient(0, y0, 0, y0 + h);
  sky.addColorStop(0, '#2B2350'); sky.addColorStop(0.42, '#B9506A'); sky.addColorStop(0.62, '#F08A55'); sky.addColorStop(0.66, '#FFD29A'); sky.addColorStop(1, '#3B2A4A');
  g.fillStyle = sky; g.fillRect(x0, y0, w, h);
  const sun = g.createRadialGradient(1040, 690, 0, 1040, 690, 150); sun.addColorStop(0, '#FFF3D6'); sun.addColorStop(0.35, '#FFD08A'); sun.addColorStop(1, 'rgba(255,190,120,0)');
  g.fillStyle = sun; g.beginPath(); g.arc(1040, 690, 150, 0, 7); g.fill();
  g.fillStyle = '#2A1E3C';
  g.beginPath(); g.moveTo(x0, 760); [[200, 640], [360, 700], [520, 600], [700, 720], [860, 690], [x0 + w, 735]].forEach(([x, y]) => g.lineTo(x, y)); g.lineTo(x0 + w, y0 + h); g.lineTo(x0, y0 + h); g.fill();
  g.fillStyle = 'rgba(255,214,160,.55)';
  for (let i = 0; i < 14; i++) g.fillRect(960 + Math.sin(i * 1.7) * 60, 790 + i * 22, 160 - i * 8, 4);
  g.fillStyle = 'rgba(255,255,255,.06)';
  for (let i = 0; i < 900; i++) g.fillRect((i * 7919) % w + x0, (i * 104729) % h + y0, 2, 2);
}), []);
const useData = (dark: boolean) => useMemo(() => canvasTex(512, 256, g => {
  g.fillStyle = dark ? '#2E2E34' : '#E9E9EC'; g.fillRect(0, 0, 512, 256);
  g.fillStyle = dark ? 'rgba(255,255,255,.22)' : 'rgba(24,24,27,.16)';
  for (let y = 10; y < 256; y += 14) for (let x = 6 + (y % 28 ? 0 : 6); x < 512; x += 12) g.fillRect(x, y, 6, 3);
}), [dark]);
const useZip = () => useMemo(() => ({
  top: canvasTex(1024, 1536, g => {
    g.scale(2, 2);
    g.fillStyle = ORANGE; g.fillRect(0, 0, 512, 768);
    for (let y = 0; y < 768; y += 28) { g.fillStyle = '#FFC3B3'; g.fillRect(232, y, 24, 14); g.fillRect(256, y + 14, 24, 14); }
    g.fillStyle = '#FBFBF9'; g.beginPath(); g.roundRect(214, 520, 84, 150, 18); g.fill();
  }),
  front: canvasTex(1024, 360, g => {
    g.scale(2, 2);
    g.fillStyle = '#D94F32'; g.fillRect(0, 0, 512, 180);
    g.fillStyle = '#FFF'; g.font = `800 86px ${MONO}`; g.textAlign = 'center'; g.textBaseline = 'middle'; g.fillText('ZIP', 256, 96);
  }),
}), []);
const useGrid = () => useMemo(() => {
  const t = canvasTex(1024, 1024, g => {
    const r = g.createRadialGradient(512, 512, 0, 512, 512, 512); r.addColorStop(0, '#F7F7F8'); r.addColorStop(1, '#EDEDEF');
    g.fillStyle = r; g.fillRect(0, 0, 1024, 1024);
    g.strokeStyle = 'rgba(24,24,27,.07)'; g.lineWidth = 2;
    for (let i = 0; i <= 1024; i += 64) { g.beginPath(); g.moveTo(i, 0); g.lineTo(i, 1024); g.stroke(); g.beginPath(); g.moveTo(0, i); g.lineTo(1024, i); g.stroke(); }
  });
  t.wrapS = t.wrapT = THREE.RepeatWrapping; t.repeat.set(4, 4); return t;
}, []);
const useBlob = () => useMemo(() => canvasTex(256, 256, g => {
  const r = g.createRadialGradient(128, 128, 10, 128, 128, 128); r.addColorStop(0, 'rgba(0,0,0,.5)'); r.addColorStop(1, 'rgba(0,0,0,0)');
  g.fillStyle = r; g.fillRect(0, 0, 256, 256);
}), []);

// ───────── the 3D scene ─────────
const Scene: React.FC<{f: number}> = ({f}) => {
  const {fps} = useVideoConfig();
  const L = layout(f, fps);
  const photo = usePhoto(), dataLight = useData(false), dataDark = useData(true), zip = useZip(), grid = useGrid(), blob = useBlob();
  const paper = useMemo(() => new THREE.MeshStandardMaterial({color: '#FBFBF9', roughness: 0.9}), []);
  const photoMats = useMemo(() => {
    const side = new THREE.MeshStandardMaterial({map: dataLight, roughness: 0.85});
    return [side, side, new THREE.MeshStandardMaterial({map: photo, roughness: 0.55}), paper, side, side];
  }, [photo, dataLight, paper]);
  const zipMats = useMemo(() => {
    const side = new THREE.MeshStandardMaterial({color: '#D94F32', roughness: 0.6});
    return [side, side, new THREE.MeshStandardMaterial({map: zip.top, roughness: 0.5}), side, new THREE.MeshStandardMaterial({map: zip.front, roughness: 0.55}), side];
  }, [zip]);
  const y = L.dropY + L.h / 2;
  const seamGlow = L.split > 0 ? Math.sin(Math.min(1, L.split) * Math.PI) : 0;
  return (
    <>
      <CameraRig f={f} />
      <hemisphereLight args={['#ffffff', '#d9d9de', 1.1]} />
      <directionalLight position={[-3, 7, 4]} intensity={2.1} castShadow shadow-mapSize={[2048, 2048]} shadow-camera-left={-6} shadow-camera-right={6}
        shadow-camera-top={6} shadow-camera-bottom={-6} shadow-radius={8} shadow-bias={-0.0004} />
      <directionalLight position={[5, 3, -2]} intensity={0.6} color="#FFE6DC" />
      {/* floor */}
      <mesh rotation={[-Math.PI / 2, 0, 0]} position={[0, 0, 0]} receiveShadow><planeGeometry args={[40, 40]} /><meshStandardMaterial map={grid} roughness={1} /></mesh>
      <mesh rotation={[-Math.PI / 2, 0, 0]} position={[0, 0.002, 0]} receiveShadow><planeGeometry args={[40, 40]} /><shadowMaterial opacity={0.12} /></mesh>
      {/* soft contact shadows */}
      <mesh rotation={[-Math.PI / 2, 0, 0]} position={[L.photoX, 0.004, 0.05]} scale={[PW * 1.35, PD * 1.4, 1]}>
        <planeGeometry /><meshBasicMaterial map={blob} transparent opacity={mix(0.15, 0.55, L.land) * (1 - L.dropY / 4)} depthWrite={false} />
      </mesh>
      {L.split > 0 && <mesh rotation={[-Math.PI / 2, 0, 0]} position={[L.zipX, 0.005, 0.05]} scale={[ZW * 1.5, PD * 1.4, 1]}>
        <planeGeometry /><meshBasicMaterial map={blob} transparent opacity={0.45 * (1 - L.lift * 0.5)} depthWrite={false} /></mesh>}
      {/* the photo (JPEG data) */}
      <mesh position={[L.photoX, y, 0]} rotation={[0, L.spin, 0]} scale={[PW, L.h, PD]} material={photoMats} castShadow receiveShadow>
        <boxGeometry />
      </mesh>
      {/* boundary between the image data and the appended archive */}
      {L.seamW > 0.001 && (
        <mesh position={[L.photoX + PW / 2 + L.seamW / 2, y, 0]} scale={[L.seamW, L.h * 0.9, PD * 0.9]} castShadow>
          <boxGeometry /><meshStandardMaterial map={dataDark} roughness={0.8} emissive={ORANGE} emissiveIntensity={0.25 * seamGlow} />
        </mesh>
      )}
      {/* the appended ZIP, hidden inside the photo until it slides out of the tail */}
      {L.split > 0 && (
        <mesh position={[L.zipX, y * 0.995 + L.lift * 0.32, 0]} rotation={[0, -L.lift * 0.12, 0]} scale={[ZW, L.h * 0.97, PD * 0.97]} material={zipMats} castShadow>
          <boxGeometry />
        </mesh>
      )}
    </>
  );
};

// ───────── HTML overlays ─────────
const Callout: React.FC<{f: number; from: V3; dx: number; dy: number; a: number; title: string; sub: string; hot?: boolean}> = ({f, from, dx, dy, a, title, sub, hot}) => {
  if (a <= 0) return null;
  const p = toScreen(f, from), q = {x: p.x + dx, y: p.y + dy};
  const col = hot ? ORANGE : '#62626B';
  return (
    <>
      <svg width={W} height={H} style={{position: 'absolute', inset: 0, opacity: a}}>
        <circle cx={p.x} cy={p.y} r={6} fill={col} />
        <path d={`M${p.x} ${p.y} L${q.x} ${q.y} L${q.x + (dx < 0 ? -40 : 40)} ${q.y}`} stroke={col} strokeWidth={2} fill="none"
          strokeDasharray={600} strokeDashoffset={600 * (1 - a)} />
      </svg>
      <div style={{position: 'absolute', left: q.x + (dx < 0 ? -52 : 52), top: q.y, transform: `translate(${dx < 0 ? '-100%' : '0'}, -50%)`, opacity: a, textAlign: dx < 0 ? 'right' : 'left'}}>
        <div style={{font: `700 26px ${FONT}`, color: hot ? ORANGE : INK, whiteSpace: 'nowrap'}}>{title}</div>
        <div style={{font: `500 19px ${MONO}`, color: '#77777E', marginTop: 4, whiteSpace: 'nowrap', letterSpacing: 0.5}}>{sub}</div>
      </div>
    </>
  );
};
const Caption: React.FC<{f: number; from: number; to: number; text: string}> = ({f, from, to, text}) => {
  const a = k(f, from, from + 14) * (1 - k(f, to - 10, to));
  if (a <= 0) return null;
  return (
    <div style={{position: 'absolute', left: 0, right: 0, bottom: 92, textAlign: 'center', opacity: a, transform: `translateY(${(1 - k(f, from, from + 18)) * 16}px)`,
      font: `700 46px ${FONT}`, color: INK, letterSpacing: 1}}>{text}</div>
  );
};

// ───────── the real UI after the match cut ─────────
const UI_CAM = camera([
  [272, {x: -571, y: 427, rx: 2, ry: -2, zoom: 2.2}],
  [294, {x: -560, y: 425, rx: 2, ry: -2, zoom: 2.1}],
  [336, {x: -560, y: 425, rx: 2, ry: -2, zoom: 2.22}],     // hold: the badge is read here
  [366, {x: -60, y: 40, rx: 5, ry: -7, zoom: 0.92}],
  [395, {x: -50, y: 40, rx: 5, ry: -7, zoom: 0.95}],
]);
const rectToScreen = (c: Cam, r: number[]) => {
  const a = uiPoint(r[0], r[1]), b = uiPoint(r[0] + r[2], r[1] + r[3]);
  const p = project(c, a.x, a.y, 0), q = project(c, b.x, b.y, 0);
  return {x: p.x, y: p.y, w: q.x - p.x, h: q.y - p.y};
};
const RealUI: React.FC<{f: number}> = ({f}) => {
  if (f < 262) return null;
  const c = UI_CAM(f);
  const badge = rectToScreen(c, T.badge);
  // the orange ZIP face fills the frame, then shrinks into the real "检测到伪装 ZIP" badge
  const fill = k(f, 262, 272);
  const shrink = k(f, 272, 290, Easing.bezier(0.6, 0, 0.2, 1));
  const box = {x: mix(0, badge.x, shrink), y: mix(0, badge.y, shrink), w: mix(W, badge.w, shrink), h: mix(H, badge.h, shrink)};
  const win = k(f, 274, 288);
  // the badge, then the nested-archive banner, float up out of the window instead of being circled
  const liftBadge = k(f, 291, 306) * (1 - k(f, 336, 350));
  const liftBanner = k(f, 368, 384);
  const shot = staticFile('seed-zh/s1.png');
  return (
    <AbsoluteFill>
      <AbsoluteFill style={{opacity: win, background: '#F4F4F5', backgroundImage: 'linear-gradient(rgba(24,24,27,.045) 1px, transparent 1px), linear-gradient(90deg, rgba(24,24,27,.045) 1px, transparent 1px)', backgroundSize: '48px 48px'}} />
      <UIWindow c={c} src={shot} opacity={win} dim={Math.max(liftBadge, liftBanner)}
        slots={[{rect: T.badge, t: liftBadge, pad: 5, radius: 12}, {rect: T.banner, t: liftBanner, pad: 2, radius: 8}]} />
      <div style={{position: 'absolute', left: box.x, top: box.y, width: box.w, height: box.h, background: ORANGE, borderRadius: mix(0, 8, shrink),
        opacity: fill * (1 - k(f, 288, 296))}} />
      <Lift c={c} src={shot} rect={T.badge} t={liftBadge} pad={5} radius={12} />
      <Lift c={c} src={shot} rect={T.banner} t={liftBanner} pad={2} radius={8} />
    </AbsoluteFill>
  );
};

export const SeedShot: React.FC = () => {
  const f = useCurrentFrame();
  const {fps} = useVideoConfig();
  const L = layout(f, fps);
  const photoTopLeft: V3 = [L.photoX - PW / 2 + 0.25, L.dropY + L.h, PD / 2 - 0.2];
  return (
    <AbsoluteFill style={{background: '#F4F4F5', fontFamily: FONT}}>
      {f < 276 && (
        <ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}>
          <Scene f={f} />
        </ThreeCanvas>
      )}
      <Callout f={f} from={photoTopLeft} dx={-90} dy={-70} a={k(f, 44, 60) * (1 - k(f, 100, 110))} title="旅行照片.jpg" sub="JPEG 图像 · 783.4 MB" />
      <Callout f={f} from={[L.photoX - 0.6, L.h + 0.02, PD / 2 - 0.3]} dx={-110} dy={-90} a={k(f, 168, 184) * (1 - k(f, 232, 242))} title="JPEG 图像数据" sub="2.1 MB · 照片本身" />
      <Callout f={f} from={[L.zipX + 0.3, L.h + L.lift * 0.32 + 0.02, PD / 2 - 0.3]} dx={110} dy={-110} a={k(f, 176, 192) * (1 - k(f, 232, 242))} title="ZIP 压缩包" sub="781.3 MB · 接在文件尾部" hot />
      <Caption f={f} from={22} to={118} text="一张普通的照片？" />
      <Caption f={f} from={150} to={262} text="照片后面，还藏着一个包。" />
      <RealUI f={f} />
    </AbsoluteFill>
  );
};
