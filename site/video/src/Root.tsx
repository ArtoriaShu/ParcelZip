import React from 'react';
import {Composition} from 'remotion';
import {DisguiseFilm, DISGUISE_FRAMES} from './DisguiseFilm';
import {NestedFilm, NESTED_FRAMES} from './NestedFilm';
import {PromoFilm, PROMO_FRAMES, SHOTS} from './promo/PromoFilm';
import {DemoTransition, DEMO_FRAMES} from './promo/DemoTransition';
import {DemoTransitionV2, DEMO2_FRAMES} from './promo/DemoTransitionV2';
import {DemoTransitionV3, DEMO3_FRAMES} from './promo/DemoTransitionV3';
import {LANG} from './promo/lang';

// Promo film (whole, and each shot on its own for review) + the earlier tutorial clips.
// UI captures come from capture/shoot.cjs <story>; demo files from capture/make-demo.cjs.
export const Root: React.FC = () => (
  <>
    {/* promo-zh, or promo-en when rendered with PROMO_LANG=en (input props {lang: 'en'}) */}
    <Composition id={`promo-${LANG}`} component={PromoFilm} durationInFrames={PROMO_FRAMES} fps={30} width={1920} height={1080} />
    {SHOTS.map(({id, C, frames}) => (
      <Composition key={id} id={id} component={C} durationInFrames={frames} fps={30} width={1920} height={1080} />
    ))}
    {/* trial: unboxing → cards → real UI in one shared space, with the new captions */}
    <Composition id="promo-demo-transition" component={DemoTransition} defaultProps={{captions: true}} durationInFrames={DEMO_FRAMES} fps={30} width={1920} height={1080} />
    <Composition id="promo-demo-transition-v2" component={DemoTransitionV2} durationInFrames={DEMO2_FRAMES} fps={30} width={1920} height={1080} />
    <Composition id="promo-demo-transition-v3" component={DemoTransitionV3} durationInFrames={DEMO3_FRAMES} fps={30} width={1920} height={1080} />
    <Composition id="disguise-zh" component={DisguiseFilm} durationInFrames={DISGUISE_FRAMES} fps={30} width={1920} height={1080} />
    <Composition id="nested-zh" component={NestedFilm} durationInFrames={NESTED_FRAMES} fps={30} width={1920} height={1080} />
  </>
);
