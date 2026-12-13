// Transition demo (≈8 s): nested unboxing → file cards → the real app, in ONE space.
// The app window is still the real capture drawn by the browser (so its text stays sharp), but it now stands in the
// 3D studio: its four corners are projected with the same camera as the boxes and the page is mapped onto them with
// a homography (CSS matrix3d). The cards line up exactly where the filmstrip tiles are, the window arrives behind
// them, the cards dissolve into the real thumbnails and the camera pulls back to show the whole app.
// Layers, back to front: studio (desk, boxes, cards, shadows) · the app window · boxes and cards again (so they
// stay in front of the window) · captions.
import React, {useMemo} from 'react';
import * as THREE from 'three';
import {ThreeCanvas} from '@remotion/three';
import {AbsoluteFill, Easing, Img, staticFile, useCurrentFrame} from 'remotion';
import {Backdrop, Blob, BrandCaption, CameraRig, Studio3, StudioLights, ORANGE, V3, W, H, inOut, k, mix, shot3, toScreen, useDataTex, usePhotoTex} from './kit';
import {CARDS, Flaps, Walls, cardTex} from './props';
import type {Line} from './kit';

export const DEMO_FRAMES = 246;

// ── the window in world space: 1 UI px = 0.01 units, so a 50 px filmstrip tile is a 0.5 card ──
const UPX = 0.01, UI_W = 1600, UI_H = 975;
const STRIDE = 0.56, TILE = 0.5, ROW_Y = 3.25, ROW_Z = 0.2;
const TILE0 = {u: 1088 + 35, v: 879 + 35};                 // centre of the first filmstrip tile (UI px)
const WX0 = -(TILE0.u + 4 * 56) * UPX;                      // tile 4 sits at x = 0, under the middle card
const WYT = ROW_Y + TILE0.v * UPX;                          // the tile row sits at the card row's height
const WZ = ROW_Z - 0.02;                                    // just behind the cards
const WIN_W = UI_W * UPX, WIN_H = UI_H * UPX;

// camera: the unboxing, square on the card row, then out and across to the whole app (leaving the lower left free)
const ROW_D = (STRIDE * (H / 2)) / Math.tan((15 * Math.PI) / 180) / 156;   // same framing as the real filmstrip close-up
const rowCam = (d: number): [V3, V3] => [[0, ROW_Y + d * 0.208, ROW_Z + d * 0.978], [0, ROW_Y, ROW_Z]];
const WIDE_T: V3 = [WX0 + WIN_W / 2 - 2.6, WYT - WIN_H / 2 - 1.1, WZ];
const at = shot3([
  [0, [0, 6.3, 9.3], [0, 1.15, 0], 30],
  [60, [2.95, 5.7, 8.7], [0, 1.65, 0], 30],
  [106, [0.9, 4.8, 9.2], [0, 2.3, 0], 30],
  [132, ...rowCam(ROW_D), 30],
  [168, ...rowCam(ROW_D * 1.04), 30],
  [222, [WIDE_T[0] + 1.2, WIDE_T[1] + 4.4, WIDE_T[2] + 26.5], WIDE_T, 30],
  [246, [WIDE_T[0] + 1.0, WIDE_T[1] + 4.2, WIDE_T[2] + 25.9], WIDE_T, 30],
]);
/** Where this shot (the film's shot 4) ends: the whole app, the lower left left free for the captions. */
export const CAM_WIDE_B: [V3, V3] = [[WIDE_T[0] + 1.0, WIDE_T[1] + 4.2, WIDE_T[2] + 25.9], WIDE_T];
export const DEMO_LINES: Line[] = [
  {from: 10, to: 136, title: '层层深入。', sub: '无需逐层手动解压，直接浏览内层文件'},
  {from: 170, to: 300, title: '内容，一目了然。', sub: '识别并呈现不同文件类型'},
];

// ── timing ──
const t = (f: number) => ({
  lid1: k(f, 4, 22, inOut), lidBack: k(f, 66, 100, inOut),
  rise2: k(f, 18, 38, inOut), open2: k(f, 28, 46, Easing.out(Easing.back(1.3))),
  rise3: k(f, 40, 60, inOut), open3: k(f, 50, 68, Easing.out(Easing.back(1.3))),
  line: k(f, 104, 132, inOut),
  win: k(f, 118, 150, Easing.bezier(0.2, 0.7, 0.2, 1)),      // the window comes forward from behind
  sink: k(f, 134, 176, inOut),                                // the boxes go down out of the way
});
const dissolve = (f: number, i: number) => k(f, 152 + i * 2, 166 + i * 2);   // card i hands over to the real tile

const Scene: React.FC<{f: number; front?: boolean}> = ({f, front}) => {
  const photo = usePhotoTex(), data = useDataTex(false);
  const mats = useMemo(() => ({
    paper: new THREE.MeshStandardMaterial({map: data, roughness: 0.85}),
    lid: [new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({map: photo, roughness: 0.55}),
      new THREE.MeshStandardMaterial({map: photo, roughness: 0.6}), new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({color: '#F4F4F2'})],
    zip: new THREE.MeshStandardMaterial({color: ORANGE, roughness: 0.55}),
    zipDeep: new THREE.MeshStandardMaterial({color: '#E2602D', roughness: 0.6}),
    dark: new THREE.MeshStandardMaterial({color: '#2A2C30', roughness: 0.5}),
  }), [photo, data]);
  const cardMats = useMemo(() => CARDS.map(c => new THREE.MeshBasicMaterial({map: cardTex(c), transparent: true, side: THREE.DoubleSide})), []);
  const T = t(f);
  const B1 = {w: 3.6, h: 1.0, d: 2.7}, B2 = {w: 2.4, h: 0.78, d: 1.75}, B3 = {w: 1.45, h: 0.62, d: 1.05};
  const y2 = mix(0.06, 0.75, T.rise2), y3 = y2 + mix(0.06, 0.62, T.rise3);
  const cam = at(f);
  cardMats.forEach((m, i) => { m.opacity = 1 - dissolve(f, i); });
  return (
    <>
      <CameraRig at={at} f={f} />
      {front ? <StudioLights /> : <Studio3 />}
      {!front && <Blob x={0} z={0} w={B1.w * 1.4} d={B1.d * 1.5} o={0.5 * (1 - T.sink)} />}
      {/* a soft shadow on the desk under the floating window */}
      {!front && <Blob x={WX0 + WIN_W / 2} z={WZ - 0.4} w={WIN_W * 1.1} d={3.2} o={0.22 * T.win} />}
      <group position={[0, -4.2 * T.sink, 0]} visible={T.sink < 1}>
        <Walls {...B1} mat={mats.paper} />
        {/* the photo lid lies back behind the box; once the window is there only the back layer draws it, so the window covers it */}
        {(!front || T.win < 0.01) && (
          <group position={[0, B1.h, -B1.d / 2]} rotation={[-T.lid1 * 1.95 - T.lidBack * 1.05, 0, 0]}>
            <mesh position={[0, 0.03, B1.d / 2]} scale={[B1.w, 0.06, B1.d]} material={mats.lid} castShadow><boxGeometry /></mesh>
          </group>
        )}
        <group position={[0, y2, 0]}>
          <Walls {...B2} mat={mats.zipDeep} />
          <Flaps {...B2} mat={mats.zip} open={T.open2} />
          <mesh position={[0, B2.h * 0.5, B2.d / 2 + 0.003]}><planeGeometry args={[0.06, B2.h * 0.8]} /><meshBasicMaterial color="#FFD0BE" /></mesh>
        </group>
        <group position={[0, y3, 0]}>
          <Walls {...B3} mat={mats.dark} />
          <Flaps {...B3} mat={mats.dark} open={T.open3} />
          <mesh position={[B3.w * 0.2, B3.h * 0.5, B3.d / 2 + 0.004]}><planeGeometry args={[0.22, B3.h * 0.62]} /><meshStandardMaterial color={ORANGE} /></mesh>
        </group>
      </group>
      {CARDS.map((_, i) => {
        const t0 = 64 + i * 4, fly = k(f, t0, t0 + 30, Easing.bezier(0.2, 0.7, 0.2, 1));
        if (fly <= 0 || dissolve(f, i) >= 1) return null;
        const n = CARDS.length, u = i / (n - 1) - 0.5;
        const fan: V3 = [u * 5.6, 3.05 + Math.cos(u * Math.PI) * 0.35, -0.2 - Math.abs(u) * 0.8];
        const row: V3 = [(i - (n - 1) / 2) * STRIDE, ROW_Y, ROW_Z];
        const target: V3 = [mix(fan[0], row[0], T.line), mix(fan[1], row[1], T.line), mix(fan[2], row[2], T.line)];
        const start: V3 = [0, y3 + 0.4, 0];
        const p: V3 = [mix(start[0], target[0], fly), mix(start[1], target[1], fly) + Math.sin(fly * Math.PI) * 0.6, mix(start[2], target[2], fly)];
        // fanned out they face the camera; in the row they face forward like the tiles they become
        const look = new THREE.Object3D(); look.position.set(...p); look.lookAt(...cam.pos);
        const q = look.quaternion.clone().slerp(new THREE.Quaternion(), T.line);
        const s = mix(0.25, 1, fly) * mix(1.15, 1, T.line);
        return (
          <mesh key={i} position={p} quaternion={q} scale={[TILE * s, TILE * s, 1]} material={cardMats[i]} castShadow={!front}>
            <planeGeometry />
          </mesh>
        );
      })}
    </>
  );
};

// ── the window: a homography from the page's rectangle to its four projected corners ──
const solve = (A: number[][], b: number[]) => {
  const n = b.length, M = A.map((r, i) => [...r, b[i]]);
  for (let c = 0; c < n; c++) {
    let p = c; for (let r = c + 1; r < n; r++) if (Math.abs(M[r][c]) > Math.abs(M[p][c])) p = r;
    [M[c], M[p]] = [M[p], M[c]];
    for (let r = 0; r < n; r++) if (r !== c) { const m = M[r][c] / M[c][c]; for (let j = c; j <= n; j++) M[r][j] -= m * M[c][j]; }
  }
  return M.map((r, i) => r[n] / r[i]);
};
const matrix3d = (w: number, h: number, q: {x: number; y: number}[]) => {
  const src = [[0, 0], [w, 0], [w, h], [0, h]], A: number[][] = [], b: number[] = [];
  src.forEach(([x, y], i) => {
    A.push([x, y, 1, 0, 0, 0, -q[i].x * x, -q[i].x * y]); b.push(q[i].x);
    A.push([0, 0, 0, x, y, 1, -q[i].y * x, -q[i].y * y]); b.push(q[i].y);
  });
  const [a0, a1, a2, b0, b1, b2, c0, c1] = solve(A, b);
  return `matrix3d(${[a0, b0, 0, c0, a1, b1, 0, c1, 0, 0, 1, 0, a2, b2, 0, 1].map(v => v.toFixed(9)).join(',')})`;
};
const EW = UI_W * 2, EH = UI_H * 2;                          // laid out at 2× so the 4K raster matches the 4× capture
const AppWindow: React.FC<{f: number}> = ({f}) => {
  const T = t(f);
  if (T.win <= 0.001) return null;
  const z = mix(WZ - 4, WZ, T.win), y = mix(-1.2, 0, T.win);
  const corners: V3[] = [[WX0, WYT + y, z], [WX0 + WIN_W, WYT + y, z], [WX0 + WIN_W, WYT - WIN_H + y, z], [WX0, WYT - WIN_H + y, z]];
  const q = corners.map(c => toScreen(at, f, c));
  return (
    <div style={{position: 'absolute', left: 0, top: 0, width: EW, height: EH, transformOrigin: '0 0', transform: matrix3d(EW, EH, q), opacity: T.win,
      borderRadius: 40, overflow: 'hidden', boxShadow: '0 0 0 3px rgba(0,0,0,.07), 0 90px 160px -60px rgba(30,32,34,.35)', background: '#fff'}}>
      <Img src={staticFile('promo-zh/inner.png')} style={{width: '100%', height: '100%', display: 'block'}} />
    </div>
  );
};

export const DemoTransition: React.FC<{captions?: boolean}> = ({captions}) => {
  const f = useCurrentFrame();
  return (
    <AbsoluteFill>
      <Backdrop />
      <AbsoluteFill>
        <ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}><Scene f={f} /></ThreeCanvas>
      </AbsoluteFill>
      <AbsoluteFill><AppWindow f={f} /></AbsoluteFill>
      <AbsoluteFill>
        <ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}><Scene f={f} front /></ThreeCanvas>
      </AbsoluteFill>
      {captions && <BrandCaption f={f} lines={DEMO_LINES} barTo={280} />}
    </AbsoluteFill>
  );
};
