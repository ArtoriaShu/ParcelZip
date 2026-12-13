// The promo's shared space: where the app window stands in each act, the photo box on the desk, and the camera
// states where one shot hands over to the next (each shot ends exactly where the next begins).
import React, {useMemo} from 'react';
import * as THREE from 'three';
import {V3, Shot3, useDataTex, usePhotoTex} from './kit';
import {Walls} from './props';
import {uiW, winPlace} from './world';

// Act 1–3: the window behind the desk (badge, the 电影.mp4 row, the password dialog).
export const WIN_A = winPlace(-8, 10.65, -2.5);
// Act 4–6: the window that receives the cards — its filmstrip tiles sit exactly on the card row.
export const STRIDE = 0.56, TILE = 0.5, ROW_Y = 3.25, ROW_Z = 0.2;
const TILE0 = {u: 1088 + 35, v: 879 + 35};
export const WIN_B = winPlace(-(TILE0.u + 4 * 56) * 0.01, ROW_Y + TILE0.v * 0.01, ROW_Z - 0.02);

// The photo box: the photo from the first shot, standing on the desk until it is opened.
export const B1 = {w: 3.6, h: 1.0, d: 2.7};
export const useBoxMats = () => {
  const photo = usePhotoTex(), data = useDataTex(false);
  return useMemo(() => ({
    paper: new THREE.MeshStandardMaterial({map: data, roughness: 0.85}),
    lid: [new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({map: photo, roughness: 0.55}),
      new THREE.MeshStandardMaterial({map: photo, roughness: 0.6}), new THREE.MeshStandardMaterial({color: '#F4F4F2'}), new THREE.MeshStandardMaterial({color: '#F4F4F2'})],
  }), [photo, data]);
};
/** Paper walls with the photo as the lid; `open` swings the lid back, `back` lays it down behind. */
export const PhotoBox: React.FC<{open?: number; back?: number; showLid?: boolean}> = ({open = 0, back = 0, showLid = true}) => {
  const m = useBoxMats();
  return (
    <>
      <Walls {...B1} mat={m.paper} />
      {showLid && (
        <group position={[0, B1.h, -B1.d / 2]} rotation={[-open * 1.95 - back * 1.05, 0, 0]}>
          <mesh position={[0, 0.03, B1.d / 2]} scale={[B1.w, 0.06, B1.d]} material={m.lid} castShadow><boxGeometry /></mesh>
        </group>
      )}
    </>
  );
};

// Camera hand-overs.
const cWin = (u: number, v: number, d: number, up = 0.12, side = 0): [V3, V3] => {
  const t = uiW(WIN_A, u, v);
  return [[t[0] + side, t[1] + d * up, t[2] + d], t];
};
/** Act 1 ends on the whole window, the photo box in front of it. */
export const CAM_WIDE_A: [V3, V3] = cWin(800, 470, 21.5, 0.07, 0.5);
/** The 电影.mp4 row and the preview pane, close enough to read. */
export const CAM_LIST_A: [V3, V3] = cWin(878, 340, 14, 0.06, 0.3);
/** The 7z on the desk, three-quarter view (end of the x-ray). */
export const VIDEO_AT: V3 = [4.2, 0, 0.9];
export const CAM_7Z: [V3, V3] = [[VIDEO_AT[0] - 2.5, 2.15, VIDEO_AT[2] + 5.8], [VIDEO_AT[0], 0.95, VIDEO_AT[2] + 0.02]];
/** The desk with the closed photo box: where the unboxing starts. */
export const CAM_DESK: [V3, V3] = [[0, 6.3, 9.3], [0, 1.15, 0]];
export const key = (f: number, c: [V3, V3], fov = 30): Shot3 => [f, c[0], c[1], fov];
/** Shot 3 ends on the inner list (电影.mp4, 第 2 层), close enough to read. */
export const LIST_A = uiW(WIN_A, 470, 280);   // high enough that the path bar is in view
export const CAM_LIST_END: [V3, V3] = [[LIST_A[0] + 0.4, LIST_A[1] + 0.82, LIST_A[2] + 9.7], LIST_A];
/** Where the photo box floats, in front of the list, when shot 3 hands it to shot 4. Shot 4 draws the box at the
 *  origin, so its camera starts at shot 3's last camera shifted by this: the same picture on both sides of the cut. */
export const BOX_FLOAT: V3 = [LIST_A[0] + 0.3, LIST_A[1] - 1.3, LIST_A[2] + 1.6];
const sub = (a: V3, b: V3): V3 => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
export const CAM_BOX_START: [V3, V3] = [sub(CAM_LIST_END[0], BOX_FLOAT), sub(CAM_LIST_END[1], BOX_FLOAT)];
