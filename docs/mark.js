// The mark from the app icon, set out like a fruit for the corner of the drawn menu
// bar: the big ball with a bite on its right, the small red one on top as the leaf.
import * as THREE from 'three';

const deg = THREE.MathUtils.degToRad;

const body = new THREE.Shape()
  .absarc(0, 0, 220, deg(-37.4), deg(41.5), true) // all the way round
  .absarc(275, 10, 175, deg(129.1), deg(235.1), false); // the bite

/** Returns paint(), which redraws the mark in the canvas's current text colour. */
export function createMark(canvas) {
  const renderer = new THREE.WebGLRenderer({ canvas, alpha: true, antialias: true });
  const scene = new THREE.Scene();
  const ink = new THREE.MeshBasicMaterial();
  const dot = new THREE.Mesh(new THREE.CircleGeometry(70, 48), new THREE.MeshBasicMaterial({ color: '#e4483a' }));
  dot.position.set(55, 315, 1);
  scene.add(new THREE.Mesh(new THREE.ShapeGeometry(body, 48), ink), dot);
  const camera = new THREE.OrthographicCamera(-315, 315, 397, -233, -10, 10);
  return () => {
    ink.color.setStyle(getComputedStyle(canvas).color);
    renderer.render(scene, camera);
  };
}
