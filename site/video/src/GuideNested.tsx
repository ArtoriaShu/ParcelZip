// Tutorial clip: open a disguised .mp4, browse the nested archives without extracting,
// then extract every layer in one go. 18 s at 30 fps, 1600×1000.
import React from 'react';
import {AbsoluteFill, Easing, interpolate, useCurrentFrame} from 'remotion';
import {C, Capsule, Cursor, FONT, Icon, MONO, k, mix} from './ui';

export const NESTED_FRAMES = 540;
/** Frame where each on-page caption step starts (the site highlights the matching step). */
export const NESTED_STEPS = [0, 88, 150, 270, 420];

const T = {
  zh: {extract: '解压', checking: '正在检查…', found: '找到隐藏的 ZIP64', mp4: 'MP4 视频 · 1.68 GB', zip: 'ZIP64 · 781 MB',
    tail: '从文件尾部定位 EOCD', banner: '检测到伪装 ZIP（MP4 视频）', cols: ['名称', '大小', '类型'], items: '412 项', archive: '压缩包',
    menu: ['智能解压', '解压到此处', '逐层解压全部内容'], hud: '正在逐层解压', layer: (i: number) => `第 ${i} / 3 层`,
    done: '已解出 3 层 · 412 个文件', clean: '中间文件已自动清理', folder: 'Demo_Pack', pdf: '说明.pdf', count: (n: number) => `${n} 项`},
  en: {extract: 'Extract', checking: 'Checking…', found: 'Hidden ZIP64 found', mp4: 'MP4 video · 1.68 GB', zip: 'ZIP64 · 781 MB',
    tail: 'EOCD located from the end of the file', banner: 'Disguised ZIP found (MP4 video)', cols: ['Name', 'Size', 'Kind'], items: '412 items', archive: 'ARCHIVE',
    menu: ['Smart Extract', 'Extract Here', 'Extract All Nested Layers'], hud: 'Extracting nested layers', layer: (i: number) => `Layer ${i} of 3`,
    done: '3 layers · 412 files extracted', clean: 'Intermediate archives cleaned up', folder: 'Demo_Pack', pdf: 'readme.pdf', count: (n: number) => `${n} items`},
};

const WX = 180, WY = 110, WW = 1240, WH = 760;
const ROW0 = 140, RH = 40;
const inOut = Easing.bezier(0.65, 0, 0.35, 1);

/** Piecewise camera: [frame, scale, focusX, focusY, rotateX, rotateY]. */
const CAM: number[][] = [
  [0, 1.3, 800, 520, 12, -8], [52, 1.3, 800, 520, 12, -8], [100, 1, 800, 500, 5, -4], [150, 1, 800, 500, 3, -3],
  [178, 1.2, 720, 300, 2, -2], [245, 1.2, 720, 300, 2, -2], [272, 1.08, 980, 330, 2, -1], [338, 1.08, 980, 330, 2, -1],
  [370, 1, 800, 520, 3, -3], [420, 1, 800, 520, 3, -3], [470, 0.96, 820, 500, 5, 9], [540, 0.96, 820, 500, 5, 9],
];
const cam = (f: number) => {
  let i = 0;
  while (i < CAM.length - 2 && f >= CAM[i + 1][0]) i++;
  const a = CAM[i], b = CAM[i + 1], t = interpolate(f, [a[0], b[0]], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: inOut});
  return a.map((v, j) => mix(v, b[j], t));
};

/** Cursor path: [frame, x, y]; clicks: frames where the button goes down. */
const PATH: number[][] = [
  [0, 1250, 860], [18, 1250, 860], [42, 805, 545], [140, 805, 545], [162, 560, 272], [188, 560, 272], [206, 575, 272],
  [262, 575, 272], [292, 1112, 140], [306, 1112, 140], [328, 1150, 284], [350, 1150, 284], [380, 1260, 760], [540, 1260, 760],
];
const CLICKS = [44, 50, 166, 172, 210, 216, 298, 336];
const cursorAt = (f: number) => {
  let i = 0;
  while (i < PATH.length - 2 && f >= PATH[i + 1][0]) i++;
  const a = PATH[i], b = PATH[i + 1], t = interpolate(f, [a[0], b[0]], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: inOut});
  const press = Math.max(0, ...CLICKS.map(c => (f >= c && f < c + 9 ? 1 - (f - c) / 9 : 0)));
  return {x: mix(a[1], b[1], t), y: mix(a[2], b[2], t), press};
};

type Row = {ic: string; name: string; size: string; kind: string};

export const GuideNested: React.FC<{lang: 'zh' | 'en'; flat?: boolean}> = ({lang, flat = false}) => {
  const f = useCurrentFrame();
  const L = T[lang];
  const [, s, fx, fy, rx, ry] = flat ? [0, 1, 800, 500, 0, 0] : cam(f);  // flat: no camera, for design stills
  const cur = cursorAt(f);

  // phases
  const open = k(f, 56, 92);                 // window grows out of the file card
  const scan = k(f, 92, 132, inOut);          // detection bar sweeps
  const found = k(f, 120, 134);
  const toBanner = k(f, 140, 162);            // detection card folds into the status-bar banner
  const lvl = f < 172 ? 0 : f < 216 ? 1 : 2;  // which archive layer is open
  const swap = lvl === 0 ? k(f, 140, 156) : lvl === 1 ? k(f, 172, 188) : k(f, 216, 232);
  const menu = f >= 300 && f < 338 ? k(f, 300, 310) : 0;
  const hud = k(f, 338, 352) * (1 - k(f, 410, 424));
  const prog = k(f, 344, 408, Easing.linear);
  const fin = k(f, 420, 470);
  const card = 1 - k(f, 56, 72);

  const rows: Row[][] = [
    [{ic: 'box', name: 'payload.zip', size: '781 MB', kind: 'ZIP64'}],
    [{ic: 'box', name: 'inner.7z', size: '778 MB', kind: '7z'}, {ic: 'doc', name: 'readme.txt', size: '2 KB', kind: 'TXT'}],
    [{ic: 'folder', name: 'photos', size: L.items, kind: ''}, {ic: 'photo', name: 'IMG_0412.CR3', size: '28.4 MB', kind: 'RAW'},
      {ic: 'doc', name: L.pdf, size: '1.2 MB', kind: 'PDF'}, {ic: 'doc', name: 'ep01.ass', size: '86 KB', kind: 'ASS'}],
  ];
  const crumbs = ['Demo_Pack.mp4', 'payload.zip', 'inner.7z'].slice(0, lvl + 1);
  const tree = [{ic: 'film', name: 'Demo_Pack.mp4', d: 0}, {ic: 'box', name: 'payload.zip', d: 1}, {ic: 'box', name: 'inner.7z', d: 2}];
  const hovered = (i: number) => (lvl === 0 && i === 0 && f > 160) || (lvl === 1 && i === 0 && f > 204);

  const plane: React.CSSProperties = {position: 'absolute', left: 0, top: 0, width: 1600, height: 1000,
    transformOrigin: '0 0', transform: `translate(${800 - fx * s}px, ${500 - fy * s}px) scale(${s})`};

  return (
    <AbsoluteFill style={{background: 'radial-gradient(120% 90% at 50% 20%, #F7F8FA 0%, #E6EAF0 70%, #DCE1E8 100%)', fontFamily: FONT, color: C.ink, overflow: 'hidden'}}>
      <AbsoluteFill>
        <AbsoluteFill style={{transform: `perspective(2400px) rotateX(${rx}deg) rotateY(${ry}deg)`}}>
          <div style={plane}>
            {/* the file on the desktop */}
            {card > 0 && (
              <div style={{position: 'absolute', left: 690, top: 400, width: 220, opacity: card, transform: `scale(${1 + 0.06 * Math.max(0, ...[44, 50].map(c => (f >= c && f < c + 8 ? 1 - (f - c) / 8 : 0)))})`, textAlign: 'center'}}>
                <div style={{height: 150, borderRadius: 18, background: 'linear-gradient(160deg,#1E3A5F,#3B82A6 60%,#F6C794)', display: 'grid', placeItems: 'center', boxShadow: '0 24px 40px -18px rgb(15 23 42/.45)'}}>
                  <div style={{width: 54, height: 54, borderRadius: 27, background: 'rgb(255 255 255/.92)', display: 'grid', placeItems: 'center'}}><Icon n="play" s={30} c={C.ink} fill={C.ink} /></div>
                </div>
                <div style={{marginTop: 14, fontSize: 19, fontWeight: 600}}>Demo_Pack.mp4</div>
                <div style={{fontSize: 15, color: C.mut, marginTop: 2}}>2.46 GB</div>
              </div>
            )}

            {/* the ParcelZip window */}
            {open > 0 && (
              <div style={{position: 'absolute', left: WX, top: WY, width: WW, height: WH, borderRadius: 16, background: '#fff', overflow: 'hidden',
                border: '1px solid #D5DAE1', boxShadow: '0 50px 90px -40px rgb(15 23 42/.45)', opacity: Math.min(1, open * 1.6),
                transformOrigin: '620px 360px', transform: `translateX(${-250 * fin}px) translateY(${-20 * fin}px) scale(${mix(0.2, 1, open) * mix(1, 0.74, fin)})`, filter: `saturate(${1 - 0.35 * fin})`}}>
                {/* toolbar */}
                <div style={{position: 'absolute', inset: '0 0 auto', height: 56, background: '#F7F8FA', borderBottom: `1px solid ${C.line}`}}>
                  {['#FF5F57', '#FEBC2E', '#28C840'].map((c, i) => <div key={c} style={{position: 'absolute', left: 20 + i * 22, top: 22, width: 13, height: 13, borderRadius: 7, background: c}} />)}
                  <Capsule style={{position: 'absolute', left: 92, top: 12}}><Icon n="sidebar.left" c="#3F4650" /><Icon n="folder" c="#3F4650" /><Icon n="folder.plus" c="#3F4650" /></Capsule>
                  <div style={{position: 'absolute', left: 232, top: 9, fontSize: 15, fontWeight: 650}}>Demo_Pack.mp4</div>
                  <div style={{position: 'absolute', left: 232, top: 30, fontSize: 12.5, color: found ? C.orange : C.faint}}>{found ? L.found : L.checking}</div>
                  <Capsule bg={C.blue} bd={C.blue} style={{position: 'absolute', left: 878, top: 12, color: '#fff', fontWeight: 600, fontSize: 14, gap: 8, boxShadow: menu ? '0 0 0 4px rgb(37 99 235/.25)' : 'none'}}>
                    <Icon n="extract" c="#fff" w={1.9} />{L.extract}<Icon n="chev.down" s={12} c="#fff" w={2} />
                  </Capsule>
                  <Capsule style={{position: 'absolute', left: 1018, top: 12}}><Icon n="shield" c="#3F4650" /><Icon n="wrench" c="#3F4650" /></Capsule>
                  <Capsule style={{position: 'absolute', left: 1100, top: 12, gap: 6, fontWeight: 600, fontSize: 13.5}}><Icon n="book" c="#3F4650" />GBK</Capsule>
                </div>
                {/* sidebar */}
                <div style={{position: 'absolute', left: 0, top: 56, width: 240, bottom: 34, background: C.bg2, borderRight: `1px solid ${C.line}`, padding: '18px 10px'}}>
                  <div style={{fontSize: 11.5, fontWeight: 600, color: C.faint, margin: '0 8px 10px'}}>{L.archive}</div>
                  {tree.map((n, i) => {
                    const show = i === 0 ? found : i < lvl ? 1 : i === lvl ? swap : 0;
                    if (!show) return null;
                    const sel = i === lvl;
                    return (
                      <div key={n.name} style={{display: 'flex', alignItems: 'center', gap: 8, height: 34, padding: `0 10px 0 ${10 + n.d * 18}px`, borderRadius: 8,
                        background: sel ? C.blueT : 'transparent', fontSize: 14.5, fontWeight: sel ? 600 : 400, opacity: show, transform: `translateX(${(1 - show) * -12}px)`}}>
                        <Icon n={i < lvl ? 'chev.down' : 'chev.right'} s={12} c={C.mut} w={2} /><Icon n={n.ic} s={18} c={i === 0 ? C.orange : C.blue} />{n.name}
                      </div>
                    );
                  })}
                </div>
                {/* list */}
                <div style={{position: 'absolute', left: 240, top: 56, right: 0, bottom: 34}}>
                  <div style={{height: 48, borderBottom: `1px solid ${C.line}`, display: 'flex', alignItems: 'center', gap: 8, padding: '0 22px'}}>
                    {crumbs.map((c, i) => (
                      <React.Fragment key={c}>
                        {i > 0 && <Icon n="chev.right" s={13} c={C.faint} w={2} />}
                        <div style={{display: 'flex', alignItems: 'center', gap: 6, height: 28, padding: '0 11px', borderRadius: 14, fontSize: 14, fontWeight: 600,
                          background: i === 0 ? C.orangeT : i === crumbs.length - 1 ? C.ink : '#EEF0F3', color: i === 0 ? C.orange : i === crumbs.length - 1 ? '#fff' : C.ink,
                          opacity: i === crumbs.length - 1 && i > 0 ? swap : 1, transform: `translateY(${i === crumbs.length - 1 && i > 0 ? (1 - swap) * 8 : 0}px)`}}>
                          {i === 0 && <Icon n="film" s={15} c={C.orange} />}{c}
                        </div>
                      </React.Fragment>
                    ))}
                  </div>
                  <div style={{display: 'flex', height: 32, alignItems: 'center', padding: '0 24px', fontSize: 12.5, fontWeight: 600, color: C.mut, borderBottom: `1px solid ${C.line}`}}>
                    <div style={{flex: 1, paddingLeft: 30}}>{L.cols[0]}</div><div style={{width: 140, textAlign: 'right'}}>{L.cols[1]}</div><div style={{width: 120, paddingLeft: 36}}>{L.cols[2]}</div>
                  </div>
                  {/* detection card that folds into the status bar */}
                  {scan > 0 && toBanner < 1 && (
                    <div style={{position: 'absolute', left: 24, right: 24, top: 104, padding: '18px 20px', borderRadius: 14, border: `1px solid ${C.line}`, background: '#fff',
                      boxShadow: '0 16px 30px -22px rgb(15 23 42/.4)', opacity: 1 - toBanner, transform: `translateY(${toBanner * 420}px) scale(${1 - toBanner * 0.5})`}}>
                      <div style={{position: 'relative', height: 46, borderRadius: 8, overflow: 'hidden', background: 'repeating-linear-gradient(90deg,#D4D8DE 0 3px,#E4E7EB 3px 7px)'}}>
                        <div style={{position: 'absolute', left: 14, top: 14, fontFamily: MONO, fontSize: 14, color: C.mut}}>{L.mp4}</div>
                        <div style={{position: 'absolute', right: 0, top: 0, bottom: 0, width: `${32 * found}%`, background: '#FDE3D6', borderLeft: found ? `2px solid ${C.acc}` : 'none'}}>
                          <div style={{position: 'absolute', left: 14, top: 14, fontFamily: MONO, fontSize: 14, fontWeight: 700, color: C.acc, whiteSpace: 'nowrap', opacity: found}}>{L.zip}</div>
                        </div>
                        <div style={{position: 'absolute', top: 0, bottom: 0, right: `${scan * 100}%`, width: 4, background: C.acc, boxShadow: `0 0 18px ${C.acc}`, opacity: 1 - found}} />
                      </div>
                      <div style={{display: 'flex', justifyContent: 'space-between', marginTop: 8, fontFamily: MONO, fontSize: 12.5, color: C.faint}}>
                        <span>0x0</span><span style={{color: C.acc, opacity: found}}>{L.tail}</span><span>2.46 GB</span>
                      </div>
                    </div>
                  )}
                  {/* rows */}
                  {(lvl > 0 || f >= 140) && rows[lvl].map((r, i) => {
                    const a = Math.max(0, Math.min(1, swap * 1.4 - i * 0.12));
                    const sel = hovered(i);
                    return (
                      <div key={lvl + r.name} style={{position: 'absolute', left: 14, right: 14, top: ROW0 - 56 + i * RH, height: RH - 4, borderRadius: 9, display: 'flex', alignItems: 'center',
                        padding: '0 10px', fontSize: 15, background: sel ? C.blue : 'transparent', color: sel ? '#fff' : C.ink, opacity: a, transform: `translateY(${(1 - a) * 10}px)`}}>
                        <Icon n={r.ic} s={19} c={sel ? '#fff' : r.ic === 'folder' || r.ic === 'box' ? C.blue : '#7A8594'} />
                        <div style={{flex: 1, paddingLeft: 12, fontWeight: sel ? 600 : 400}}>{r.name}</div>
                        <div style={{width: 140, textAlign: 'right', color: sel ? '#fff' : C.ink}}>{r.size}</div>
                        <div style={{width: 120, paddingLeft: 36, color: sel ? '#DCE7FB' : C.mut}}>{r.kind}</div>
                      </div>
                    );
                  })}
                  {/* extract menu */}
                  {menu > 0 && (
                    <div style={{position: 'absolute', left: 638, top: 6, width: 300, padding: 6, borderRadius: 12, background: '#fff', border: `1px solid ${C.line}`,
                      boxShadow: '0 22px 40px -16px rgb(15 23 42/.35)', opacity: menu, transform: `translateY(${(1 - menu) * -8}px)`, zIndex: 5}}>
                      {L.menu.map((m, i) => {
                        const hi = i === 2 && f >= 322;
                        return <div key={m} style={{display: 'flex', alignItems: 'center', gap: 10, height: 40, padding: '0 12px', borderRadius: 8, fontSize: 14.5,
                          background: hi ? C.blue : 'transparent', color: hi ? '#fff' : C.ink, fontWeight: i === 2 ? 600 : 400}}>
                          <Icon n={['sparkle', 'folder', 'layers'][i]} s={17} c={hi ? '#fff' : C.mut} />{m}</div>;
                      })}
                    </div>
                  )}
                  {/* progress HUD */}
                  {hud > 0 && (
                    <div style={{position: 'absolute', left: 180, right: 180, bottom: 60, padding: '20px 24px', borderRadius: 16, background: 'rgb(31 35 40/.94)', color: '#fff',
                      opacity: hud, transform: `translateY(${(1 - hud) * 16}px)`, boxShadow: '0 30px 50px -20px rgb(0 0 0/.5)'}}>
                      <div style={{display: 'flex', justifyContent: 'space-between', fontSize: 15, fontWeight: 600}}>
                        <span>{L.hud}</span><span style={{fontFamily: MONO, opacity: 0.8}}>{L.layer(Math.min(3, 1 + Math.floor(prog * 3)))}</span>
                      </div>
                      <div style={{display: 'flex', gap: 8, margin: '14px 0 12px'}}>
                        {['Demo_Pack.mp4', 'payload.zip', 'inner.7z'].map((n, i) => {
                          const on = prog * 3 > i;
                          return <div key={n} style={{flex: 1, height: 30, borderRadius: 8, display: 'grid', placeItems: 'center', fontSize: 13, fontFamily: MONO,
                            background: on ? C.acc : 'rgb(255 255 255/.1)', opacity: on ? 1 : 0.6}}>{n}</div>;
                        })}
                      </div>
                      <div style={{height: 5, borderRadius: 3, background: 'rgb(255 255 255/.15)'}}><div style={{height: '100%', width: `${prog * 100}%`, borderRadius: 3, background: '#fff'}} /></div>
                    </div>
                  )}
                </div>
                {/* status bar */}
                <div style={{position: 'absolute', inset: 'auto 0 0', height: 34, background: '#F7F8FA', borderTop: `1px solid ${C.line}`, display: 'flex', alignItems: 'center', gap: 8, padding: '0 16px', fontSize: 13}}>
                  {toBanner > 0 && <><Icon n="sparkle" s={16} c={C.orange} fill="#FDBA74" /><span style={{color: '#9A3412', fontWeight: 500, opacity: toBanner}}>{L.banner}</span></>}
                </div>
              </div>
            )}

            {/* result: the extracted folder */}
            {fin > 0 && (
              <div style={{position: 'absolute', left: 760, top: 215, width: 700, borderRadius: 18, background: '#fff', border: '1px solid #D5DAE1', overflow: 'hidden',
                boxShadow: '0 50px 90px -40px rgb(15 23 42/.5)', opacity: fin, transform: `translateX(${(1 - fin) * 160}px)`}}>
                <div style={{height: 58, display: 'flex', alignItems: 'center', gap: 12, padding: '0 22px', background: '#F7F8FA', borderBottom: `1px solid ${C.line}`, fontWeight: 650, fontSize: 18}}>
                  <Icon n="folder" s={24} c={C.blue} fill={C.blueT} />{L.folder}
                </div>
                {[['folder', 'photos', L.count(412)], ['photo', 'IMG_0412.CR3', '28.4 MB'], ['doc', L.pdf, '1.2 MB'], ['doc', 'ep01.ass', '86 KB']].map(([ic, n, sz], i) => {
                  const a = k(f, 440 + i * 8, 460 + i * 8);
                  return <div key={n} style={{display: 'flex', alignItems: 'center', gap: 14, height: 54, padding: '0 24px', fontSize: 17.5, borderBottom: `1px solid ${C.line}`, opacity: a, transform: `translateX(${(1 - a) * 20}px)`}}>
                    <Icon n={ic} s={22} c={ic === 'folder' ? C.blue : '#7A8594'} /><span style={{flex: 1}}>{n}</span><span style={{color: C.mut}}>{sz}</span></div>;
                })}
                <div style={{display: 'flex', alignItems: 'center', gap: 14, padding: '20px 24px', opacity: k(f, 480, 500), transform: `scale(${mix(0.94, 1, k(f, 480, 500))})`, transformOrigin: '0 50%'}}>
                  <div style={{width: 42, height: 42, borderRadius: 21, background: C.green, display: 'grid', placeItems: 'center'}}><Icon n="check" s={18} c="#fff" w={2.4} /></div>
                  <div><div style={{fontWeight: 650, fontSize: 19}}>{L.done}</div><div style={{fontSize: 15.5, color: C.mut, marginTop: 3}}>{L.clean}</div></div>
                </div>
              </div>
            )}

            {!flat && f < 400 && <div style={{opacity: 1 - k(f, 380, 400)}}><Cursor x={cur.x} y={cur.y} press={cur.press} /></div>}
          </div>
        </AbsoluteFill>
      </AbsoluteFill>
    </AbsoluteFill>
  );
};
