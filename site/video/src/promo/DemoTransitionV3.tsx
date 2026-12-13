// Transition demo V3 (≈8 s), built on V1: the same unboxing, subject size, camera and card flight.
// The core hand-over (≈3.5–6.5 s) is new: the cards line up and stay the anchor; the filmstrip's bar forms behind
// them, the cards hand over to the real tiles (they ARE those tiles, cropped from the same capture — one outline),
// and the window unfolds out of that strip: list, sidebar and title bar open up around the files. The boxes are not
// removed: once the files are out they close, and the camera follows the unfolding window up and out of their way.
// It ends on a real state: the first photo is clicked in the filmstrip and its preview is shown.
import React, {useEffect, useMemo, useState} from 'react';
import * as THREE from 'three';
import {ThreeCanvas} from '@remotion/three';
import {AbsoluteFill, Easing, continueRender, delayRender, staticFile, useCurrentFrame} from 'remotion';
import {Pointer, along} from '../stage';
import {Backdrop, Blob, BrandCaption, CameraRig, Studio3, StudioLights, ORANGE, Shot3, V3, W, H, canvasTex, inOut, k, mix, shot3, toScreen, useDataTex, usePhotoTex} from './kit';
import {CARDS, Flaps, Walls} from './props';
import {PartWindow, PlaneRect, Win3D, uiW, winPlace} from './world';
import {CAM_BOX_START, key} from './space';
import {TX, UI} from './lang';
import type {Line} from './kit';

export const DEMO3_FRAMES = 246;

// ── V1's space: the card row floats above the boxes; the window's filmstrip tiles sit exactly on it ──
const STRIDE = 0.56, TILE = 0.5, ROW_Y = 3.25, ROW_Z = 0.2;
const WIN = winPlace(-(1123 + 4 * 56) * 0.01, ROW_Y + 9.14, ROW_Z - 0.02);
const ROW_AT_WINDOW = WIN.z + 0.004;                         // in the row the cards lie on the window plane
const tileCentre = (i: number): V3 => [(i - 4) * STRIDE, ROW_Y, ROW_AT_WINDOW];
const STRIP = [1088, 879, 512, 68];                          // the filmstrip bar (UI px)
const FULL = [0, 0, 1600, 975];

// ── timing ──
const LINE0 = 104, LINE1 = 132;                              // the cards line up (V1)
const BAR0 = 134, BAR1 = 144;                                // the strip's bar forms behind them
const HANDOVER = 146;                                        // cards → the real tiles (identical pixels)
const OPEN0 = 150, OPEN1 = 192;                              // the window unfolds out of the strip
const CLICK = 206;                                           // the first photo is clicked → its preview
const T = (f: number) => ({
  // once the files are out the archive packs itself up again: flaps shut, the inner boxes go back down, the photo closes
  lid1: k(f, 4, 22, inOut) * (1 - k(f, 158, 192, inOut)), lidBack: k(f, 66, 100, inOut) * (1 - k(f, 150, 176, inOut)),
  rise2: k(f, 18, 38, inOut) * (1 - k(f, 146, 172, inOut)), open2: k(f, 28, 46, Easing.out(Easing.back(1.3))) * (1 - k(f, 126, 150, inOut)),
  rise3: k(f, 40, 60, inOut) * (1 - k(f, 136, 164, inOut)), open3: k(f, 50, 68, Easing.out(Easing.back(1.3))) * (1 - k(f, 120, 146, inOut)),
  line: k(f, LINE0, LINE1, inOut),
});
const unfold = (f: number) => k(f, OPEN0, OPEN1, Easing.bezier(0.5, 0, 0.15, 1));
const revealRect = (f: number) => {
  const u = unfold(f);
  return STRIP.map((v, i) => mix(v, FULL[i], u));
};

// ── camera: V1 up to the card row; then it follows the window as it unfolds, up and back ──
const ROW_D = (STRIDE * (H / 2)) / Math.tan((15 * Math.PI) / 180) / 156;
const rowCam = (d: number): [V3, V3] => [[0, ROW_Y + d * 0.208, ROW_Z + d * 0.978], [0, ROW_Y, ROW_Z]];
const WC = uiW(WIN, 800, 470);
const FINAL_T: V3 = [WC[0] - 0.4, WC[1] - 0.05, WC[2]];
const FINAL_P: V3 = [FINAL_T[0] + 0.8, FINAL_T[1] + 1.4, FINAL_T[2] + 19.6];
const KEYS: Shot3[] = [
  [0, [0, 6.3, 9.3], [0, 1.15, 0], 30],
  [60, [2.95, 5.7, 8.7], [0, 1.65, 0], 30],
  [106, [0.9, 4.8, 9.2], [0, 2.3, 0], 30],
  [LINE1, ...rowCam(ROW_D), 30],
  [HANDOVER + 2, ...rowCam(ROW_D * 1.02), 30],
  [OPEN1 + 8, FINAL_P, FINAL_T, 30],
  [246, [FINAL_P[0] - 0.2, FINAL_P[1] - 0.05, FINAL_P[2] - 0.45], FINAL_T, 30],
];
const AT_DEMO = shot3(KEYS);
// in the film the box arrives floating in front of the list (shot 3): the camera starts level with it, as shot 3 left
// it, then rises to look in as the lid opens. The floor comes in only once the window unfolds.
const AT_FILM = shot3([key(0, CAM_BOX_START), ...KEYS.slice(1)]);
type At = typeof AT_DEMO;
const floorAt = (f: number, film: boolean) => (film ? k(f, 150, 200) : 1);
/** Where this shot (the film's shot 4) ends: the whole app, the first photo selected and previewed. */
export const CAM_END_V3: [V3, V3] = [[FINAL_P[0] - 0.2, FINAL_P[1] - 0.05, FINAL_P[2] - 0.45], FINAL_T];
export const DEMO3_LINES: Line[] = [
  {from: 10, to: 132, ...TX.s4[0]},
  {from: 131, to: 252, ...TX.s4[1]},
];

// the real filmstrip, cropped from the same capture as the window (4× pixels); loaded in the DOM tree so Remotion waits
const useFilmImage = () => {
  const [img, setImg] = useState<HTMLImageElement | null>(null);
  const [handle] = useState(() => delayRender('filmstrip image'));
  useEffect(() => { const i = new Image(); i.onload = () => setImg(i); i.src = staticFile(`${UI}/film.png`); }, []);
  useEffect(() => { if (img) continueRender(handle); }, [img, handle]);
  return img;
};
const useFilmMats = (img: HTMLImageElement) => useMemo(() => {
  const alpha = canvasTex(256, 256, g => { g.fillStyle = '#000'; g.fillRect(0, 0, 256, 256); g.fillStyle = '#fff'; g.beginPath(); g.roundRect(0, 0, 256, 256, 30); g.fill(); });
  alpha.colorSpace = THREE.NoColorSpace;
  return CARDS.map((_, i) => {
    const t = new THREE.Texture(img); t.colorSpace = THREE.SRGBColorSpace; t.anisotropy = 8; t.needsUpdate = true;
    t.repeat.set(200 / 2048, 200 / 272); t.offset.set((40 + 224 * i) / 2048, 1 - 240 / 272);
    return new THREE.MeshBasicMaterial({map: t, alphaMap: alpha, transparent: true, side: THREE.DoubleSide});
  });
}, [img]);

const Scene: React.FC<{f: number; img: HTMLImageElement; at: At; floor: number; front?: boolean}> = ({f, img, at, floor, front}) => {
  const photo = usePhotoTex(), data = useDataTex(false);
  const mats = useMemo(() => ({
    paper: new THREE.MeshStandardMaterial({map: data, roughness: 0.85}),
    lid: [new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({map: photo, roughness: 0.55}),
      new THREE.MeshStandardMaterial({map: photo, roughness: 0.6}), new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({color: '#F4F4F2'})],
    zip: new THREE.MeshStandardMaterial({color: ORANGE, roughness: 0.55}),
    zipDeep: new THREE.MeshStandardMaterial({color: '#E2602D', roughness: 0.6}),
    dark: new THREE.MeshStandardMaterial({color: '#2A2C30', roughness: 0.5}),
  }), [photo, data]);
  const film = useFilmMats(img);
  const t = T(f);
  const B1 = {w: 3.6, h: 1.0, d: 2.7}, B2 = {w: 2.4, h: 0.78, d: 1.75}, B3 = {w: 1.45, h: 0.62, d: 1.05};
  const y2 = mix(0.06, 0.75, t.rise2), y3 = y2 + mix(0.06, 0.62, t.rise3);
  const cam = at(f);
  return (
    <>
      <CameraRig at={at} f={f} />
      {front ? <StudioLights /> : <Studio3 floor={floor} />}
      {!front && floor > 0 && <Blob x={0} z={0} w={B1.w * 1.4} d={B1.d * 1.5} o={0.5 * floor} />}
      {!front && floor > 0 && <Blob x={WIN.x0 + 8} z={WIN.z - 0.4} w={17.6} d={3.2} o={0.22 * unfold(f) * floor} />}
      {/* the boxes stay where they are (back layer only: the window is in front of their back half) */}
      {!front && (
        <group>
          <Walls {...B1} mat={mats.paper} />
          <group position={[0, B1.h, -B1.d / 2]} rotation={[-t.lid1 * 1.95 - t.lidBack * 1.05, 0, 0]}>
            <mesh position={[0, 0.03, B1.d / 2]} scale={[B1.w, 0.06, B1.d]} material={mats.lid} castShadow><boxGeometry /></mesh>
          </group>
          <group position={[0, y2, 0]}>
            <Walls {...B2} mat={mats.zipDeep} />
            <Flaps {...B2} mat={mats.zip} open={t.open2} />
            <mesh position={[0, B2.h * 0.5, B2.d / 2 + 0.003]}><planeGeometry args={[0.06, B2.h * 0.8]} /><meshBasicMaterial color="#FFD0BE" /></mesh>
          </group>
          <group position={[0, y3, 0]}>
            <Walls {...B3} mat={mats.dark} />
            <Flaps {...B3} mat={mats.dark} open={t.open3} />
            <mesh position={[B3.w * 0.2, B3.h * 0.5, B3.d / 2 + 0.004]}><planeGeometry args={[0.22, B3.h * 0.62]} /><meshStandardMaterial color={ORANGE} /></mesh>
          </group>
        </group>
      )}
      {f < HANDOVER && CARDS.map((_, i) => {
        const t0 = 64 + i * 4, fly = k(f, t0, t0 + 30, Easing.bezier(0.2, 0.7, 0.2, 1));
        if (fly <= 0) return null;
        const n = CARDS.length, u = i / (n - 1) - 0.5;
        const fan: V3 = [u * 5.6, 3.05 + Math.cos(u * Math.PI) * 0.35, -0.2 - Math.abs(u) * 0.8];
        const row = tileCentre(i);
        const target: V3 = [mix(fan[0], row[0], t.line), mix(fan[1], row[1], t.line), mix(fan[2], row[2], t.line)];
        const start: V3 = [0, y3 + 0.4, 0];
        const p: V3 = [mix(start[0], target[0], fly), mix(start[1], target[1], fly) + Math.sin(fly * Math.PI) * 0.6, mix(start[2], target[2], fly)];
        const look = new THREE.Object3D(); look.position.set(...p); look.lookAt(...cam.pos);
        const q = look.quaternion.clone().slerp(new THREE.Quaternion(), t.line);
        const s = mix(0.25, 1, fly) * mix(1.15, 1, t.line);
        return (
          <mesh key={i} position={p} quaternion={q} scale={[TILE * s, TILE * s, 1]} material={film[i]} castShadow={!front}>
            <planeGeometry />
          </mesh>
        );
      })}
    </>
  );
};

export const DemoTransitionV3: React.FC<{captions?: boolean; film?: boolean}> = ({captions = true, film = false}) => {
  const f = useCurrentFrame();
  const at = film ? AT_FILM : AT_DEMO, floor = floorAt(f, film);
  const img = useFilmImage();
  const bar = k(f, BAR0, BAR1);
  const reveal = unfold(f) >= 0.999 ? undefined : {rect: revealRect(f), radius: mix(10, 28, unfold(f))};
  const tile0 = toScreen(at, f, tileCentre(0));
  const ptr = along([[CLICK - 18, tile0.x + 140, tile0.y + 150], [CLICK - 4, tile0.x + 8, tile0.y + 6], [CLICK + 12, tile0.x + 8, tile0.y + 6], [CLICK + 30, tile0.x + 60, tile0.y + 90]], f);
  return (
    <AbsoluteFill>
      <Backdrop />
      <AbsoluteFill>{img && <ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 200}}><Scene f={f} img={img} at={at} floor={floor} /></ThreeCanvas>}</AbsoluteFill>
      <AbsoluteFill>
        {reveal ? (
          <>
            <PartWindow at={at} f={f} place={WIN} src={staticFile(`${UI}/inner.png`)} rect={reveal.rect} radius={reveal.radius} opacity={bar} />
            {/* the bar alone holds its tiles back until the cards hand over to them */}
            {f < HANDOVER && <PlaneRect at={at} f={f} place={WIN} rect={[STRIP[0] + 6, STRIP[1] + 6, STRIP[2] - 8, STRIP[3] - 12]} color="#FFFFFF" opacity={bar} />}
          </>
        ) : (
          <Win3D at={at} f={f} place={WIN} src={staticFile(`${UI}/${f < CLICK + 1 ? 'inner' : 'p1'}.png`)} />
        )}
      </AbsoluteFill>
      <AbsoluteFill>{img && <ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 200}}><Scene f={f} img={img} at={at} floor={floor} front /></ThreeCanvas>}</AbsoluteFill>
      <Pointer x={ptr.x} y={ptr.y} f={f} clicks={[CLICK]} opacity={k(f, CLICK - 18, CLICK - 12) * (1 - k(f, CLICK + 20, CLICK + 30))} />
      {captions && <BrandCaption f={f} lines={DEMO3_LINES} />}
    </AbsoluteFill>
  );
};
