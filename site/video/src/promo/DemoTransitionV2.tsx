// Transition demo, round 2 (≈8 s): nested unboxing → file cards → the real app, in one space and one camera move.
// What changed from round 1 (GPT review 02):
//  · one camera intent: after the boxes open, a single continuous pull-back (fast, then settling) — no push-in, no
//    second pull-out; the window is framed whole, title bar first, by the time it arrives;
//  · the cards ARE the real filmstrip tiles (cropped from the same capture), so when a card lands it is pixel-identical
//    and coplanar with its tile and simply hands over — one outline, no cross-fade of two different cards;
//  · the boxes are not dragged away: the window slides in from the left in front of them and covers them;
//  · it ends on a real state: the first photo is clicked in the filmstrip and its preview shows (the next shot starts here).
import React, {useEffect, useMemo, useState} from 'react';
import * as THREE from 'three';
import {ThreeCanvas} from '@remotion/three';
import {AbsoluteFill, Easing, continueRender, delayRender, interpolate, staticFile, useCurrentFrame} from 'remotion';
import {Pointer, along} from '../stage';
import {Backdrop, Blob, BrandCaption, CameraRig, Studio3, StudioLights, ORANGE, V3, W, H, canvasTex, inOut, k, mix, toScreen} from './kit';
import {CARDS, Flaps, Walls} from './props';
import {PhotoBox} from './space';
import {Win3D, winPlace} from './world';
import type {Line} from './kit';

export const DEMO2_FRAMES = 246;

// ── the window stands on the desk IN FRONT of the boxes; its filmstrip tiles sit exactly on the card row ──
const ROW_Y = 0.87, STRIDE = 0.56, TILE = 0.5;
const WZ = 1.98;                                             // the box fronts are at z = 1.35
const WIN = winPlace(-(1123 + 4 * 56) * 0.01, ROW_Y + 9.14, WZ);   // tile 4 at x = 0; bottom edge at y ≈ 0.26
const WIN_FROM = {...WIN, x0: WIN.x0 - 17.5};
const slide = (f: number) => k(f, 127, 171, Easing.bezier(0.16, 0.8, 0.24, 1));
const winAt = (f: number) => ({...WIN, x0: mix(WIN_FROM.x0, WIN.x0, slide(f))});
const tileCentre = (i: number): V3 => [(i - 4) * STRIDE, ROW_Y, WZ + 0.004];
const HANDOVER = 172;                                        // the window has arrived; the cards give way to its tiles

// ── one camera move: the opening boxes, then a single pull-back that is mostly done when the window arrives ──
const FINAL_T: V3 = [WIN.x0 + 8 - 1.25, ROW_Y + 9.14 - 4.875 - 0.95, WZ];
const FINAL_P: V3 = [FINAL_T[0] + 1.0, FINAL_T[1] + 4.0, FINAL_T[2] + 25.6];
const lerp3 = (a: V3, b: V3, t: number): V3 => [mix(a[0], b[0], t), mix(a[1], b[1], t), mix(a[2], b[2], t)];
const at = (f: number) => {
  const open = k(f, 0, 56, inOut);
  const p0 = lerp3([0, 6.3, 9.3], [2.2, 5.7, 8.9], open), t0 = lerp3([0, 1.15, 0], [0, 1.5, 0], open);
  const pull = interpolate(f, [62, 184], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: Easing.bezier(0.42, 0, 0.14, 1)});
  const drift = k(f, 206, 246, inOut);
  const pos = lerp3(lerp3(p0, FINAL_P, pull), [FINAL_P[0] - 0.2, FINAL_P[1] - 0.05, FINAL_P[2] - 0.5], drift);
  return {pos, target: lerp3(t0, FINAL_T, pull), fov: 30};
};
export const DEMO2_LINES: Line[] = [
  {from: 10, to: 132, title: '层层深入。', sub: '无需逐层手动解压，直接浏览内层文件'},
  {from: 131, to: 260, title: '内容，一目了然。', sub: '图片、文档、代码与更多格式'},
];

const T = (f: number) => ({
  lid1: k(f, 4, 22, inOut), lidBack: k(f, 66, 100, inOut),
  rise2: k(f, 18, 38, inOut), open2: k(f, 28, 46, Easing.out(Easing.back(1.3))),
  rise3: k(f, 40, 60, inOut), open3: k(f, 50, 68, Easing.out(Easing.back(1.3))),
  line: k(f, 94, 128, inOut),
});

// the real filmstrip, cropped from the same capture as the window (4× pixels): one texture per tile.
// The image is loaded in the DOM tree so Remotion holds the frame until it is there; the scene builds textures from it.
const useFilmImage = () => {
  const [img, setImg] = useState<HTMLImageElement | null>(null);
  const [handle] = useState(() => delayRender('filmstrip image'));
  useEffect(() => { const i = new Image(); i.onload = () => setImg(i); i.src = staticFile('promo-zh/film.png'); }, []);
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

const Scene: React.FC<{f: number; img: HTMLImageElement; front?: boolean}> = ({f, img, front}) => {
  const mats = useMemo(() => ({
    zip: new THREE.MeshStandardMaterial({color: ORANGE, roughness: 0.72}),
    zipDeep: new THREE.MeshStandardMaterial({color: '#E2602D', roughness: 0.75}),
    dark: new THREE.MeshStandardMaterial({color: '#2A2C30', roughness: 0.62}),
  }), []);
  const film = useFilmMats(img);
  const t = T(f);
  const B2 = {w: 2.4, h: 0.78, d: 1.75}, B3 = {w: 1.45, h: 0.62, d: 1.05};
  const y2 = mix(0.06, 0.75, t.rise2), y3 = y2 + mix(0.06, 0.62, t.rise3);
  const cam = at(f);
  const boxesVisible = slide(f) < 0.999;                     // once the window stands in front of them they are hidden anyway
  return (
    <>
      <CameraRig at={at} f={f} />
      {front ? <StudioLights /> : <Studio3 />}
      {!front && <Blob x={0} z={0} w={3.6 * 1.4} d={2.7 * 1.5} o={0.5} />}
      {!front && <Blob x={winAt(f).x0 + 8} z={WZ - 0.3} w={17.6} d={3} o={0.24 * slide(f)} />}
      {/* the boxes are only in the back layer: the window, when it comes, is in front of them */}
      {!front && boxesVisible && (
        <group>
          <PhotoBox open={t.lid1} back={t.lidBack} />
          <group position={[0, y2, 0]}>
            <Walls {...B2} mat={mats.zipDeep} />
            <Flaps {...B2} mat={mats.zip} open={t.open2} />
            <mesh position={[0, B2.h * 0.5, B2.d / 2 + 0.003]}><planeGeometry args={[0.06, B2.h * 0.8]} /><meshBasicMaterial color="#FFD0BE" /></mesh>
          </group>
          <group position={[0, y3, 0]}>
            <Walls {...B3} mat={mats.dark} />
            <Flaps {...B3} mat={mats.dark} open={t.open3} />
            <mesh position={[B3.w * 0.2, B3.h * 0.5, B3.d / 2 + 0.004]}><planeGeometry args={[0.22, B3.h * 0.62]} /><meshStandardMaterial color={ORANGE} roughness={0.72} /></mesh>
          </group>
        </group>
      )}
      {f < HANDOVER && CARDS.map((_, i) => {
        const t0 = 62 + i * 4, fly = k(f, t0, t0 + 30, Easing.bezier(0.2, 0.7, 0.2, 1));
        if (fly <= 0) return null;
        const n = CARDS.length, u = i / (n - 1) - 0.5;
        const fan: V3 = [u * 5.2, 3.1 + Math.cos(u * Math.PI) * 0.35, 0.2 - Math.abs(u) * 0.6];
        const row = tileCentre(i);
        const target = lerp3(fan, row, t.line);
        const start: V3 = [0, y3 + 0.4, 0];
        const p: V3 = [mix(start[0], target[0], fly), mix(start[1], target[1], fly) + Math.sin(fly * Math.PI) * 0.6, mix(start[2], target[2], fly)];
        // fanned out they face the camera; in the row they face forward, flat on the window plane
        const look = new THREE.Object3D(); look.position.set(...p); look.lookAt(...cam.pos);
        const q = look.quaternion.clone().slerp(new THREE.Quaternion(), t.line);
        const s = mix(0.3, 1, fly) * mix(1.25, 1, t.line);
        return (
          <mesh key={i} position={p} quaternion={q} scale={[TILE * s, TILE * s, 1]} material={film[i]} castShadow={!front}>
            <planeGeometry />
          </mesh>
        );
      })}
    </>
  );
};

export const DemoTransitionV2: React.FC<{captions?: boolean}> = ({captions = true}) => {
  const f = useCurrentFrame();
  const img = useFilmImage();
  const place = winAt(f);
  const tile0 = toScreen(at, f, tileCentre(0));
  const ptr = along([[176, W * 0.5, H * 0.92], [190, tile0.x + 6, tile0.y + 4], [204, tile0.x + 6, tile0.y + 4], [222, tile0.x + 60, tile0.y + 90]], f);
  return (
    <AbsoluteFill>
      <Backdrop />
      <AbsoluteFill>{img && <ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 200}}><Scene f={f} img={img} /></ThreeCanvas>}</AbsoluteFill>
      <AbsoluteFill>
        <Win3D at={at} f={f} place={place} src={staticFile(`promo-zh/${f < 194 ? 'inner' : 'p1'}.png`)} opacity={k(f, 127, 131)}
          covers={f < HANDOVER ? [{rect: [1088 + 6, 879 + 6, 506, 58], color: '#FFFFFF'}] : []} />
      </AbsoluteFill>
      <AbsoluteFill>{img && <ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 200}}><Scene f={f} img={img} front /></ThreeCanvas>}</AbsoluteFill>
      <Pointer x={ptr.x} y={ptr.y} f={f} clicks={[193]} opacity={k(f, 176, 182) * (1 - k(f, 216, 226))} />
      {captions && <BrandCaption f={f} lines={DEMO2_LINES} />}
    </AbsoluteFill>
  );
};
