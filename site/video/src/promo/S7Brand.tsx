// Promo shot 7 — the boxes close into the brand: a last open box takes in the files, its flaps fold shut and the
// closed cube (an isometric hexagon) hands over to the real logo cube. From there the lockup plays with the same
// curves and timings as the website hero (the brand demo's scheme 1): the orange flap, the slide left, the wordmark,
// the i-dot, the bar and the tagline. When it is done, the repo line extends from the P. Then it holds.
import React, {useMemo} from 'react';
import * as THREE from 'three';
import {ThreeCanvas} from '@remotion/three';
import {useThree} from '@react-three/fiber';
import {AbsoluteFill, Easing, Img, staticFile, useCurrentFrame} from 'remotion';
import {Backdrop, CameraRig, FONT, Studio3, W, H, inOut, k, mix} from './kit';
import {MAC_END, S6_FRAMES, at6} from './S6Platforms';
import {WIN_B} from './space';
import {MAC, TX, UI} from './lang';
import {Place, Pt, matrix3d, quadOf} from './world';
import {DOT, FLAP, GLYPHS, LEFT, RIGHT, TOP, VIEWBOX} from './lockup';

export const S7_FRAMES = 214;
const C = {main: '#1E2022', top: '#262A30', right: '#181A1E', or: '#F4713D'};
// the hero's helpers (site/src/index.html)
const cl = (v: number, a: number, b: number) => Math.max(a, Math.min(b, v));
const pr = (t: number, s: number, e: number) => cl((t - s) / (e - s), 0, 1);
const oC = (x: number) => 1 - (1 - x) ** 3, oQ = (x: number) => 1 - (1 - x) ** 4;
const io = (x: number) => (x < 0.5 ? 4 * x * x * x : 1 - (-2 * x + 2) ** 3 / 2);
const oB = (x: number) => 1 + 2.70158 * (x - 1) ** 3 + 1.70158 * (x - 1) ** 2;
const tr = (x: number, y: number) => `translate(${x.toFixed(2)},${y.toFixed(2)})`;

const LOCK_W = 1400;                       // lockup width on the 1920 stage; the tagline renders at ~45 px
// the hero's viewBox, extended down by one line for the repo row
const VB = VIEWBOX.split(' ').map(Number), VB_H = VB[3] + 62;
const GITHUB = 'M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0016 8c0-4.42-3.58-8-8-8z';

// Where the logo cube sits before it slides left (hero translate +355): its centre on the stage and its size.
// The lockup is LOCK_W wide for VB[2] units, centred at (W/2, 47% H).
const U = LOCK_W / VB[2];
const SVG_X0 = W / 2 - LOCK_W / 2, SVG_Y0 = H * 0.47 - (VB_H * U) / 2;
const CUBE_C = {x: SVG_X0 + (245 + 355 - VB[0]) * U, y: SVG_Y0 + (302.5 - VB[1]) * U};
// an isometric unit cube is √2 wide on screen; the logo's hexagon is 232 units wide
const ZOOM = (232 * U) / Math.SQRT2;
const HANDOFF = 81;                        // frame where the hero timeline takes over at t = 0.58 s (the orange flap)

const INNER = '#3A3D43', FLOOR = '#2C2F34';
const Look: React.FC = () => { const {camera, gl} = useThree(); gl.localClippingEnabled = true; camera.lookAt(0, 0, 0); camera.updateProjectionMatrix(); return null; };
const faces = (px: string, nx: string, py: string, ny: string, pz: string, nz: string) =>
  [px, nx, py, ny, pz, nz].map(c => new THREE.MeshBasicMaterial({color: c}));
const TH = 0.03;
/** A flap hinged on one top edge; `axis` picks the edge, `open` 0→1 swings it up and out. */
const Flap: React.FC<{edge: 'f' | 'b' | 'l' | 'r'; open: number; lift: number; mats: THREE.Material[]}> = ({edge, open, lift, mats}) => {
  const a = 2.95 * open;                     // fully open the flaps lie almost flat outward
  const g = {f: {p: [0, 0.5 + lift, 0.5], r: [a, 0, 0], m: [0, TH / 2, -0.25], s: [1, TH, 0.5]},
    b: {p: [0, 0.5 + lift, -0.5], r: [-a, 0, 0], m: [0, TH / 2, 0.25], s: [1, TH, 0.5]},
    r: {p: [0.5, 0.5 + lift, 0], r: [0, 0, -a], m: [-0.25, TH / 2, 0], s: [0.5, TH, 1]},
    l: {p: [-0.5, 0.5 + lift, 0], r: [0, 0, a], m: [0.25, TH / 2, 0], s: [0.5, TH, 1]}}[edge];
  return (
    <group position={g.p as [number, number, number]} rotation={g.r as [number, number, number]}>
      <mesh position={g.m as [number, number, number]} scale={g.s as [number, number, number]} material={mats}><boxGeometry /></mesh>
    </group>
  );
};
const BoxScene: React.FC<{f: number}> = ({f}) => {
  const m = useMemo(() => ({
    front: faces(INNER, INNER, C.top, INNER, C.main, INNER),
    right: faces(C.right, INNER, C.top, INNER, INNER, INNER),
    back: faces(INNER, INNER, C.top, INNER, INNER, INNER),
    left: faces(INNER, INNER, C.top, INNER, INNER, INNER),
    floor: faces(FLOOR, FLOOR, FLOOR, FLOOR, FLOOR, FLOOR),
    // a shut flap's edges continue the face below them (right face, front face), as on the flat cube
    flap: faces(C.right, INNER, C.top, INNER, C.main, INNER),
    paper: new THREE.MeshBasicMaterial({color: '#FFFFFF'}),
  }), []);
  // the files drop in, then the flaps fold shut: front/back first, then left/right on top. No overshoot: they settle
  // flush, so the closed box is exactly the flat logo cube that takes over from it.
  const fb = 1 - k(f, 40, 56, inOut), lr = 1 - k(f, 49, 63, inOut);
  const cut = useMemo(() => new THREE.Plane(new THREE.Vector3(0, -1, 0), 0.5), []);
  const orange = useMemo(() => new THREE.MeshBasicMaterial({color: C.or, side: THREE.DoubleSide, clippingPlanes: [cut]}), [cut]);
  cut.constant = 0.5 - 2 * TH * Math.min(1, lr * 4);
  return (
    <>
      <Look />
      <mesh position={[0, -0.5 + TH / 2, 0]} scale={[1, TH, 1]} material={m.floor}><boxGeometry /></mesh>
      {/* the walls stop two flap thicknesses short of the top, so the shut flaps finish level with it (a unit cube) */}
      <mesh position={[0, -TH, 0.5 - TH / 2]} scale={[1, 1 - 2 * TH, TH]} material={m.front}><boxGeometry /></mesh>
      <mesh position={[0.5 - TH / 2, -TH, 0]} scale={[TH, 1 - 2 * TH, 1]} material={m.right}><boxGeometry /></mesh>
      <mesh position={[0, -TH, -0.5 + TH / 2]} scale={[1, 1 - 2 * TH, TH]} material={m.back}><boxGeometry /></mesh>
      <mesh position={[-0.5 + TH / 2, -TH, 0]} scale={[TH, 1 - 2 * TH, 1]} material={m.left}><boxGeometry /></mesh>
      <Flap edge="f" open={fb} lift={-2 * TH} mats={m.flap} />
      <Flap edge="b" open={fb} lift={-2 * TH} mats={m.flap} />
      <Flap edge="l" open={lr} lift={-TH} mats={m.flap} />
      <Flap edge="r" open={lr} lift={-TH} mats={m.flap} />
      {/* the orange flap on the box's right face: the same shape the logo carries. Its tip reaches the top edge, which
          only exists once the right flap is shut, so it is cut at the wall's top until then */}
      <mesh position={[0.5 + 0.002, 0, 0]} rotation={[0, Math.PI / 2, 0]} material={orange}><shapeGeometry args={[FLAP_SHAPE]} /></mesh>
    </>
  );
};

// ── the solid closed box, drawn flat, and how it opens out into the logo (vertex for vertex) ──
type P2 = [number, number];
const SOLID: Record<string, P2[]> = {
  top: [[245, 171], [361.05, 238], [245, 305], [128.95, 238]],
  left: [[128.95, 238], [128.95, 372], [245, 439], [245, 305]],
  hole: [[182.55, 341.05], [182.55, 341.05], [182.55, 341.05], [182.55, 341.05]],
  right: [[361.05, 238], [361.05, 372], [245, 439], [245, 398.1], [316.02, 357.15], [316.02, 301.44], [292.44, 277.6]],
  flap: [[292.44, 277.6], [316.02, 301.44], [316.02, 357.15], [245, 398.1], [245, 321], [245, 310]],
};
const LOGO: Record<string, P2[]> = {
  top: [[245, 171], [352.2, 232.89], [245, 294.78], [137.8, 232.89]],
  left: [[128.95, 248.22], [128.95, 372], [236.15, 433.89], [236.15, 310.11]],
  hole: [[144.12, 274.49], [144.12, 363.24], [220.98, 407.62], [220.98, 318.87]],
  right: [[361.05, 248.22], [361.05, 372], [253.85, 433.89], [253.85, 393.04], [316.02, 357.15], [316.02, 301.44], [292.44, 287.83]],
  flap: [[292.44, 287.83], [316.02, 301.44], [316.02, 357.15], [253.85, 393.04], [253.85, 321.06], [244.37, 315.58]],
};
const poly = (key: string, m: number) => 'M ' + SOLID[key].map((p, i) => `${mix(p[0], LOGO[key][i][0], m).toFixed(2)} ${mix(p[1], LOGO[key][i][1], m).toFixed(2)}`).join(' L ') + ' Z';
// the flap on the 3D box's right face, in face units: u from the front edge (0) to the back (1), v down from the top edge
const FLAP_SHAPE = (() => {
  const sh = new THREE.Shape();
  SOLID.flap.forEach(([x, y], i) => {
    const u = (x - 245) / 116.05, v = (y - (305 - 67 * u)) / 134;
    const px = u - 0.5, py = 0.5 - v;
    if (i === 0) sh.moveTo(px, py); else sh.lineTo(px, py);
  });
  return sh;
})();

// ── the two windows from shot 6 shrink toward the open box and drop in ──
const RIM_Y = CUBE_C.y - 0.408 * ZOOM + 6;                 // the left/right corners of the box's open top
const IntoBox: React.FC<{f: number; place: Place; src: string; dx: number; delay: number}> = ({f, place, src, dx, delay}) => {
  const from = quadOf(at6, S6_FRAMES, place, [0, 0, place.uiW, place.uiH]);
  const t = k(f, delay, 26 + delay, Easing.bezier(0.5, 0, 0.2, 1)), drop = k(f, 26 + delay, 40 + delay, Easing.in(Easing.quad));
  const w = 150, h = (w * place.uiH) / place.uiW, cx = CUBE_C.x + dx * (1 - drop), cy = RIM_Y - h / 2 - 40 + drop * (h + 80);
  const to: Pt[] = [{x: cx - w / 2, y: cy - h / 2}, {x: cx + w / 2, y: cy - h / 2}, {x: cx + w / 2, y: cy + h / 2}, {x: cx - w / 2, y: cy + h / 2}];
  const q = from.map((p, i) => ({x: mix(p.x, to[i].x, t), y: mix(p.y, to[i].y, t)}));
  const EW = place.uiW * 2, EH = place.uiH * 2;
  return (
    <div style={{position: 'absolute', left: 0, top: 0, width: EW, height: EH, transformOrigin: '0 0', transform: matrix3d(EW, EH, q), opacity: 1 - k(drop, 0.6, 1),
      borderRadius: 44, overflow: 'hidden', boxShadow: `0 ${60 * (1 - t)}px ${120 * (1 - t)}px -40px rgba(30,32,34,.4)`}}>
      <Img src={src} style={{width: '100%', height: '100%', display: 'block'}} />
    </div>
  );
};

export const S7Brand: React.FC = () => {
  const f = useCurrentFrame();
  const t = f < HANDOFF ? 0.58 : Math.min(2.6, 0.58 + (f - HANDOFF) / 30);   // seconds into the hero animation
  const hand = k(f, 64, 68);                                                 // closed box → the same box drawn flat
  const morph = k(f, 68, 90, inOut);                                         // …which opens out into the logo: gaps part, the left face hollows
  const po = 1;                                                              // the flap came with the box
  const pd = oB(pr(t, 1.75, 2.15)), pb = oC(pr(t, 1.9, 2.28)), pg = oC(pr(t, 2.02, 2.48));
  // when the lockup is done, the repo line extends from the P: the GitHub mark pops, then the text slides out of it
  const gh = k(f, 145, 157, Easing.out(Easing.back(2))), reveal = k(f, 151, 173, Easing.bezier(0.2, 0.7, 0.2, 1));
  return (
    <AbsoluteFill>
      <Backdrop />
      {/* the studio of shot 6, fading out as the two windows leave it */}
      <AbsoluteFill style={{opacity: 1 - k(f, 0, 26)}}>
        {f < 28 && <ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}><CameraRig at={at6} f={S6_FRAMES} /><Studio3 /></ThreeCanvas>}
      </AbsoluteFill>
      {hand < 1 && (
        <div style={{position: 'absolute', inset: 0, opacity: k(f, 2, 16), transform: `translate(${CUBE_C.x - W / 2}px, ${CUBE_C.y - H / 2}px)`}}>
          <ThreeCanvas width={W} height={H} orthographic flat camera={{position: [6, 6, 6], zoom: ZOOM, near: 0.1, far: 50}}>
            <BoxScene f={f} />
          </ThreeCanvas>
        </div>
      )}
      {f < 46 && (
        <div style={{position: 'absolute', inset: 0, clipPath: f >= 26 ? `inset(0 0 ${H - RIM_Y}px 0)` : 'none'}}>
          <IntoBox f={f} place={WIN_B} src={staticFile(`${UI}/p1.png`)} dx={34} delay={4} />
          <IntoBox f={f} place={MAC_END} src={staticFile(`${MAC}/p1.png`)} dx={-34} delay={0} />
        </div>
      )}
      <svg viewBox={`${VB[0]} ${VB[1]} ${VB[2]} ${VB_H}`} width={LOCK_W} style={{position: 'absolute', left: SVG_X0, top: SVG_Y0, overflow: 'visible'}}>
        <defs>
          <linearGradient id="lk-og" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stopColor="#FF824C" /><stop offset="1" stopColor="#EC622C" /></linearGradient>
          <clipPath id="repo-clip"><rect x={458} y={436} width={600 * reveal} height={48} /></clipPath>
        </defs>
        <g transform={tr(355 * (1 - io(pr(t, 0.95, 1.5))), 0)} opacity={hand}>
          {morph < 1 ? (
            <>
              <path d={poly('top', morph)} fill={C.top} />
              <path d={poly('left', morph) + ' ' + poly('hole', morph)} fill={C.main} fillRule="evenodd" />
              <path d={poly('right', morph)} fill={C.right} />
              {/* the box's flat orange first, then the logo's gradient as the cube opens out */}
              <path d={poly('flap', morph)} fill={C.or} />
              <path d={poly('flap', morph)} fill="url(#lk-og)" opacity={morph} />
            </>
          ) : (
            <>
              <path d={TOP} fill={C.top} />
              <path d={LEFT} fill={C.main} fillRule="evenodd" />
              <path d={RIGHT} fill={C.right} />
              <g transform={tr(38 * (1 - po), 22 * (1 - po))}><path d={FLAP} fill="url(#lk-og)" /></g>
            </>
          )}
        </g>
        {GLYPHS.map((d, i) => {
          const s0 = 1.3 + i * 0.045, g = oC(pr(t, s0, s0 + 0.3));
          return <path key={i} d={d} fill={C.main} opacity={g} transform={tr(-24 * (1 - g), 0)} />;
        })}
        <path d={DOT} fill={C.or} opacity={pr(t, 1.75, 1.92)} transform={tr(0, -28 * (1 - pd))} />
        <rect x={424} y={352} width={54 * pb} height={4} rx={2} fill={C.or} opacity={pb} />
        <text x={425} y={402} fill={C.main} opacity={pg} transform={tr(-14 * (1 - pg), 0)} style={{font: `500 27px ${FONT}`, letterSpacing: '0.02em'}}>{TX.tagline}</text>
        {/* GitHub · ArtoriaShu/ParcelZip · macOS / Windows, starting at the P */}
        <g opacity={Math.min(1, gh * 1.5)} transform={`translate(438.4 461.4) scale(${Math.max(0.001, gh)}) translate(-438.4 -461.4)`}>
          <path d={GITHUB} fill={C.main} transform="translate(426 449) scale(1.55)" />
        </g>
        <g clipPath="url(#repo-clip)">
          <text x={462} y={468} transform={tr(-18 * (1 - reveal), 0)} style={{font: `600 23px ${FONT}`, letterSpacing: '0.01em'}}>
            <tspan fill={C.main}>ArtoriaShu/ParcelZip</tspan>
            <tspan dx={14} fill="#A0A4AA">·</tspan>
            <tspan dx={14} fill={C.main}>macOS / Windows</tspan>
          </text>
        </g>
      </svg>
    </AbsoluteFill>
  );
};
