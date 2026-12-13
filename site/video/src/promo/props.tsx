// Shared 3D props: open-top boxes with flaps, and the file cards drawn like the real filmstrip tiles.
import React from 'react';
import * as THREE from 'three';
import {FONT, INK, canvasTex, drawSunset} from './kit';

// A box with an open top: bottom + four walls, sized w×h×d, standing on y = 0 of its group.
export const Walls: React.FC<{w: number; h: number; d: number; mat: THREE.Material; t?: number}> = ({w, h, d, mat, t = 0.05}) => (
  <>
    <mesh position={[0, t / 2, 0]} scale={[w, t, d]} material={mat} castShadow receiveShadow><boxGeometry /></mesh>
    <mesh position={[0, h / 2, d / 2 - t / 2]} scale={[w, h, t]} material={mat} castShadow receiveShadow><boxGeometry /></mesh>
    <mesh position={[0, h / 2, -d / 2 + t / 2]} scale={[w, h, t]} material={mat} castShadow receiveShadow><boxGeometry /></mesh>
    <mesh position={[w / 2 - t / 2, h / 2, 0]} scale={[t, h, d]} material={mat} castShadow receiveShadow><boxGeometry /></mesh>
    <mesh position={[-w / 2 + t / 2, h / 2, 0]} scale={[t, h, d]} material={mat} castShadow receiveShadow><boxGeometry /></mesh>
  </>
);
/** Two flaps hinged on the left/right top edges; `open` 0→1 swings them out. */
export const Flaps: React.FC<{w: number; h: number; d: number; mat: THREE.Material; open: number}> = ({w, h, d, mat, open}) => (
  <>
    <group position={[-w / 2, h, 0]} rotation={[0, 0, open * 2.1]}>
      <mesh position={[w / 4, 0.02, 0]} scale={[w / 2, 0.04, d]} material={mat} castShadow><boxGeometry /></mesh>
    </group>
    <group position={[w / 2, h, 0]} rotation={[0, 0, -open * 2.1]}>
      <mesh position={[-w / 4, 0.02, 0]} scale={[w / 2, 0.04, d]} material={mat} castShadow><boxGeometry /></mesh>
    </group>
  </>
);

// file cards, in the order the real filmstrip shows them
export const CARDS: {label: string; kind: 'photo' | 'text' | 'pdf' | 'video'; color: string; seed?: number}[] = [
  {label: 'JPG', kind: 'photo', color: '', seed: 0}, {label: 'JPG', kind: 'photo', color: '', seed: 1}, {label: 'JPG', kind: 'photo', color: '', seed: 2},
  {label: 'JS', kind: 'text', color: '#B8860B'}, {label: 'MD', kind: 'text', color: '#3B6FD4'}, {label: 'PDF', kind: 'pdf', color: '#D93025'},
  {label: 'MP4', kind: 'video', color: ''}, {label: 'SRT', kind: 'text', color: '#8E8E93'}, {label: 'CSV', kind: 'text', color: '#1F8A4C'},
];
const TINTS = [['#2B2350', '#B9506A', '#F08A55'], ['#0F3B3A', '#3F8F87', '#F4E7C5'], ['#1B1E3A', '#5B4B8A', '#FFC27A']];
// square tiles drawn like the real filmstrip's: full-bleed media, white text tiles, a pill badge at the bottom left
export const cardTex = (c: typeof CARDS[number]) => canvasTex(640, 640, g => {
  const R = 80;
  const media = c.kind === 'photo' || c.kind === 'video';
  g.fillStyle = media ? '#2A2C30' : '#E6E6E8'; g.beginPath(); g.roundRect(0, 0, 640, 640, R); g.fill();
  g.save(); g.beginPath(); g.roundRect(media ? 0 : 8, media ? 0 : 8, media ? 640 : 624, media ? 640 : 624, media ? R : R - 8); g.clip();
  if (c.kind === 'photo') {
    const [a, b, d] = TINTS[c.seed!]; const sky = g.createLinearGradient(0, 0, 0, 640);
    sky.addColorStop(0, a); sky.addColorStop(0.6, b); sky.addColorStop(1, d); g.fillStyle = sky; g.fillRect(0, 0, 640, 640);
    if (c.seed === 0) drawSunset(g, 0, 0, 640, 640);
    else { g.fillStyle = a; g.beginPath(); g.moveTo(0, 420); [[150, 350], [290, 390], [440, 320], [640, 400]].forEach(([x, y]) => g.lineTo(x, y)); g.lineTo(640, 640); g.lineTo(0, 640); g.fill(); }
  } else if (c.kind === 'video') {
    g.fillStyle = '#FCFCFC'; g.fillRect(0, 0, 640, 640);
  } else if (c.kind === 'pdf') {
    g.fillStyle = '#FCFCFC'; g.fillRect(0, 0, 640, 640);
  } else {
    g.fillStyle = '#FCFCFC'; g.fillRect(0, 0, 640, 640);
    const cols = [c.color, '#B9BBC0', '#9EA1A6', c.color, '#B9BBC0', '#B9BBC0'];
    for (let i = 0; i < 6; i++) { g.fillStyle = cols[i % cols.length]; g.fillRect(56 + (i % 3) * 26, 70 + i * 52, [420, 300, 470, 260, 380, 330][i], 18); }
  }
  g.restore();
  // the badge pill, in the real filmstrip tile's proportions (measured on the 4× capture) so the hand-over doesn't double
  g.font = `600 98px ${FONT}`; const tw = g.measureText(c.label).width;
  const px = 44, ph = 147, py = 448, pw = 122 + tw + 54;
  g.fillStyle = media && c.kind === 'photo' ? 'rgba(235,235,238,.82)' : '#FFFFFF'; g.beginPath(); g.roundRect(px, py, pw, ph, ph / 2); g.fill();
  g.strokeStyle = 'rgba(30,32,34,.12)'; g.lineWidth = 4; g.stroke();
  g.fillStyle = media ? '#9A9CA1' : c.color; g.beginPath(); g.arc(115, py + ph / 2, 24, 0, 7); g.fill();
  g.fillStyle = INK; g.textBaseline = 'middle'; g.fillText(c.label, 166, py + ph / 2 - 10);
});

