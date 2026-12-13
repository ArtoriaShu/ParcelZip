// Shared stage for the tutorial films: a lit dark studio, a 3D camera that drives CSS transforms,
// and a projection helper so overlays (cursor, labels) land on the right pixel of a captured UI.
import React from 'react';
import {AbsoluteFill, Easing, Img, interpolate} from 'remotion';

export const FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'PingFang SC', 'Segoe UI', sans-serif";
export const MONO = "ui-monospace, 'SF Mono', Menlo, monospace";
export const ORANGE = '#FF6B47';
export const W = 1920, H = 1080, P = 1200;           // stage size and default focal distance
export const UI_W = 1600, UI_H = 975, S = 0.9;       // captured UI (CSS px) and its world scale
export const WIN_W = UI_W * S, WIN_H = UI_H * S;

export const ease = Easing.bezier(0.22, 1, 0.36, 1);
export const inOut = Easing.bezier(0.65, 0, 0.35, 1);
export const k = (f: number, a: number, b: number, e = ease) => interpolate(f, [a, b], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: e});
export const mix = (a: number, b: number, t: number) => a + (b - a) * t;
const rad = (d: number) => (d * Math.PI) / 180;

/** Camera: look-at point (x,y,z), tilt (rx down, ry sideways), focal distance p, and a 2D zoom. */
export type Cam = {x: number; y: number; z: number; rx: number; ry: number; p: number; zoom: number};
const BASE: Cam = {x: 0, y: 0, z: 0, rx: 0, ry: 0, p: P, zoom: 1};
export type CamKeys = [number, Partial<Cam>][];
/** Eased interpolation between camera keys (unspecified fields fall back to the defaults). */
export const camera = (keys: CamKeys) => (f: number): Cam => {
  let i = 0;
  while (i < keys.length - 2 && f >= keys[i + 1][0]) i++;
  const [fa, A] = keys[i], [fb, B] = keys[i + 1];
  const t = interpolate(f, [fa, fb], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: inOut});
  const a = {...BASE, ...A}, b = {...BASE, ...B};
  return Object.fromEntries((Object.keys(BASE) as (keyof Cam)[]).map(key => [key, mix(a[key], b[key], t)])) as Cam;
};

/** CSS transform for a full-stage element whose content is centred at world (x,y,z); `extra` is in object space. */
export const place = (c: Cam, x: number, y: number, z: number, extra = '') =>
  `scale(${c.zoom}) perspective(${c.p}px) rotateX(${-c.rx}deg) rotateY(${c.ry}deg) translate3d(${x - c.x}px, ${y - c.y}px, ${z - c.z}px) ${extra}`;
/** Same projection in JS (screen px), plus depth z (>0 is nearer than the look-at point). */
export const project = (c: Cam, x: number, y: number, z: number) => {
  let px = x - c.x, py = y - c.y, pz = z - c.z;
  const ay = rad(c.ry), ax = rad(-c.rx);
  [px, pz] = [px * Math.cos(ay) + pz * Math.sin(ay), -px * Math.sin(ay) + pz * Math.cos(ay)];
  [py, pz] = [py * Math.cos(ax) - pz * Math.sin(ax), py * Math.sin(ax) + pz * Math.cos(ax)];
  const s = c.p / (c.p - pz);
  return {x: W / 2 + px * s * c.zoom, y: H / 2 + py * s * c.zoom, s: s * c.zoom, z: pz};
};
/** A point of the captured UI (CSS px) on a window centred at world (0,0,z). */
export const uiPoint = (u: number, v: number, z = 0) => ({x: (u - UI_W / 2) * S, y: (v - UI_H / 2) * S, z});

export const Studio: React.FC<{c: Cam}> = ({c}) => (
  <>
    <AbsoluteFill style={{background: 'radial-gradient(60% 70% at 78% 8%, rgba(255,120,70,.28), transparent 60%), radial-gradient(50% 60% at 10% 100%, rgba(90,110,255,.14), transparent 65%), radial-gradient(120% 90% at 50% 40%, #26262C 0%, #141417 55%, #0A0A0C 100%)'}} />
    <AbsoluteFill style={{transform: place(c, 0, 520, -1400, 'rotateX(90deg)')}}>
      <div style={{position: 'absolute', left: W / 2 - 3000, top: H / 2 - 3000, width: 6000, height: 6000,
        background: 'radial-gradient(closest-side, rgba(255,255,255,.07), rgba(255,255,255,.02) 60%, transparent), repeating-linear-gradient(0deg, rgba(255,255,255,.045) 0 2px, transparent 2px 120px), repeating-linear-gradient(90deg, rgba(255,255,255,.045) 0 2px, transparent 2px 120px)'}} />
    </AbsoluteFill>
  </>
);
export const Grain: React.FC<{f: number}> = ({f}) => (
  <AbsoluteFill style={{zIndex: 50, pointerEvents: 'none', mixBlendMode: 'overlay', opacity: 0.2}}>
    <svg width={W} height={H}><filter id="g"><feTurbulence type="fractalNoise" baseFrequency=".85" numOctaves={2} seed={f % 12} /></filter><rect width={W} height={H} filter="url(#g)" /></svg>
  </AbsoluteFill>
);
export const Vignette = () => <AbsoluteFill style={{zIndex: 49, pointerEvents: 'none', background: 'radial-gradient(85% 85% at 50% 45%, transparent 55%, rgba(0,0,0,.6))'}} />;

/** Pointer with press feedback and click ripples, drawn in screen space. */
export const Pointer: React.FC<{x: number; y: number; f: number; clicks: number[]; opacity: number}> = ({x, y, f, clicks, opacity}) => {
  if (opacity <= 0.01) return null;
  const press = Math.max(0, ...clicks.map(cf => (f >= cf && f < cf + 8 ? 1 - (f - cf) / 8 : 0)));
  const rings = clicks.map(cf => (f >= cf && f < cf + 16 ? (f - cf) / 16 : -1)).filter(v => v >= 0);
  return (
    <div style={{position: 'absolute', left: x, top: y, zIndex: 40, opacity}}>
      {rings.map((r, j) => <div key={j} style={{position: 'absolute', left: -34 * r - 6, top: -34 * r - 6, width: 68 * r + 12, height: 68 * r + 12, borderRadius: '50%', border: `3px solid rgba(255,255,255,${0.9 * (1 - r)})`}} />)}
      <svg width={54} height={54} viewBox="0 0 24 24" style={{position: 'absolute', left: -11, top: -7, transform: `scale(${1 - press * 0.16})`, transformOrigin: '11px 7px', filter: 'drop-shadow(0 6px 8px rgba(0,0,0,.55))'}}>
        <path d="M5 3l14 8-6 1.6L9.8 19z" fill="#fff" stroke="#18181B" strokeWidth={1.4} strokeLinejoin="round" />
      </svg>
    </div>
  );
};
/** Piecewise-eased path through [frame, x, y] keys. */
export const along = (keys: number[][], f: number) => {
  let i = 0;
  while (i < keys.length - 2 && f >= keys[i + 1][0]) i++;
  const a = keys[i], b = keys[i + 1];
  const t = interpolate(f, [a[0], b[0]], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: inOut});
  return {x: mix(a[1], b[1], t), y: mix(a[2], b[2], t)};
};

/**
 * A captured UI as a window in the scene. It is laid out at 2× and scaled down so the 3D layer is
 * rasterised with enough pixels for close-ups. `dim` darkens it slightly while a region is lifted.
 */
export type Slot = {rect: number[]; t: number; pad?: number; radius?: number};
export const UIWindow: React.FC<{c: Cam; src: string; z?: number; opacity?: number; dim?: number; slots?: Slot[]}> = ({c, src, z = 0, opacity = 1, dim = 0, slots = []}) => (
  <AbsoluteFill style={{transform: place(c, 0, 0, z), opacity}}>
    <div style={{position: 'absolute', left: W / 2 - WIN_W / 2, top: H / 2 - WIN_H / 2, width: WIN_W * 2, height: WIN_H * 2, borderRadius: 28, overflow: 'hidden',
      transform: 'scale(0.5)', transformOrigin: '0 0', boxShadow: '0 0 0 2px rgba(0,0,0,.08), 0 120px 180px -80px rgba(24,24,27,.45)'}}>
      <Img src={src} style={{width: '100%', height: '100%', display: 'block'}} />
      <div style={{position: 'absolute', inset: 0, background: `rgba(24,24,27,${0.09 * dim})`}} />
      {/* where a region was lifted out, a slightly recessed empty slot is left behind (no doubled text) */}
      {slots.filter(sl => sl.t > 0.001).map(({rect, t, pad = 6, radius = 10}, i) => (
        <div key={i} style={{position: 'absolute', left: (rect[0] - pad) * S * 2, top: (rect[1] - pad) * S * 2, width: (rect[2] + pad * 2) * S * 2, height: (rect[3] + pad * 2) * S * 2,
          borderRadius: radius * 2, opacity: Math.min(1, t * 2.5), background: '#E7E7EA', boxShadow: 'inset 0 6px 14px rgba(24,24,27,.16), inset 0 0 0 2px rgba(24,24,27,.05)'}} />
      ))}
    </div>
  </AbsoluteFill>
);

/**
 * Lifts one region of a captured UI out of its window: the same pixels rise toward the camera on their
 * own card with a soft cast shadow, so the eye goes there without drawing a frame around it.
 * `rect` is [x, y, w, h] in UI px; `t` 0→1 is the lift.
 */
export const Lift: React.FC<{c: Cam; src: string; rect: number[]; t: number; pad?: number; radius?: number; grow?: number; rise?: number}> = ({c, src, rect, t, pad = 6, radius = 10, grow = 0.05, rise = 70}) => {
  if (t <= 0.001) return null;
  const [u, v, w, h] = [rect[0] - pad, rect[1] - pad, rect[2] + pad * 2, rect[3] + pad * 2];
  const ctr = uiPoint(u + w / 2, v + h / 2);
  return (
    <AbsoluteFill style={{transform: place(c, ctr.x, ctr.y - 4 * t, rise * t, `scale(${1 + grow * t})`)}}>
      <div style={{position: 'absolute', left: W / 2 - (w * S) / 2, top: H / 2 - (h * S) / 2, width: w * S * 2, height: h * S * 2, transform: 'scale(0.5)', transformOrigin: '0 0',
        borderRadius: radius * 2, overflow: 'hidden', background: '#fff',
        boxShadow: `0 ${70 * t}px ${90 * t}px -24px rgba(24,24,27,${0.32 * t}), 0 ${10 * t}px ${22 * t}px rgba(24,24,27,${0.12 * t}), 0 0 0 2px rgba(24,24,27,${0.06 * t}), inset 0 2px 0 rgba(255,255,255,.9)`}}>
        <Img src={src} style={{position: 'absolute', width: WIN_W * 2, height: WIN_H * 2, left: -u * S * 2, top: -v * S * 2, maxWidth: 'none'}} />
      </div>
    </AbsoluteFill>
  );
};
