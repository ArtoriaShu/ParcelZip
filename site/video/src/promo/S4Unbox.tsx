// Promo shot 4 — nested unboxing: the photo box opens on the ZIP box, which opens on the 7z box, which
// opens on the files. Every outer layer stays in frame. The cards line up like the real filmstrip.
import React, {useMemo} from 'react';
import * as THREE from 'three';
import {ThreeCanvas} from '@remotion/three';
import {AbsoluteFill, Easing, useCurrentFrame} from 'remotion';
import {Walls, Flaps, CARDS, cardTex} from './props';
import {Backdrop, Blob, CameraRig, Caption, FONT, INK, MONO, ORANGE, Studio3, V3, W, H, canvasTex, drawSunset, inOut, k, mix, shot3, toScreen, useDataTex, usePhotoTex} from './kit';

export const S4_FRAMES = 196;
// the real filmstrip: 50 px tiles on a 56 px stride → 0.5 / 0.56 world units here; 156 px stride on screen
const STRIDE = 0.56, TILE = 0.5, ROW_Y = 3.25, ROW_Z = 0.2;
const END_D = (STRIDE * (H / 2)) / Math.tan((15 * Math.PI) / 180) / 156;
const END_T: V3 = [-0.03, ROW_Y + (48 * END_D) / ((H / 2) / Math.tan((15 * Math.PI) / 180)), ROW_Z];
const at = shot3([
  [0, [0, 6.3, 9.3], [0, 1.15, 0], 30],
  [74, [2.95, 5.7, 8.7], [0, 1.65, 0], 30],
  [140, [0.9, 4.8, 9.2], [0, 2.3, 0], 30],
  // ends square on the card row, sized and placed like the real filmstrip at the start of shot 5 (match cut)
  [178, [END_T[0], END_T[1] + END_D * 0.208, END_T[2] + END_D * 0.978], END_T, 30],
  [196, [END_T[0], END_T[1] + END_D * 0.208, END_T[2] + END_D * 0.978], END_T, 30],
]);

const Scene: React.FC<{f: number}> = ({f}) => {
  const photo = usePhotoTex(), data = useDataTex(false);
  const mats = useMemo(() => ({
    paper: new THREE.MeshStandardMaterial({map: data, roughness: 0.85}),
    lid: [new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({map: photo, roughness: 0.55}),
      new THREE.MeshStandardMaterial({map: photo, roughness: 0.6}), new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({color: '#F4F4F2'})],
    zip: new THREE.MeshStandardMaterial({color: ORANGE, roughness: 0.55}),
    zipDeep: new THREE.MeshStandardMaterial({color: '#E2602D', roughness: 0.6}),
    dark: new THREE.MeshStandardMaterial({color: '#2A2C30', roughness: 0.5}),
  }), [photo, data]);
  const cards = useMemo(() => CARDS.map(cardTex), []);
  // outer (photo) box
  const B1 = {w: 3.6, h: 1.0, d: 2.7}, B2 = {w: 2.4, h: 0.78, d: 1.75}, B3 = {w: 1.45, h: 0.62, d: 1.05};
  const lid1 = k(f, 4, 26, inOut), lidBack = k(f, 76, 112, inOut);   // the photo lid lies down behind as the files come out
  const rise2 = k(f, 24, 46, inOut), open2 = k(f, 36, 56, Easing.out(Easing.back(1.3)));
  const rise3 = k(f, 50, 72, inOut), open3 = k(f, 62, 82, Easing.out(Easing.back(1.3)));
  const y2 = mix(0.06, 0.75, rise2), y3 = y2 + mix(0.06, 0.62, rise3);
  const cam = at(f);
  const sink = k(f, 160, 188, inOut);
  return (
    <>
      <CameraRig at={at} f={f} />
      <Studio3 />
      <Blob x={0} z={0} w={B1.w * 1.4} d={B1.d * 1.5} o={0.5 * (1 - sink)} />
      {/* the three boxes sink away at the end so only the card row meets the real filmstrip */}
      <group position={[0, -2.4 * sink, 0]}>
      {/* 旅行照片.jpg — the photo is the lid */}
      <group><Walls {...B1} mat={mats.paper} /></group>
      <group position={[0, B1.h, -B1.d / 2]} rotation={[-lid1 * 1.95 - lidBack * 1.05, 0, 0]}>
        <mesh position={[0, 0.03, B1.d / 2]} scale={[B1.w, 0.06, B1.d]} material={mats.lid} castShadow><boxGeometry /></mesh>
      </group>
      {/* the appended ZIP */}
      <group position={[0, y2, 0]}>
        <Walls {...B2} mat={mats.zipDeep} />
        <Flaps {...B2} mat={mats.zip} open={open2} />
        <mesh position={[0, B2.h * 0.5, B2.d / 2 + 0.003]}><planeGeometry args={[0.06, B2.h * 0.8]} /><meshBasicMaterial color="#FFD0BE" /></mesh>
      </group>
      {/* the renamed, encrypted 7z (电影.mp4) */}
      <group position={[0, y3, 0]}>
        <Walls {...B3} mat={mats.dark} />
        <Flaps {...B3} mat={mats.dark} open={open3} />
        <mesh position={[B3.w * 0.2, B3.h * 0.5, B3.d / 2 + 0.004]}><planeGeometry args={[0.22, B3.h * 0.62]} /><meshStandardMaterial color={ORANGE} /></mesh>
      </group>
      </group>
      {/* the files fly out and fan above, then line up like the filmstrip */}
      {CARDS.map((_, i) => {
        const t0 = 78 + i * 4, fly = k(f, t0, t0 + 30, Easing.bezier(0.2, 0.7, 0.2, 1));
        if (fly <= 0) return null;
        const n = CARDS.length, u = i / (n - 1) - 0.5;
        const fan: V3 = [u * 5.6, 3.05 + Math.cos(u * Math.PI) * 0.35, -0.2 - Math.abs(u) * 0.8];
        const row: V3 = [(i - (n - 1) / 2) * STRIDE, ROW_Y, ROW_Z];
        const line = k(f, 148, 178, inOut);
        const target: V3 = [mix(fan[0], row[0], line), mix(fan[1], row[1], line), mix(fan[2], row[2], line)];
        const start: V3 = [0, y3 + 0.4, 0];
        const p: V3 = [mix(start[0], target[0], fly), mix(start[1], target[1], fly) + Math.sin(fly * Math.PI) * 0.6, mix(start[2], target[2], fly)];
        const obj = new THREE.Object3D(); obj.position.set(...p); obj.lookAt(...cam.pos);
        const s = mix(0.25, 1, fly) * mix(1.15, 1, line);
        return (
          <mesh key={i} position={p} quaternion={obj.quaternion} scale={[TILE * s, TILE * s, 1]} castShadow>
            <planeGeometry /><meshBasicMaterial map={cards[i]} transparent side={THREE.DoubleSide} />
          </mesh>
        );
      })}
    </>
  );
};

const Tag: React.FC<{p: {x: number; y: number}; a: number; text: string; color: string}> = ({p, a, text, color}) => a > 0 ? (
  <div style={{position: 'absolute', left: p.x, top: p.y, transform: `translate(-50%, -100%) translateY(${(1 - a) * 12}px)`, opacity: a, zIndex: 30,
    font: `700 34px ${FONT}`, color: '#fff', background: color, padding: '8px 20px', borderRadius: 999, whiteSpace: 'nowrap', boxShadow: '0 10px 24px rgba(0,0,0,.18)'}}>{text}</div>
) : null;

export const S4Unbox: React.FC = () => {
  const f = useCurrentFrame();
  const y2 = mix(0.06, 0.75, k(f, 24, 46, inOut)), y3 = y2 + mix(0.06, 0.62, k(f, 50, 72, inOut));
  const P = (p: V3) => toScreen(at, f, p);
  const tags = 1 - k(f, 126, 138);
  return (
    <AbsoluteFill>
      <Backdrop />
      <div style={{position: 'absolute', inset: 0, opacity: k(f, 0, 8)}}>
        <ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}>
          <Scene f={f} />
        </ThreeCanvas>
      </div>
      <Tag p={P([-1.55, 1.05, 1.35])} a={k(f, 12, 24) * tags} text="旅行照片.jpg" color="#5B5E63" />
      <Tag p={P([1.05, y2 + 0.82, 0.88])} a={k(f, 40, 52) * tags} text="ZIP" color={ORANGE} />
      <Tag p={P([-0.45, y3 + 0.66, 0.53])} a={k(f, 66, 78) * tags} text="电影.mp4 · 7z" color={INK} />
      <Caption f={f} from={20} to={186} text="一层套一层，一路点进去。" />
    </AbsoluteFill>
  );
};
