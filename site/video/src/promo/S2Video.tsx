// Promo shot 2 — "后缀可以伪装，格式不会": in the same window, 电影.mp4 is clicked and the app offers to open it as an
// archive. "打开内层压缩包" — and the file itself comes out of its row: a video block that floats in front of the window
// while the window behind it goes soft (blurred, faded). The camera stays at the window's height. The block plays torn,
// an x-ray passes over it, and inside the glass sits a locked 7z.
import React, {useMemo} from 'react';
import * as THREE from 'three';
import {ThreeCanvas} from '@remotion/three';
import {useThree} from '@react-three/fiber';
import {AbsoluteFill, Easing, staticFile, useCurrentFrame} from 'remotion';
import {META, T, TX, UI} from './lang';
import {Pointer, along} from '../stage';
import {Backdrop, Blob, Callout, CameraRig, FONT, INK, ORANGE, Studio3, StudioLights, V3, W, H, canvasTex, inOut, k, mix, shot3, toScreen, useDataTex} from './kit';
import {CAM_LIST_A, PhotoBox, WIN_A, key} from './space';
import {Win3D, uiScreen, uiW} from './world';
import type {Line} from './kit';

// the shot's own timeline runs 0–250; the film starts it at 12, where the camera already rests on the row (shot 1 ends there)
export const S2_SKIP = 12, S2_LAST = 250;
export const S2_FRAMES = S2_LAST - S2_SKIP;
export const VW = 3.2, VH = 1.9, VD = 1.4, CY = VH / 2 + 0.02;
export const usePoster = () => useMemo(() => {
  const poster = canvasTex(1600, 950, g => {
    g.fillStyle = '#141518'; g.fillRect(0, 0, 1600, 950);
    const sky = g.createLinearGradient(0, 60, 0, 820); sky.addColorStop(0, '#1C1A33'); sky.addColorStop(0.6, '#5A3550'); sky.addColorStop(1, '#2A2033');
    g.fillStyle = sky; g.fillRect(60, 60, 1480, 760);
    g.fillStyle = 'rgba(255,255,255,.92)'; g.beginPath(); g.arc(800, 440, 120, 0, 7); g.fill();
    g.fillStyle = '#141518'; g.beginPath(); g.moveTo(760, 375); g.lineTo(760, 505); g.lineTo(870, 440); g.fill();
    g.fillStyle = '#fff'; g.font = `700 64px ${FONT}`; g.fillText(TX.mp4, 100, 150);
  });
  // torn frames: the picture slips sideways in bands, with an RGB split and the error strip. Several of them, cycled,
  // so the broken playback visibly keeps failing (one held frame reads as the film itself freezing)
  const TORN = [
    {bands: [[0, 180, 0], [180, 120, 90], [300, 70, -150], [370, 160, 40], [530, 60, 210], [590, 170, -60], [760, 190, 0]], red: 300, cyan: 530},
    {bands: [[0, 140, -40], [140, 160, 60], [300, 90, 170], [390, 120, -90], [510, 110, 30], [620, 150, -180], [770, 180, 20]], red: 220, cyan: 640},
    {bands: [[0, 210, 30], [210, 70, -200], [280, 150, 0], [430, 100, 120], [530, 140, -40], [670, 90, 150], [760, 190, -20]], red: 360, cyan: 470},
    {bands: [[0, 160, 0], [160, 140, 140], [300, 110, -60], [410, 90, -220], [500, 170, 70], [670, 100, -110], [770, 180, 40]], red: 250, cyan: 590},
  ];
  const noise = TORN.map(({bands, red, cyan}) => canvasTex(1600, 950, g => {
    const src = poster.image as HTMLCanvasElement;
    g.fillStyle = '#141518'; g.fillRect(0, 0, 1600, 950);
    for (const [y, h, dx] of bands) g.drawImage(src, 0, y, 1600, h, dx, y, 1600, h);
    g.globalCompositeOperation = 'screen';
    g.fillStyle = 'rgba(255,40,80,.35)'; g.fillRect(0, red, 1600, 70);
    g.fillStyle = 'rgba(40,200,255,.35)'; g.fillRect(0, cyan, 1600, 60);
    g.globalCompositeOperation = 'source-over';
    g.fillStyle = 'rgba(30,32,34,.78)'; g.fillRect(0, 430, 1600, 84);
    g.fillStyle = 'rgba(255,255,255,.92)'; g.font = `600 54px ${FONT}`; g.textAlign = 'center'; g.textBaseline = 'middle'; g.fillText(TX.cantPlay, 800, 472);
  }));
  // the 7z box: front face carries the label and an orange flap, like the ParcelZip mark
  const sevenZ = canvasTex(512, 512, g => {
    g.fillStyle = '#2A2C30'; g.fillRect(0, 0, 512, 512);
    g.fillStyle = ORANGE; g.fillRect(352, 70, 90, 300);
    g.fillStyle = '#fff'; g.font = '800 150px ui-monospace, Menlo, monospace'; g.textAlign = 'center'; g.textBaseline = 'middle'; g.fillText('7z', 170, 150);
  });
  return {poster, noise, sevenZ};
}, []);

const ROW = T['outer.row'], BTN = T['mp4.open'];
const ICON = uiW(WIN_A, 640, ROW[1] + ROW[3] / 2, 0.05);            // the middle of the file's (selected) row, in view
// where the block floats: in front of the window, at its height, a little right of the frame's centre (the caption
// sits at the lower left)
export const REST: V3 = [CAM_LIST_A[1][0] + 0.8, CAM_LIST_A[1][1] - 0.2, CAM_LIST_A[1][2] + 5.7];
/** World y of the block's base (the x-ray runs from its top down to here). */
const BASE = REST[1] - CY;
const CAM_FLOAT: [V3, V3] = [[REST[0] - 0.2, REST[1] + 0.55, REST[2] + 7.6], [REST[0] - 0.5, REST[1] - 0.1, REST[2]]];
/** Three-quarter view of the floating 7z (end of the x-ray); shot 3 starts here. */
export const CAM_7ZF: [V3, V3] = [[REST[0] - 2.5, REST[1] + 1.2, REST[2] + 5.8], [REST[0], REST[1], REST[2] + 0.02]];
// timing
const EMERGE0 = 66, EMERGE1 = 112;
const emerge = (f: number) => k(f, EMERGE0, EMERGE1, Easing.bezier(0.3, 0, 0.2, 1));
// where the video block is while it comes out of its row toward the camera
const blockPos = (f: number): V3 => {
  const e = emerge(f);
  return [mix(ICON[0], REST[0], e), mix(ICON[1], REST[1], e) + Math.sin(e * Math.PI) * 0.7, mix(ICON[2], REST[2], e)];
};
const base = shot3([
  key(0, CAM_LIST_A),
  key(28, CAM_LIST_A),
  key(66, CAM_LIST_A),
  key(124, CAM_FLOAT),                                   // a gentle push in, never down: the block comes to us
  key(150, [[CAM_FLOAT[0][0], CAM_FLOAT[0][1], CAM_FLOAT[0][2] - 0.4], CAM_FLOAT[1]]),
  key(200, CAM_7ZF),
  key(250, CAM_7ZF),
]);
// the block stays in view on its own (it rises from the middle of the row), so the camera just eases in
const at = base;
export const S2_LINES: Line[] = [{from: 160 - S2_SKIP, to: 250 - S2_SKIP, ...TX.s2}];

const GLITCH = 118, SCAN0 = 130, SCAN1 = 154;
const spinAt = (f: number) => mix(-0.55, 0.2, k(f, SCAN0 + 2, 190, inOut));
/** Where the padlock is when this shot ends (shot 3 flies it into the password dialog). */
export const LOCK_LOCAL: V3 = [-0.16, -0.2, 0.56];
export const lockWorld = (f: number): V3 => {
  const s = spinAt(f), [x, y, z] = LOCK_LOCAL;
  return [REST[0] + x * Math.cos(s) + z * Math.sin(s), REST[1] + y, REST[2] - x * Math.sin(s) + z * Math.cos(s)];
};
export const LOCK_END = lockWorld(S2_LAST);
// the window stays where it is; while the block comes out it goes soft behind it (shot 3 brings it back into focus)
const winPlace = (_f: number) => WIN_A;
export const winOpacityS2 = (f: number) => mix(1, 0.5, k(f, 72, 120, inOut));
export const BLUR_S2 = 16;
export const winBlurS2 = (f: number) => BLUR_S2 * k(f, 70, 118, inOut);

const Clipper: React.FC = () => { const {gl} = useThree(); gl.localClippingEnabled = true; return null; };
export const Padlock: React.FC<{open?: number; wiggle?: number}> = ({open = 0, wiggle = 0}) => (
  <group rotation={[0, 0, wiggle]}>
    <mesh><boxGeometry args={[0.36, 0.3, 0.1]} /><meshStandardMaterial color={ORANGE} roughness={0.35} metalness={0.1} /></mesh>
    <mesh position={[0, 0.17 + open * 0.08, 0]} rotation={[0, open * 0.9, 0]}><torusGeometry args={[0.11, 0.028, 16, 32, Math.PI]} /><meshStandardMaterial color="#C9CBD0" metalness={0.7} roughness={0.25} /></mesh>
    <mesh position={[0, -0.02, 0.055]}><cylinderGeometry args={[0.03, 0.03, 0.02, 20]} /><meshStandardMaterial color={INK} /></mesh>
  </group>
);
/** The 7z box with its glass shell; shot 3 shows it sinking away. `lock` false leaves the padlock out. */
export const SevenZ: React.FC<{f: number; glass: number; lock?: boolean; wiggle?: number}> = ({f, glass, lock = true, wiggle = 0}) => {
  const tex = usePoster();
  const boxMats = useMemo(() => {
    const side = new THREE.MeshStandardMaterial({color: '#2A2C30', roughness: 0.55});
    return [side, side, new THREE.MeshStandardMaterial({color: '#383B40', roughness: 0.5}), side, new THREE.MeshStandardMaterial({map: tex.sevenZ, roughness: 0.5}), side];
  }, [tex]);
  return (
    <>
      <mesh scale={[VW, VH, VD]}><boxGeometry /><meshPhysicalMaterial color="#EAF4FF" transparent opacity={0.2 * glass} roughness={0.05} clearcoat={1} depthWrite={false} /></mesh>
      <lineSegments scale={[VW, VH, VD]}>
        <edgesGeometry args={[new THREE.BoxGeometry(1, 1, 1)]} />
        <lineBasicMaterial color="#80858D" transparent opacity={0.9 * glass} />
      </lineSegments>
      <group rotation={[0, spinAt(f), 0]} visible={glass > 0.01}>
        <mesh castShadow material={boxMats}><boxGeometry args={[1.0, 1.0, 1.0]} /></mesh>
        {lock && <group position={LOCK_LOCAL}><Padlock wiggle={wiggle} /></group>}
      </group>
    </>
  );
};

const Scene: React.FC<{f: number; front?: boolean}> = ({f, front}) => {
  const tex = usePoster(), dark = useDataTex(true);
  const beamY = BASE + mix(VH + 0.06, -0.06, k(f, SCAN0, SCAN1, inOut));
  const plane = useMemo(() => new THREE.Plane(new THREE.Vector3(0, -1, 0), 0), []);
  plane.constant = beamY;
  const skin = useMemo(() => {
    const side = new THREE.MeshStandardMaterial({map: dark, roughness: 0.7, clippingPlanes: [plane]});
    const face = new THREE.MeshStandardMaterial({map: tex.poster, roughness: 0.45, clippingPlanes: [plane]});
    return {side, face, mats: [side, side, side, side, face, side]};
  }, [dark, tex, plane]);
  // torn from here on, a new tear every other frame: the scan passes over the broken picture
  skin.face.map = f >= GLITCH ? tex.noise[Math.floor((f - GLITCH) / 2) % tex.noise.length] : tex.poster;
  const glass = k(f, SCAN0 + 2, SCAN1);
  const e = emerge(f);
  const pos = blockPos(f);                                   // out of its row, toward the camera
  const s = mix(0.06, 1, Easing.bezier(0.5, 0, 0.3, 1)(e));
  const tilt = mix(0.35, 0, e);
  const press = f >= GLITCH - 6 && f < GLITCH - 1 ? 0.95 : 1;
  // the failed play: a short "no" shake, like a rejected password field
  const shake = f >= GLITCH && f < GLITCH + 12 ? Math.sin((f - GLITCH) * 1.9) * 0.11 * (1 - (f - GLITCH) / 12) : 0;
  const wiggle = f > 192 && f < 210 ? Math.sin((f - 192) * 1.3) * 0.16 * (1 - (f - 192) / 18) : 0;
  return (
    <>
      <Clipper />
      <CameraRig at={at} f={f} />
      {front ? <StudioLights /> : <Studio3 />}
      {!front && <Blob x={0} z={0.05} w={3.6 * 1.4} d={2.7 * 1.5} o={0.5} />}
      <PhotoBox />
      {f >= EMERGE0 && (
        <group position={[pos[0] + shake, pos[1], pos[2]]} rotation={[tilt * 0.4, -tilt, 0]} scale={[s * press, s * press, s * press]}>
          <mesh scale={[VW, VH, VD]} material={skin.mats} castShadow={glass < 0.3}><boxGeometry /></mesh>
          <SevenZ f={f} glass={glass} wiggle={wiggle} />
        </group>
      )}
      {f > SCAN0 - 2 && f < SCAN1 + 2 && (
        <mesh position={[REST[0], beamY, REST[2]]}><boxGeometry args={[VW + 0.25, 0.018, VD + 0.25]} /><meshBasicMaterial color="#FFE6DA" /></mesh>
      )}
    </>
  );
};

export const S2Video: React.FC = () => {
  const f = useCurrentFrame() + S2_SKIP;
  const P = (p: V3) => toScreen(at, f, p);
  const src = staticFile(`${UI}/${f < 40 ? 'outer' : 'mp4'}.png`);
  const place = winPlace(f);
  const row = uiScreen(at, f, place, ROW[0] + 120, ROW[1] + ROW[3] / 2), btn = uiScreen(at, f, place, BTN[0] + BTN[2] / 2, BTN[1] + BTN[3] / 2);
  const ptr = along([[14, W * 0.66, H * 0.84], [32, row.x, row.y], [40, row.x, row.y], [56, btn.x, btn.y], [66, btn.x, btn.y], [80, btn.x + 30, btn.y + 70]], f);
  return (
    <AbsoluteFill>
      <Backdrop />
      <AbsoluteFill><ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}><Scene f={f} /></ThreeCanvas></AbsoluteFill>
      <AbsoluteFill style={{filter: f > 70 ? `blur(${winBlurS2(f).toFixed(2)}px)` : undefined}}><Win3D at={at} f={f} place={place} src={src} opacity={winOpacityS2(f)} /></AbsoluteFill>
      <AbsoluteFill><ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}><Scene f={f} front /></ThreeCanvas></AbsoluteFill>
      {f >= SCAN0 && f < SCAN1 + 2 && (() => {
        const y = BASE + mix(VH + 0.06, -0.06, k(f, SCAN0, SCAN1, inOut)) + 0.02;
        const a = P([REST[0] - VW / 2 - 0.12, y, REST[2]]), b = P([REST[0] + VW / 2 + 0.12, y, REST[2]]);
        return <div style={{position: 'absolute', left: a.x, width: b.x - a.x, top: a.y - 3, height: 6, borderRadius: 3, background: '#fff',
          boxShadow: '0 0 20px 6px rgba(244,113,61,.8), 0 0 70px 24px rgba(244,113,61,.28)', zIndex: 20}} />;
      })()}
      <Callout p={P([REST[0] + 0.42, REST[1] + 0.5, REST[2] + 0.3])} dx={TX.really7zDx} dy={-160} a={k(f, 158, 170) * (1 - k(f, 236, 248))} title={TX.really7z} sub={`${META.mp4} · ${TX.renamed} · ${TX.encrypted}`} hot />
      <Pointer x={ptr.x} y={ptr.y} f={f} clicks={[38, 64]} opacity={k(f, 14, 20) * (1 - k(f, 70, 80))} />
    </AbsoluteFill>
  );
};
