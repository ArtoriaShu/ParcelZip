// The ParcelZip promo film (zh): a photo that hides a ZIP, which hides a "video" that is really an encrypted 7z,
// which holds files you can preview in place — on both apps. One studio, one camera language: every shot ends
// exactly where the next begins, and the captions run on one track above all of them.
import React from 'react';
import {AbsoluteFill, Series, useCurrentFrame} from 'remotion';
import {BrandCaption} from './kit';
import type {Line} from './kit';
import {S1Seed, S1_FRAMES, S1_LINES} from './S1Seed';
import {S2Video, S2_FRAMES, S2_LINES} from './S2Video';
import {S3Unlock, S3_FRAMES, S3_LINES} from './S3Unlock';
import {DemoTransitionV3, DEMO3_FRAMES, DEMO3_LINES} from './DemoTransitionV3';
import {S5Preview, S5_FRAMES, S5_LINES} from './S5Preview';
import {S6Platforms, S6_FRAMES, S6_LINES} from './S6Platforms';
import {S7Brand, S7_FRAMES} from './S7Brand';

export const SHOTS = [
  {id: 'promo-s1', C: S1Seed, frames: S1_FRAMES, lines: S1_LINES},
  {id: 'promo-s2', C: S2Video, frames: S2_FRAMES, lines: S2_LINES},
  {id: 'promo-s3', C: S3Unlock, frames: S3_FRAMES, lines: S3_LINES},
  {id: 'promo-s4', C: (() => <DemoTransitionV3 captions={false} film />) as React.FC, frames: DEMO3_FRAMES, lines: DEMO3_LINES},
  {id: 'promo-s5', C: S5Preview, frames: S5_FRAMES, lines: S5_LINES},
  {id: 'promo-s6', C: S6Platforms, frames: S6_FRAMES, lines: S6_LINES},
  {id: 'promo-s7', C: S7Brand, frames: S7_FRAMES, lines: [] as Line[]},
];
export const PROMO_FRAMES = SHOTS.reduce((s, x) => s + x.frames, 0);
export const SHOT_STARTS = SHOTS.map((_, i) => SHOTS.slice(0, i).reduce((s, x) => s + x.frames, 0));
const LINES: Line[] = SHOTS.flatMap((s, i) => s.lines.map(l => ({...l, from: l.from + SHOT_STARTS[i], to: Math.min(l.to, s.frames + (SHOTS[i + 1]?.frames ?? 0)) + SHOT_STARTS[i]})));
const BRAND_START = SHOT_STARTS[SHOTS.length - 1];

const Captions: React.FC = () => {
  const f = useCurrentFrame();
  // the orange bar stays from the first caption until the brand ending takes over
  return <BrandCaption f={f} lines={LINES.map(l => ({...l, to: Math.min(l.to, BRAND_START)}))} barTo={BRAND_START} />;
};

export const PromoFilm: React.FC = () => (
  <AbsoluteFill>
    <Series>
      {SHOTS.map(({id, C, frames}) => (
        <Series.Sequence key={id} durationInFrames={frames}><C /></Series.Sequence>
      ))}
    </Series>
    <Captions />
  </AbsoluteFill>
);
