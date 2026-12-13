// Promo shot 5 — "即刻预览": one held framing of the window that took in the cards. The preview pane rises as a card
// and stays up; clicking through the list only changes what it shows: the photo (where shot 4 left it), route.js,
// 游记.md, 行程安排.csv. No pushing in and out.
import React from 'react';
import {ThreeCanvas} from '@remotion/three';
import {AbsoluteFill, staticFile, useCurrentFrame} from 'remotion';
import {T, TX, UI} from './lang';
import {Pointer, along} from '../stage';
import {Backdrop, Blob, CameraRig, Studio3, V3, W, H, inOut, k, shot3} from './kit';
import {CAM_END_V3} from './DemoTransitionV3';
import {WIN_B, key} from './space';
import {Win3D, uiScreen, uiW} from './world';
import type {Line} from './kit';

export const S5_FRAMES = 180;
const VIEW = uiW(WIN_B, 1190, 330);
// list on the left (its rows can be clicked), the raised preview large on the right, the lower left free for the caption
export const CAM_PREVIEW: [V3, V3] = [[VIEW[0] + 0.3, VIEW[1] + 0.9, VIEW[2] + 14.5], VIEW];
export const CAM_PREVIEW_END: [V3, V3] = [[CAM_PREVIEW[0][0] - 0.15, CAM_PREVIEW[0][1], CAM_PREVIEW[0][2] - 0.3], VIEW];
export const at5 = shot3([key(0, CAM_END_V3), key(24, CAM_PREVIEW), key(S5_FRAMES, CAM_PREVIEW_END)]);
export const S5_LINES: Line[] = [{from: 10, to: 178, ...TX.s5}];
// which capture the window shows: a click switches it instantly, like the app
const SCHEDULE: [number, string][] = [[0, 'p1'], [37, 'p4'], [87, 'p3'], [137, 'p5']];
export const screenAt5 = (f: number) => { let s = SCHEDULE[0][1]; for (const [t, n] of SCHEDULE) if (f >= t) s = n; return s; };
export const previewLift = (f: number) => k(f, 4, 22, inOut);
// the preview's upper part: the file name and the content (the photo, the code, the text, the table)
export const PREVIEW_RECT = [T.preview[0], T.preview[1] - 46, T.preview[2], 478];
export const PREVIEW_LIFT = {rect: PREVIEW_RECT, pad: -4, radius: 12, grow: 0.12, rise: 0.7};

export const S5Preview: React.FC = () => {
  const f = useCurrentFrame();
  const src = staticFile(`${UI}/${screenAt5(f)}.png`);
  // rows are clicked where they are in view (their size and date columns)
  const row = (key: string) => { const r = T[key as keyof typeof T] as number[]; return uiScreen(at5, f, WIN_B, 700, r[1] + r[3] / 2); };
  const r4 = row('p4.row'), r3 = row('p3.row'), r5 = row('p5.row');
  const ptr = along([[20, W * 0.42, H * 0.82], [33, r4.x, r4.y], [44, r4.x, r4.y], [82, r3.x, r3.y], [94, r3.x, r3.y], [132, r5.x, r5.y], [146, r5.x, r5.y], [166, r5.x - 60, r5.y + 120]], f);
  const lift = previewLift(f);
  return (
    <AbsoluteFill>
      <Backdrop />
      <AbsoluteFill>
        <ThreeCanvas width={W} height={H} shadows flat camera={{fov: 30, near: 0.1, far: 200}}>
          <CameraRig at={at5} f={f} />
          <Studio3 />
          <Blob x={WIN_B.x0 + 8} z={WIN_B.z - 0.4} w={17.6} d={3.2} o={0.22} />
        </ThreeCanvas>
      </AbsoluteFill>
      <AbsoluteFill>
        <Win3D at={at5} f={f} place={WIN_B} src={src} dim={lift} slots={[{rect: PREVIEW_RECT, t: lift, pad: -4, radius: 12}]} lifts={[{...PREVIEW_LIFT, t: lift}]} />
      </AbsoluteFill>
      <Pointer x={ptr.x} y={ptr.y} f={f} clicks={[36, 86, 136]} opacity={k(f, 20, 26) * (1 - k(f, 156, 166))} />
    </AbsoluteFill>
  );
};
