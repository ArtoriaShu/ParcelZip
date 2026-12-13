// Promo shot 6 — "两个平台，同一种体验": the photo preview settles back, the camera pulls out, and the macOS window
// glides in from the left, in front of the Windows one — both showing the same photo from the same archive. A thin
// orange line runs along the macOS window's edge as it comes in, then fades (the zipper, played down).
import React from 'react';
import {ThreeCanvas} from '@remotion/three';
import {AbsoluteFill, Easing, staticFile, useCurrentFrame} from 'remotion';
import {MAC, T, TX, UI} from './lang';
import {Backdrop, Blob, CameraRig, FONT, INK, MUTED, ORANGE, Studio3, V3, W, H, inOut, k, mix, shot3} from './kit';
import {CAM_PREVIEW_END, PREVIEW_LIFT} from './S5Preview';
import {Pointer, along} from '../stage';
import {WIN_B, key} from './space';
import {Place, Win3D, lerpPlace, uiScreen} from './world';
import type {Line} from './kit';

export const S6_FRAMES = 124;
/** The macOS capture: 2560×1480 at 2×, i.e. 1280×740 pt; drawn 16 world units wide like the Windows window. */
export const MAC_END: Place = {x0: -21.2, yT: 11.5, z: 2.6, upx: 16 / 1280, uiW: 1280, uiH: 740};
const MAC_START: Place = {...MAC_END, x0: MAC_END.x0 - 15};
export const macPlace = (f: number) => lerpPlace(MAC_START, MAC_END, k(f, 30, 74, Easing.bezier(0.2, 0.7, 0.2, 1)));
// both apps with room above their labels (≥ 60 px) and the caption on the floor below them
const DUAL_T: V3 = [-9.2, 6.1, 1.3];
export const CAM_DUAL: [V3, V3] = [[DUAL_T[0] + 0.5, DUAL_T[1] + 2.2, DUAL_T[2] + 32], DUAL_T];
export const at6 = shot3([
  key(0, CAM_PREVIEW_END),
  key(22, CAM_PREVIEW_END),                    // the first photo is clicked again, then out to both apps
  key(72, CAM_DUAL),
  key(124, [[CAM_DUAL[0][0] + 0.4, CAM_DUAL[0][1] - 0.1, CAM_DUAL[0][2] - 0.6], DUAL_T]),
]);
export const S6_LINES: Line[] = [{from: 40, to: 124, ...TX.s6}];

export const S6Platforms: React.FC = () => {
  const f = useCurrentFrame();
  const lift = 1 - k(f, 0, 16, inOut);           // the preview card settles back from where shot 5 held it
  const mac = macPlace(f);
  const line = k(f, 30, 74), lineA = k(f, 30, 36) * (1 - k(f, 66, 78));
  const r1 = uiScreen(at6, f, WIN_B, 700, T['p1.row'][1] + 15);
  const ptr = along([[2, W * 0.62, H * 0.78], [16, r1.x, r1.y], [24, r1.x, r1.y], [38, r1.x + 50, r1.y + 110]], f);
  const top = uiScreen(at6, f, mac, mac.uiW + 6, 0), bot = uiScreen(at6, f, mac, mac.uiW + 6, mac.uiH);
  // platform tags over the two windows (the caption already names them): each window's own controls, the system it
  // needs. They pop in one after the other and are gone before the windows leave for the box.
  const tagIn = (d: number) => k(f, 64 + d, 76 + d, Easing.out(Easing.back(1.6))), tagOut = 1 - k(f, 108, 118);
  const macL = uiScreen(at6, f, mac, 16, -34), winL = uiScreen(at6, f, WIN_B, WIN_B.uiW - 16, -34);
  return (
    <AbsoluteFill>
      <Backdrop />
      <AbsoluteFill>
        <ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}>
          <CameraRig at={at6} f={f} />
          <Studio3 />
          <Blob x={WIN_B.x0 + 8} z={WIN_B.z - 0.4} w={17.6} d={3.2} o={0.22} />
          <Blob x={mac.x0 + 8} z={mac.z - 0.4} w={17.6} d={3.2} o={0.24 * k(f, 30, 62)} />
        </ThreeCanvas>
      </AbsoluteFill>
      <AbsoluteFill>
        <Win3D at={at6} f={f} place={WIN_B} src={staticFile(`${UI}/${f < 21 ? 'p5' : 'p1'}.png`)} dim={lift} slots={[{rect: PREVIEW_LIFT.rect, t: lift, pad: -4, radius: 12}]}
          lifts={[{...PREVIEW_LIFT, t: lift}]} />
        <Win3D at={at6} f={f} place={mac} src={staticFile(`${MAC}/p1.png`)} radius={22} opacity={k(f, 30, 38)} />
      </AbsoluteFill>
      {lineA > 0.01 && (
        <svg width={W} height={H} style={{position: 'absolute', inset: 0, opacity: lineA * line}}>
          <line x1={top.x} y1={top.y} x2={bot.x} y2={bot.y} stroke={ORANGE} strokeWidth={4} strokeLinecap="round" />
        </svg>
      )}
      <Pointer x={ptr.x} y={ptr.y} f={f} clicks={[20]} opacity={k(f, 2, 8) * (1 - k(f, 32, 40))} />
      <PlatformTag x={macL.x} y={macL.y} anchor="left" t={tagIn(0)} out={tagOut} os="mac" name="macOS" spec="14+ · Apple Silicon" />
      <PlatformTag x={winL.x} y={winL.y} anchor="right" t={tagIn(6)} out={tagOut} os="win" name="Windows" spec="10 / 11 · x64" />
    </AbsoluteFill>
  );
};

/** A pill above a window: that platform's window controls (traffic lights / – ▢ ✕), its name and what it runs on. */
const PlatformTag: React.FC<{x: number; y: number; anchor: 'left' | 'right'; t: number; out: number; os: 'mac' | 'win'; name: string; spec: string}> =
  ({x, y, anchor, t, out, os, name, spec}) => {
  if (t <= 0.001 || out <= 0.001) return null;
  const tx = anchor === 'left' ? '0%' : '-100%';
  return (
    <div style={{position: 'absolute', left: Math.round(x), top: Math.round(y), willChange: 'transform, opacity', transformOrigin: anchor === 'left' ? '0 100%' : '100% 100%',
      transform: `translate3d(${tx}, -100%, 0) translateY(${(1 - t) * 14}px) scale(${mix(0.86, 1, t)})`, opacity: Math.min(1, t * 1.4) * out,
      display: 'flex', alignItems: 'center', gap: 16, padding: '13px 26px 13px 22px', borderRadius: 999, background: '#FFFFFF', whiteSpace: 'nowrap',
      boxShadow: '0 0 0 1.5px rgba(30,32,34,.08), 0 14px 34px -10px rgba(30,32,34,.28)'}}>
      {os === 'mac' ? (
        <div style={{display: 'flex', gap: 8}}>{['#FF5F57', '#FEBC2E', '#28C840'].map(c => <div key={c} style={{width: 16, height: 16, borderRadius: 8, background: c}} />)}</div>
      ) : (
        <svg width={66} height={18} viewBox="0 0 66 18" fill="none" stroke={INK} strokeWidth={2} strokeLinecap="round">
          <path d="M2 9h14" /><rect x={26} y={2} width={14} height={14} rx={1.5} /><path d="M51 2l13 14M64 2L51 16" />
        </svg>
      )}
      <span style={{font: `800 34px ${FONT}`, color: INK, letterSpacing: '-0.01em'}}>{name}</span>
      <span style={{font: `500 26px ${FONT}`, color: MUTED}}>{spec}</span>
    </div>
  );
};
