// One space for the whole promo: the real app windows stand in the 3D studio.
// A window is still the real capture drawn by the browser (its text stays sharp at 4K), but its four corners are
// world points projected with the shot's Three.js camera, and the page is mapped onto them with a homography
// (CSS matrix3d). Lifted regions are the same pixels on their own quad, raised toward the camera along the window's
// normal; the recess they leave is drawn inside the window. Pointers, labels and lock tiles project the same way.
// Layer order in a shot, back to front: studio canvas · windows (+ lifts) · front canvas · overlays · captions.
import React from 'react';
import {Img} from 'remotion';
import {V3, toScreen, shot3} from './kit';

type At = ReturnType<typeof shot3>;
export type Place = {x0: number; yT: number; z: number; upx: number; uiW: number; uiH: number};
/** The Windows captures: 1600×975 UI px at 4×; 1 UI px = 0.01 world units. */
export const winPlace = (x0: number, yT: number, z: number): Place => ({x0, yT, z, upx: 0.01, uiW: 1600, uiH: 975});
/** A UI pixel of a placed window as a world point (dz moves it off the window along its normal). */
export const uiW = (p: Place, u: number, v: number, dz = 0): V3 => [p.x0 + u * p.upx, p.yT - v * p.upx, p.z + dz];
export const centre = (p: Place): V3 => uiW(p, p.uiW / 2, p.uiH / 2);
export const lerpPlace = (a: Place, b: Place, t: number): Place => ({...a, x0: a.x0 + (b.x0 - a.x0) * t, yT: a.yT + (b.yT - a.yT) * t, z: a.z + (b.z - a.z) * t});

// ── homography: the element's rectangle onto four screen points ──
const solve = (A: number[][], b: number[]) => {
  const n = b.length, M = A.map((r, i) => [...r, b[i]]);
  for (let c = 0; c < n; c++) {
    let p = c; for (let r = c + 1; r < n; r++) if (Math.abs(M[r][c]) > Math.abs(M[p][c])) p = r;
    [M[c], M[p]] = [M[p], M[c]];
    for (let r = 0; r < n; r++) if (r !== c) { const m = M[r][c] / M[c][c]; for (let j = c; j <= n; j++) M[r][j] -= m * M[c][j]; }
  }
  return M.map((r, i) => r[n] / r[i]);
};
export type Pt = {x: number; y: number};
export const matrix3d = (w: number, h: number, q: Pt[]) => {
  const src = [[0, 0], [w, 0], [w, h], [0, h]], A: number[][] = [], b: number[] = [];
  src.forEach(([x, y], i) => {
    A.push([x, y, 1, 0, 0, 0, -q[i].x * x, -q[i].x * y]); b.push(q[i].x);
    A.push([0, 0, 0, x, y, 1, -q[i].y * x, -q[i].y * y]); b.push(q[i].y);
  });
  const [a0, a1, a2, b0, b1, b2, c0, c1] = solve(A, b);
  return `matrix3d(${[a0, b0, 0, c0, a1, b1, 0, c1, 0, 0, 1, 0, a2, b2, 0, 1].map(v => v.toFixed(9)).join(',')})`;
};
/** Screen corners (TL, TR, BR, BL) of a UI rectangle of a placed window, raised by dz and scaled about its centre. */
export const quadOf = (at: At, f: number, p: Place, r: number[], dz = 0, scale = 1): Pt[] => {
  const [u, v, w, h] = r, cu = u + w / 2, cv = v + h / 2, hw = (w / 2) * scale, hh = (h / 2) * scale;
  return [[cu - hw, cv - hh], [cu + hw, cv - hh], [cu + hw, cv + hh], [cu - hw, cv + hh]].map(([a, b]) => toScreen(at, f, uiW(p, a, b, dz)));
};

export type Slot = {rect: number[]; t: number; pad?: number; radius?: number};
export type LiftSpec = {rect: number[]; t: number; src?: string; pad?: number; radius?: number; grow?: number; rise?: number};
/**
 * A real app window in the studio. `rise` of a lift is in world units toward the camera. The page is laid out at
 * 2× its UI size so the 4K raster matches the 4× capture.
 */
export const Win3D: React.FC<{at: At; f: number; place: Place; src: string; opacity?: number; dim?: number; slots?: Slot[]; lifts?: LiftSpec[];
  radius?: number; shadow?: boolean; covers?: {rect: number[]; color: string}[]; reveal?: {rect: number[]; radius: number}}> =
  ({at, f, place, src, opacity = 1, dim = 0, slots = [], lifts = [], radius = 28, shadow = true, covers = [], reveal}) => {
  if (opacity <= 0.001) return null;
  const EW = place.uiW * 2, EH = place.uiH * 2;
  const q = quadOf(at, f, place, [0, 0, place.uiW, place.uiH]);
  return (
    <>
      <div style={{position: 'absolute', left: 0, top: 0, width: EW, height: EH, transformOrigin: '0 0', transform: matrix3d(EW, EH, q), opacity,
        borderRadius: radius * 2, overflow: 'hidden', background: '#fff',
        // reveal: only this part of the page is there yet (the window unfolding from it); in page px
        clipPath: reveal ? `inset(${reveal.rect[1] * 2}px ${(place.uiW - reveal.rect[0] - reveal.rect[2]) * 2}px ${(place.uiH - reveal.rect[1] - reveal.rect[3]) * 2}px ${reveal.rect[0] * 2}px round ${reveal.radius * 2}px)` : undefined,
        boxShadow: shadow && !reveal ? '0 0 0 3px rgba(0,0,0,.07), 0 90px 160px -60px rgba(30,32,34,.35)' : 'none'}}>
        <Img src={src} style={{width: '100%', height: '100%', display: 'block'}} />
        {/* covers: parts of the page held back until something else hands them over (e.g. the filmstrip tiles) */}
        {covers.map(({rect, color}, i) => <div key={i} style={{position: 'absolute', left: rect[0] * 2, top: rect[1] * 2, width: rect[2] * 2, height: rect[3] * 2, background: color}} />)}
        <div style={{position: 'absolute', inset: 0, background: `rgba(24,24,27,${0.09 * dim})`}} />
        {slots.filter(s => s.t > 0.001).map(({rect, t, pad = 6, radius: rr = 10}, i) => (
          <div key={i} style={{position: 'absolute', left: (rect[0] - pad) * 2, top: (rect[1] - pad) * 2, width: (rect[2] + pad * 2) * 2, height: (rect[3] + pad * 2) * 2,
            borderRadius: rr * 2, opacity: Math.min(1, t * 2.5), background: '#E7E7EA', boxShadow: 'inset 0 6px 14px rgba(24,24,27,.16), inset 0 0 0 2px rgba(24,24,27,.05)'}} />
        ))}
      </div>
      {lifts.filter(l => l.t > 0.001).map((l, i) => <LiftLayer key={i} at={at} f={f} place={place} src={l.src ?? src} opacity={opacity} spec={l} />)}
    </>
  );
};
/** One lifted region on its own (also usable without its window). */
export const LiftLayer: React.FC<{at: At; f: number; place: Place; src: string; opacity?: number; spec: LiftSpec}> = ({at, f, place, src, opacity = 1, spec}) => {
  const {rect, t, pad = 6, radius = 10, grow = 0.05, rise = 0.9} = spec;
  if (t <= 0.001) return null;
  const [u, v, w, h] = [rect[0] - pad, rect[1] - pad, rect[2] + pad * 2, rect[3] + pad * 2];
  const EW = w * 2, EH = h * 2;
  const q = quadOf(at, f, place, [u, v, w, h], rise * t, 1 + grow * t);
  return (
    <div style={{position: 'absolute', left: 0, top: 0, width: EW, height: EH, transformOrigin: '0 0', transform: matrix3d(EW, EH, q), opacity,
      borderRadius: radius * 2, overflow: 'hidden', background: '#fff',
      boxShadow: `0 ${70 * t}px ${90 * t}px -24px rgba(24,24,27,${0.32 * t}), 0 ${10 * t}px ${22 * t}px rgba(24,24,27,${0.12 * t}), 0 0 0 2px rgba(24,24,27,${0.06 * t})`}}>
      <Img src={src} style={{position: 'absolute', width: place.uiW * 2, height: place.uiH * 2, left: -u * 2, top: -v * 2, maxWidth: 'none'}} />
    </div>
  );
};
/**
 * Only part of a window, as its own small layer: the page cut to `rect` (UI px), mapped onto that part of the window
 * plane. Used while a window unfolds out of one region — cheaper and steadier to composite than clipping the whole page.
 */
export const PartWindow: React.FC<{at: At; f: number; place: Place; src: string; rect: number[]; radius: number; opacity?: number}> = ({at, f, place, src, rect, radius, opacity = 1}) => {
  const [u, v, w, h] = rect, EW = w * 2, EH = h * 2;
  const q = quadOf(at, f, place, rect);
  return (
    <div style={{position: 'absolute', left: 0, top: 0, width: EW, height: EH, transformOrigin: '0 0', transform: matrix3d(EW, EH, q), opacity,
      borderRadius: radius * 2, overflow: 'hidden', background: '#fff', boxShadow: '0 0 0 3px rgba(0,0,0,.06)'}}>
      <Img src={src} style={{position: 'absolute', width: place.uiW * 2, height: place.uiH * 2, left: -u * 2, top: -v * 2, maxWidth: 'none'}} />
    </div>
  );
};
/** A plain coloured rectangle on a window's plane (UI px), e.g. to hold part of the page back. */
export const PlaneRect: React.FC<{at: At; f: number; place: Place; rect: number[]; color: string; opacity?: number}> = ({at, f, place, rect, color, opacity = 1}) => {
  const EW = rect[2] * 2, EH = rect[3] * 2;
  return <div style={{position: 'absolute', left: 0, top: 0, width: EW, height: EH, transformOrigin: '0 0', transform: matrix3d(EW, EH, quadOf(at, f, place, rect)), opacity, background: color}} />;
};
/** A screen point for a UI pixel of a placed window (for the pointer, labels, the lock tile). */
export const uiScreen = (at: At, f: number, p: Place, u: number, v: number, dz = 0) => toScreen(at, f, uiW(p, u, v, dz));
