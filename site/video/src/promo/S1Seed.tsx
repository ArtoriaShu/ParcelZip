// Promo shot 1 — "识破伪装": a travel photo that looks normal is really a block of data with a ZIP appended to its
// tail. The app window comes forward behind the desk, the ZIP block itself flies into the status bar and becomes the
// real detection badge, the badge lifts, and the camera pulls out to the whole window. One space, no cuts.
import React, {useMemo} from 'react';
import * as THREE from 'three';
import {ThreeCanvas} from '@remotion/three';
import {AbsoluteFill, Easing, staticFile, useCurrentFrame} from 'remotion';
import {META, T, TX, UI} from './lang';
import {Backdrop, Blob, Callout, CameraRig, ORANGE, Studio3, StudioLights, V3, W, H, canvasTex, inOut, k, mix, shot3, toScreen, useDataTex, usePhotoTex} from './kit';
import {B1, CAM_LIST_A, PhotoBox, WIN_A, key} from './space';
import {Win3D, lerpPlace, uiW} from './world';
import type {Line} from './kit';

export const S1_FRAMES = 288;
const BADGE = T['outer.badge'];
const BADGE_C = uiW(WIN_A, BADGE[0] + BADGE[2] / 2, BADGE[1] + BADGE[3] / 2);
export const at = shot3([
  [0, [0, 7.2, 5.6], [0, 0, 0], 30],
  [36, [0.8, 6.0, 5.0], [0, 0, 0], 30],
  [64, [-1.4, 2.6, 6.2], [0.3, 0.25, 0], 30],
  [84, [-0.7, 1.6, 7.6], [0.2, 0.3, 0], 30],
  [120, [0.3, 2.2, 8.8], [0.15, 0.3, 0], 30],
  [168, [0.95, 2.35, 8.3], [0.25, 0.3, 0], 30],                 // a slow orbit while the two parts are read
  [198, [-1.6, 3.1, 11.8], [-2.6, 1.6, -1.4], 30],              // back and left: the window arrives behind the desk
  [224, [BADGE_C[0] + 0.3, BADGE_C[1] + 0.85, BADGE_C[2] + 7.0], [BADGE_C[0], BADGE_C[1] + 0.05, BADGE_C[2]], 30],
  [258, [BADGE_C[0] + 0.2, BADGE_C[1] + 0.8, BADGE_C[2] + 6.7], [BADGE_C[0], BADGE_C[1] + 0.05, BADGE_C[2]], 30],
  key(285, CAM_LIST_A),                                          // straight on to the 电影.mp4 row (shot 2 starts here)
  key(288, CAM_LIST_A),
]);
export const S1_LINES: Line[] = [
  {from: 12, to: 66, ...TX.s1[0]},
  {from: 80, to: 190, ...TX.s1[1]},
  {from: 214, to: 284, ...TX.s1[2]},
];

const PW = 3.2, PD = 2.4, ZW = 1.55;
const layout = (f: number) => {
  const fall = k(f, 0, 16, Easing.in(Easing.quad));
  const bounce = f > 16 ? 0.16 * Math.abs(Math.sin(((f - 16) / 9) * Math.PI)) * Math.exp(-(f - 16) / 7) : 0;
  const thick = k(f, 40, 64, inOut);
  const h = mix(0.05, 0.55, thick);
  const split = k(f, 62, 100, Easing.bezier(0.3, 0, 0.1, 1));
  const seamW = mix(0, 0.12, split);
  const settle = k(f, 196, 234, inOut);                      // once the ZIP has left, the photo becomes the box on the desk
  const photoX = mix(mix(0, -0.85, split), 0, settle);
  const zipX = mix(0, -0.85, split) + PW / 2 - ZW / 2 + mix(0, ZW + seamW, split);
  const lift = k(f, 160, 184, inOut);
  return {fall, h, photoX, seamW, zipX, split, lift, settle, dropY: mix(2.0, 0, fall) + bounce, spin: mix(-0.35, 0, k(f, 0, 30))};
};
// the window comes forward from deep in the studio, then stays
const winPlace = (f: number) => lerpPlace({...WIN_A, z: WIN_A.z - 6, yT: WIN_A.yT - 1}, WIN_A, k(f, 150, 190, Easing.bezier(0.2, 0.7, 0.2, 1)));
const winOpacity = (f: number) => k(f, 150, 178);
// the ZIP block flies into the badge and flattens onto it, then hands over to the real pixels
// the ZIP block keeps its shape: it flies, shrinking as a whole, onto the badge's ✦ icon and is taken in there
const FLY0 = 190, FLY1 = 214;
const ICON = uiW(WIN_A, BADGE[0] + 14, BADGE[1] + BADGE[3] / 2, 0.08);
const zipState = (f: number) => {
  const L = layout(f), y = L.dropY + L.h / 2;
  const from: V3 = [L.zipX, y * 0.995 + L.lift * 0.32, 0];
  const t = k(f, FLY0, FLY1, Easing.bezier(0.4, 0, 0.2, 1));
  const p: V3 = [mix(from[0], ICON[0], t), mix(from[1], ICON[1], t) + Math.sin(t * Math.PI) * 1.1, mix(from[2], ICON[2], t)];
  const absorb = k(f, FLY1 - 2, FLY1 + 6, Easing.in(Easing.quad));
  const g = mix(1, 0.13, t) * (1 - absorb);
  const s: V3 = [ZW * g, L.h * 0.97 * g, PD * 0.97 * g];
  return {p, s, rot: mix(-L.lift * 0.12, 0.5, t), fade: absorb, t};
};

const useZip = () => useMemo(() => ({
  top: canvasTex(1024, 1536, g => {
    g.scale(2, 2); g.fillStyle = ORANGE; g.fillRect(0, 0, 512, 768);
    for (let y = 0; y < 768; y += 28) { g.fillStyle = '#FFD0BE'; g.fillRect(232, y, 24, 14); g.fillRect(256, y + 14, 24, 14); }
    g.fillStyle = '#FBFBF9'; g.beginPath(); g.roundRect(214, 520, 84, 150, 18); g.fill();
  }),
  front: canvasTex(1024, 360, g => {
    g.scale(2, 2); g.fillStyle = '#E2602D'; g.fillRect(0, 0, 512, 180);
    g.fillStyle = '#FFF'; g.font = '800 86px ui-monospace, Menlo, monospace'; g.textAlign = 'center'; g.textBaseline = 'middle'; g.fillText('ZIP', 256, 96);
  }),
}), []);

/** `front`: drawn over the window (no desk), so the props stay in front of it; the back layer carries the shadows. */
const Scene: React.FC<{f: number; front?: boolean}> = ({f, front}) => {
  const L = layout(f), Z = zipState(f);
  const photo = usePhotoTex(), dataLight = useDataTex(false), dataDark = useDataTex(true), zip = useZip();
  const photoMats = useMemo(() => {
    const side = new THREE.MeshStandardMaterial({map: dataLight, roughness: 0.85});
    return [side, side, new THREE.MeshStandardMaterial({map: photo, roughness: 0.55}), new THREE.MeshStandardMaterial({color: '#FBFBF9'}), side, side];
  }, [photo, dataLight]);
  const zipMats = useMemo(() => {
    const side = new THREE.MeshStandardMaterial({color: '#E2602D', roughness: 0.6, transparent: true});
    return [side, side, new THREE.MeshStandardMaterial({map: zip.top, roughness: 0.5, transparent: true}), side, new THREE.MeshStandardMaterial({map: zip.front, roughness: 0.55, transparent: true}), side];
  }, [zip]);
  zipMats.forEach(m => { m.opacity = 1 - Z.fade; });
  const y = L.dropY + L.h / 2;
  const glow = L.split > 0 ? Math.sin(Math.min(1, L.split) * Math.PI) : 0;
  // the photo grows into the photo box's proportions while the camera is away, then is drawn as that box
  const pw = mix(PW, B1.w, L.settle), ph = mix(L.h, B1.h + 0.06, L.settle), pd = mix(PD, B1.d, L.settle);
  return (
    <>
      <CameraRig at={at} f={f} />
      {front ? <StudioLights /> : <Studio3 />}
      {!front && <Blob x={L.photoX} z={0.05} w={pw * 1.35} d={pd * 1.4} o={mix(0.15, 0.55, L.fall) * (1 - L.dropY / 4)} />}
      {!front && L.split > 0 && Z.t < 0.3 && <Blob x={L.zipX} z={0.05} w={ZW * 1.5} d={PD * 1.4} o={0.45 * (1 - L.lift * 0.5) * (1 - Z.t / 0.3)} />}
      {!front && <Blob x={WIN_A.x0 + 8} z={WIN_A.z - 0.3} w={17} d={3} o={0.2 * winOpacity(f)} />}
      {f < 248 ? (
        <mesh position={[L.photoX, L.dropY + ph / 2, 0]} rotation={[0, L.spin, 0]} scale={[pw, ph, pd]} material={photoMats} castShadow receiveShadow><boxGeometry /></mesh>
      ) : (
        <PhotoBox />
      )}
      {L.seamW > 0.001 && Z.t < 0.5 && (
        <mesh position={[mix(0, -0.85, L.split) + PW / 2 + L.seamW / 2, y, 0]} scale={[L.seamW * (1 - Z.t * 2), L.h * 0.9, PD * 0.9]} castShadow>
          <boxGeometry /><meshStandardMaterial map={dataDark} roughness={0.8} emissive={ORANGE} emissiveIntensity={0.25 * glow} />
        </mesh>
      )}
      {L.split > 0 && Z.fade < 1 && (
        <mesh position={Z.p} rotation={[0, Z.rot, 0]} scale={Z.s} material={zipMats} castShadow={Z.t < 0.5}><boxGeometry /></mesh>
      )}
    </>
  );
};

export const S1Seed: React.FC = () => {
  const f = useCurrentFrame();
  const L = layout(f);
  const P = (p: V3) => toScreen(at, f, p);
  const badge = k(f, FLY1 - 2, FLY1 + 12) * (1 - k(f, 258, 272));   // the badge lifts as the block is taken in
  return (
    <AbsoluteFill>
      <Backdrop />
      <AbsoluteFill><ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}><Scene f={f} /></ThreeCanvas></AbsoluteFill>
      <AbsoluteFill>
        <Win3D at={at} f={f} place={winPlace(f)} src={staticFile(`${UI}/outer.png`)} opacity={winOpacity(f)} dim={badge}
          slots={[{rect: BADGE, t: badge, pad: 5, radius: 12}]} lifts={[{rect: BADGE, t: badge, pad: 5, radius: 12, grow: 0.45, rise: 1.1}]} />
      </AbsoluteFill>
      <AbsoluteFill><ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}><Scene f={f} front /></ThreeCanvas></AbsoluteFill>
      <Callout p={P([L.photoX - PW / 2 + 0.25, L.dropY + L.h, PD / 2 - 0.2])} dx={-80} dy={-110} a={k(f, 18, 30) * (1 - k(f, 66, 74))} title={TX.jpg} sub={META.total} />
      <Callout p={P([L.photoX - 0.6, L.h + 0.02, PD / 2 - 0.3])} dx={-60} dy={-150} a={k(f, 98, 110) * (1 - k(f, 168, 176))} title={TX.photoItself} sub={`JPEG · ${META.offset}`} />
      <Callout p={P([L.zipX + 0.3, L.h + L.lift * 0.32 + 0.02, PD / 2 - 0.3])} dx={-30} dy={-215} a={k(f, 102, 114) * (1 - k(f, 168, 176))} title={TX.hiddenZip} sub={`${META.zip} · ${TX.appended}`} hot />
    </AbsoluteFill>
  );
};
