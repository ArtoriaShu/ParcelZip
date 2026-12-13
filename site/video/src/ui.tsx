// Shared look for the tutorial clips: colours, icons and the ParcelZip window chrome.
// Mirrors site/tools/make_workspace.py so the videos match the site illustration.
import React from 'react';
import {Easing, interpolate} from 'remotion';

export const C = {
  ink: '#1F2328', mut: '#6B7280', faint: '#9CA3AF', line: '#E5E7EB', bg2: '#F4F5F7',
  blue: '#2563EB', blueT: '#DCE7FB', orange: '#C2410C', orangeT: '#FFEDD5', green: '#16A34A', acc: '#E0503A',
};
export const FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'PingFang SC', 'Hiragino Sans GB', 'Segoe UI', sans-serif";
export const MONO = "ui-monospace, 'SF Mono', Menlo, monospace";

const ease = Easing.bezier(0.22, 1, 0.36, 1);
/** 0→1 between frames a and b, eased and clamped. */
export const k = (f: number, a: number, b: number, e = ease) =>
  interpolate(f, [a, b], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: e});
export const mix = (a: number, b: number, t: number) => a + (b - a) * t;

const P: Record<string, string> = {
  'sidebar.left': '<rect x="3" y="5" width="18" height="14" rx="3"/><path d="M9 5v14"/>',
  'sidebar.right': '<rect x="3" y="5" width="18" height="14" rx="3"/><path d="M15 5v14"/>',
  folder: '<path d="M3 7.5a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
  'folder.plus': '<path d="M3 7.5a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M12 10.5v6M9 13.5h6"/>',
  extract: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5v8.5M8.5 12.5 12 16l3.5-3.5"/>',
  shield: '<path d="M12 3.2 19 6v5.2c0 4.4-2.9 7.9-7 9.6-4.1-1.7-7-5.2-7-9.6V6z"/><path d="m8.8 12.2 2.2 2.2 4.3-4.4"/>',
  wrench: '<path d="M14.6 4.2a4.6 4.6 0 0 0-5.5 6L3.8 15.5a1.9 1.9 0 0 0 2.7 2.7l5.3-5.3a4.6 4.6 0 0 0 6-5.5l-2.6 2.6-2.4-.3-.3-2.4z"/>',
  book: '<path d="M6.5 3.5H18v14H7a2 2 0 0 0-2 2V5a1.5 1.5 0 0 1 1.5-1.5zM5 19.5a2 2 0 0 0 2 2h11v-4"/><path d="M9.5 12l2.5-5.5 2.5 5.5M10.4 10.2h3.2"/>',
  'chev.down': '<path d="m7.5 10 4.5 4.5 4.5-4.5"/>',
  'chev.right': '<path d="m10 7.5 4.5 4.5-4.5 4.5"/>',
  box: '<path d="M3.5 4.5h17v4h-17zM5 8.5h14V19a1.5 1.5 0 0 1-1.5 1.5h-11A1.5 1.5 0 0 1 5 19zM10 12h4"/>',
  film: '<rect x="3.5" y="6" width="17" height="12" rx="2.5"/><path d="M8 6v12M16 6v12M3.5 10h4.5M3.5 14h4.5M16 10h4.5M16 14h4.5"/>',
  doc: '<path d="M6.5 3h7l4.5 4.5V21h-11.5z"/><path d="M13.5 3v4.5H18M9 12.5h6M9 16h6"/>',
  photo: '<rect x="3.5" y="5" width="17" height="14" rx="2.5"/><path d="m3.5 16 5-5 4 4 3-3 5 5"/><circle cx="15.5" cy="9.3" r="1.4"/>',
  layers: '<path d="M12 3.5 21 8l-9 4.5L3 8z"/><path d="m3 12 9 4.5 9-4.5M3 16l9 4.5 9-4.5"/>',
  check: '<path d="m5 12.5 4.5 4.5L19 7.5"/>',
  sparkle: '<path d="M12 3.5 13.7 9 19 10.5 13.7 12 12 17.5 10.3 12 5 10.5 10.3 9z"/>',
  play: '<path d="M9 7.5v9l7.5-4.5z"/>',
};

export const Icon: React.FC<{n: string; s?: number; c?: string; w?: number; fill?: string; style?: React.CSSProperties}> = ({n, s = 18, c = C.ink, w = 1.7, fill = 'none', style}) => (
  <svg width={s} height={s} viewBox="0 0 24 24" fill={fill} stroke={c} strokeWidth={w * 24 / s} strokeLinecap="round" strokeLinejoin="round"
    style={{display: 'block', flex: 'none', ...style}} dangerouslySetInnerHTML={{__html: P[n]}} />
);

export const Cursor: React.FC<{x: number; y: number; press?: number}> = ({x, y, press = 0}) => (
  <div style={{position: 'absolute', left: x, top: y, transform: `scale(${1 - press * 0.18})`, transformOrigin: '4px 3px', zIndex: 50, filter: 'drop-shadow(0 3px 5px rgb(0 0 0/.3))'}}>
    <svg width="30" height="38" viewBox="0 0 30 38"><path d="M3 2v28l7.5-7 5 11.5 5-2.2-5-11.3H26z" fill="#111" stroke="#fff" strokeWidth="2.2" strokeLinejoin="round" /></svg>
    {press > 0 && <div style={{position: 'absolute', left: -14, top: -15, width: 36, height: 36, borderRadius: 18, border: `3px solid ${C.blue}`, opacity: 1 - press, transform: `scale(${0.4 + press})`}} />}
  </div>
);

export const Capsule: React.FC<{children: React.ReactNode; bg?: string; bd?: string; style?: React.CSSProperties}> = ({children, bg = '#fff', bd = '#DFE3E8', style}) => (
  <div style={{display: 'flex', alignItems: 'center', gap: 14, height: 32, padding: '0 13px', borderRadius: 16, background: bg, border: `1px solid ${bd}`, ...style}}>{children}</div>
);
