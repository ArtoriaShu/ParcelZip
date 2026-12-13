// Promo shot 3 — "打开下一层": the window comes back with the password dialog; the 7z's padlock flies up into the
// dialog's own lock tile. The password is typed, OK — only then the lock springs open, the dialog leaves and the
// real inner list is there. Its path bar is the nesting itself (旅行照片.jpg › 电影.mp4): the outer layer's chip lifts
// out, becomes the photo box and floats forward while the list behind it goes soft and fades. Shot 4 opens that box
// where it floats. The camera stays at the list's height.
import React from 'react';
import {ThreeCanvas} from '@remotion/three';
import {AbsoluteFill, Easing, staticFile, useCurrentFrame} from 'remotion';
import {T, TX, UI} from './lang';
import {Pointer, along} from '../stage';
import {Backdrop, Blob, CameraRig, ORANGE, Studio3, StudioLights, V3, W, H, inOut, k, mix, shot3} from './kit';
import {BOX_FLOAT, CAM_LIST_END, LIST_A, PhotoBox, WIN_A, key} from './space';
import {BLUR_S2, CAM_7ZF, LOCK_END, Padlock, REST, SevenZ, S2_LAST, winOpacityS2} from './S2Video';
import {LiftLayer, Win3D, uiScreen, uiW} from './world';
import type {Line} from './kit';

export const S3_FRAMES = 172;
const PW = T['pw.sheet'];
const RISE = 0.9;
const TILE_UV = [PW[0] + 34, PW[1] + 34];                  // the lock tile in the dialog's header (UI px)
const DLG = uiW(WIN_A, PW[0] + PW[2] / 2, PW[1] + PW[3] / 2);
const LIST = LIST_A;
const at = shot3([
  key(0, CAM_7ZF),
  // the raised dialog in the middle of the frame, a little above centre and small enough to clear the caption
  [30, [DLG[0] + 0.2, DLG[1] + 0.25, DLG[2] + RISE + 9.6], [DLG[0], DLG[1] - 0.25, DLG[2] + RISE], 30],
  [84, [DLG[0] + 0.15, DLG[1] + 0.22, DLG[2] + RISE + 9.3], [DLG[0], DLG[1] - 0.25, DLG[2] + RISE], 30],
  [104, [LIST[0] + 0.6, LIST[1] + 1.0, LIST[2] + 10.5], LIST, 30],     // the result: 电影.mp4 (第 2 层) and its nine files
  [126, [LIST[0] + 0.5, LIST[1] + 0.9, LIST[2] + 10.2], LIST, 30],
  key(172, CAM_LIST_END),                                              // keeps easing in while the list goes soft
]);
export const S3_LINES: Line[] = [{from: 18, to: 112, ...TX.s3}];

// the window stays put: it comes back into focus from shot 2, and at the end goes soft again and fades
const winPlace = (_f: number) => WIN_A;
const winOpacity = (f: number) => mix(winOpacityS2(S2_LAST), 1, k(f, 0, 22, inOut)) * (1 - k(f, 134, 166, inOut));
const winBlur = (f: number) => BLUR_S2 * (1 - k(f, 0, 22, inOut)) + 18 * k(f, 120, 156, inOut);
// the path bar's first chip, 旅行照片.jpg (UI px): it lifts, and the photo box comes out of it
const CHIP = T['inner.crumb0'] ?? [263, 60, 111, 24];   // the path bar's first chip (the outer archive)
const CHIP_RISE = 0.7;
const chipLift = (f: number) => k(f, 114, 128, inOut);
const BOX0 = 128, BOX1 = 168;
/** The floating photo box: from the lifted chip (small, its photo lid turned to us) to where shot 4 opens it. */
const boxState = (f: number) => {
  const t = k(f, BOX0, BOX1, Easing.bezier(0.3, 0, 0.15, 1));
  const c0 = uiW(WIN_A, CHIP[0] + CHIP[2] / 2, CHIP[1] + CHIP[3] / 2, CHIP_RISE + 0.1);
  const c1: V3 = [BOX_FLOAT[0], BOX_FLOAT[1] + 0.53, BOX_FLOAT[2]];      // the box's centre (it stands on BOX_FLOAT)
  const p: V3 = [mix(c0[0], c1[0], t), mix(c0[1], c1[1], t) + Math.sin(t * Math.PI) * 0.5, mix(c0[2], c1[2], t)];
  return {p, s: mix(0.36, 1, t), rx: mix(1.2, 0, t), ry: mix(-0.35, 0, t), show: k(f, BOX0, BOX0 + 4)};
};
const screen = (f: number) => `pw${f < 42 ? 0 : Math.min(8, Math.floor((f - 42) / 3) + 1)}`;
// the padlock: from the floating 7z to the dialog's lock tile
const FLY0 = 4, FLY1 = 30;

const Scene: React.FC<{f: number; front?: boolean}> = ({f, front}) => {
  const sink = k(f, 2, 18, inOut);                         // without its lock the 7z and its glass shrink away where they float
  const fly = k(f, FLY0, FLY1, Easing.bezier(0.3, 0, 0.2, 1));
  const tile = uiW(winPlace(f), TILE_UV[0], TILE_UV[1], RISE * k(f, 10, 24));
  const lp: V3 = [mix(LOCK_END[0], tile[0], fly), mix(LOCK_END[1], tile[1], fly) + Math.sin(fly * Math.PI) * 0.8, mix(LOCK_END[2], tile[2] + 0.05, fly)];
  const ls = mix(1, 0.98, fly);
  return (
    <>
      <CameraRig at={at} f={f} />
      {front ? <StudioLights /> : <Studio3 />}
      {!front && <Blob x={0} z={0.05} w={3.6 * 1.4} d={2.7 * 1.5} o={0.5} />}
      <PhotoBox />
      {front && f >= BOX0 && (() => {
        const b = boxState(f);
        return (
          <group position={b.p} rotation={[b.rx, b.ry, 0]} scale={[b.s * b.show, b.s * b.show, b.s * b.show]}>
            <group position={[0, -0.53, 0]}><PhotoBox /></group>
          </group>
        );
      })()}
      {sink < 1 && (
        <group position={REST} scale={[1 - sink, 1 - sink, 1 - sink]}>
          <SevenZ f={S2_LAST} glass={1} lock={false} />
        </group>
      )}
      {f < FLY1 + 1 && (
        <group position={lp} scale={[ls, ls, ls]} rotation={[0, mix(0.2, 0, fly), 0]}>
          <Padlock />
        </group>
      )}
    </>
  );
};

const LockGlyph: React.FC<{size: number; open: number}> = ({size, open}) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="none">
    <path d={`M7.5 10.5V8a4.5 4.5 0 0 1 9 0v${mix(2.5, -1.2, open)}`} stroke="#fff" strokeWidth={2.4} strokeLinecap="round" transform={`translate(${open * 2.2} ${-open * 2.4})`} />
    <rect x="4.5" y="10.5" width="15" height="10.5" rx="2.6" fill="#fff" />
  </svg>
);

export const S3Unlock: React.FC = () => {
  const f = useCurrentFrame();
  const place = winPlace(f);
  const src = staticFile(`${UI}/${screen(f)}.png`);
  const sheet = k(f, 10, 24);
  const gone = 1 - k(f, 82, 90);                            // the dialog and its opened lock leave together
  const exit = k(f, 84, 96);
  const slotT = f < 60 ? sheet : 1;
  const okP = uiScreen(at, f, place, PW[0] + PW[2] - 46, PW[1] + PW[3] - 37, RISE * sheet);
  const ptr = along([[44, W * 0.72, H * 0.86], [66, okP.x, okP.y], [80, okP.x, okP.y]], f);
  // the dialog's own lock tile: takes over from the flying padlock (orange → the dialog's blue), then on OK opens orange
  const tileP = uiScreen(at, f, place, TILE_UV[0], TILE_UV[1], RISE * sheet + 0.02);
  const tileS = uiScreen(at, f, place, TILE_UV[0] + 23, TILE_UV[1], RISE * sheet + 0.02);
  const size = Math.abs(tileS.x - tileP.x) * 2 * 1.08;
  const arrive = k(f, FLY1 - 2, FLY1 + 2), toBlue = k(f, FLY1 + 2, FLY1 + 14);
  const open = k(f, 72, 84, Easing.out(Easing.back(2.2))), burst = k(f, 74, 96);
  const orange = f < 70 ? 1 - toBlue : k(f, 70, 76);
  const dlg = uiScreen(at, f, place, PW[0] + PW[2] / 2, PW[1] + PW[3] / 2, RISE * sheet);
  return (
    <AbsoluteFill>
      <Backdrop />
      <AbsoluteFill><ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}><Scene f={f} /></ThreeCanvas></AbsoluteFill>
      <AbsoluteFill style={{filter: winBlur(f) > 0.05 ? `blur(${winBlur(f).toFixed(2)}px)` : undefined}}>
        {f >= 80 && <Win3D at={at} f={f} place={place} src={staticFile(`${UI}/inner.png`)} opacity={winOpacity(f)}
          slots={[{rect: CHIP, t: chipLift(f), pad: 3, radius: 14}]} />}
        {exit < 1 && <Win3D at={at} f={f} place={place} src={src} opacity={winOpacity(f) * (1 - exit)} dim={sheet}
          slots={[{rect: PW, t: slotT, pad: 0, radius: 16}]} shadow={f < 80} />}
      </AbsoluteFill>
      <AbsoluteFill style={{opacity: gone, transformOrigin: `${dlg.x}px ${dlg.y}px`, transform: `translateY(${-40 * (1 - gone)}px) scale(${mix(1, 0.94, 1 - gone)})`}}>
        {sheet > 0.001 && <LiftLayer at={at} f={f} place={place} src={src} spec={{rect: PW, t: sheet, pad: 0, radius: 16, grow: 0.08, rise: RISE}} />}
        {arrive > 0 && (
          <div style={{position: 'absolute', left: tileP.x, top: tileP.y, transform: 'translate(-50%, -50%)', opacity: arrive, zIndex: 30}}>
            <div style={{position: 'absolute', left: '50%', top: '50%', width: size * (1.4 + burst * 2.2), height: size * (1.4 + burst * 2.2), transform: 'translate(-50%, -50%)',
              borderRadius: '50%', border: `${5 * (1 - burst)}px solid ${ORANGE}`, opacity: burst > 0 ? 1 - burst : 0}} />
            <div style={{width: size, height: size, borderRadius: size * 0.24, background: `color-mix(in srgb, ${ORANGE} ${Math.round(orange * 100)}%, #3A7BF7)`, display: 'grid', placeItems: 'center',
              transform: `scale(${1 + 0.18 * Math.sin(open * Math.PI)})`, boxShadow: `0 ${size * 0.12}px ${size * 0.3}px rgba(244,113,61,${0.4 * open})`}}>
              <LockGlyph size={size * 0.6} open={open} />
            </div>
          </div>
        )}
      </AbsoluteFill>
      {/* the chip stays sharp above the softening list until the box has come out of it */}
      {f >= 114 && f < BOX0 + 10 && (
        <LiftLayer at={at} f={f} place={place} src={staticFile(`${UI}/inner.png`)} opacity={1 - k(f, BOX0 + 2, BOX0 + 9)}
          spec={{rect: CHIP, t: chipLift(f), pad: 3, radius: 14, grow: 0.2, rise: CHIP_RISE}} />
      )}
      <AbsoluteFill><ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 100}}><Scene f={f} front /></ThreeCanvas></AbsoluteFill>
      <Pointer x={ptr.x} y={ptr.y} f={f} clicks={[72]} opacity={k(f, 44, 50) * (1 - k(f, 78, 84))} />
    </AbsoluteFill>
  );
};
