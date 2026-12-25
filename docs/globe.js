// The app's dotted globe, ported from Sources/GlobeDictate/GlobeShaders.swift and
// Sources/GlobeDictateCore/Globe to Three.js.
import * as THREE from 'three';

const COUNT = 10000, OCEAN = 0.3, BANDS = 7;
const FALL_START = 0.95, FALL = 0.8, SETTLE = 1.85, FORMED = FALL + SETTLE;
const ORBIT = 5, IMPACT = 11, SPIN = 1.5, END = FALL_START + FORMED + 0.95;
const REGIONS = [[-0.12, -0.8], [0.52, -0.52], [-0.55, -0.32], [0.1, -0.02], [0.7, 0.22], [-0.45, 0.4], [0.2, 0.76]]
  .map(([x, y]) => new THREE.Vector3(x, y, Math.sqrt(1 - x * x - y * y)));

const clamp = (v) => Math.min(1, Math.max(0, v));
const smooth = (a, b, v) => { const x = clamp((v - a) / (b - a)); return x * x * (3 - 2 * x); };
const mix = (a, b, t) => a + (b - a) * t;

function seeded(seed) {
  return () => {
    let t = (seed = (seed + 0x6d2b79f5) | 0);
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

async function landMask(url) {
  const image = new Image();
  image.src = url;
  await image.decode();
  const canvas = Object.assign(document.createElement('canvas'), { width: image.width, height: image.height });
  const context = canvas.getContext('2d', { willReadFrequently: true });
  context.drawImage(image, 0, 0);
  const { data, width, height } = context.getImageData(0, 0, canvas.width, canvas.height);
  return (latitude, longitude) => {
    const column = Math.floor((((longitude + 180) / 360) % 1) * width);
    const row = Math.min(height - 1, Math.floor(((90 - latitude) / 180) * height));
    return data[(row * width + Math.min(column, width - 1)) * 4] >= 128;
  };
}

// Jittered Fibonacci lattice, only the sites of one kind (land or sea).
function sample(count, land, isLand, random) {
  const golden = Math.PI * (3 - Math.sqrt(5));
  for (let size = count * 2; ; size = Math.ceil(size * 1.5)) {
    const found = [], phase = random() * 2 * Math.PI, jitter = 0.6 * Math.sqrt((4 * Math.PI) / size);
    for (let i = 0; i < size; i++) {
      const y = 1 - (2 * i + 1) / size, ring = Math.sqrt(1 - y * y), lon = phase + golden * i;
      const site = new THREE.Vector3(ring * Math.sin(lon), y, ring * Math.cos(lon));
      const east = new THREE.Vector3(Math.cos(lon), 0, -Math.sin(lon));
      const north = new THREE.Vector3().crossVectors(site, east);
      const distance = jitter * Math.sqrt(random()), angle = random() * 2 * Math.PI;
      const p = site.addScaledVector(east, distance * Math.cos(angle))
        .addScaledVector(north, distance * Math.sin(angle)).normalize();
      const lat = (Math.asin(clamp(Math.abs(p.y)) * Math.sign(p.y)) * 180) / Math.PI;
      if (isLand(lat, (Math.atan2(p.x, p.z) * 180) / Math.PI) === land) found.push([p.x, p.y, p.z, land ? 1 : 0]);
    }
    if (found.length >= count) {
      for (let i = found.length - 1; i > 0; i--) {
        const j = Math.floor(random() * (i + 1));
        [found[i], found[j]] = [found[j], found[i]];
      }
      return found.slice(0, count);
    }
  }
}

function geometry(isLand) {
  const random = seeded(7);
  const points = [
    ...sample(Math.round(COUNT * (1 - OCEAN)), true, isLand, random),
    ...sample(Math.round(COUNT * OCEAN), false, isLand, random),
  ];
  const base = new Float32Array(COUNT * 4), dust = new Float32Array(COUNT * 4);
  const flight = new Float32Array(COUNT * 4), look = new Float32Array(COUNT * 4);
  points.forEach((point, i) => {
    const next = seeded(i + 1);
    const height = next() * 2 - 1, angle = next() * 2 * Math.PI, ring = Math.sqrt(1 - height * height);
    const distance = next() ** 0.85, share = next();
    const lag = share < 0.42 ? 0.38 * (share / 0.42) ** 1.8 : 0;
    const loose = next(), kick = next();
    const landing = 0.6 + 0.4 * (0.55 * kick + 0.45 * next());
    const size = (kick * 97) % 1;
    base.set(point, i * 4);
    dust.set([distance * ring * Math.sin(angle), distance * height, distance * ring * Math.cos(angle), i & 1 ? -1 : 1], i * 4);
    flight.set([lag, loose, kick, landing], i * 4);
    look.set([0.5 + 1.1 * size * Math.sqrt(size), (kick * 389) % 1, kick, 0], i * 4);
  });
  const result = new THREE.BufferGeometry();
  result.setAttribute('position', new THREE.BufferAttribute(new Float32Array(COUNT * 3), 3));
  Object.entries({ base, dust, flight, look }).forEach(([name, data]) =>
    result.setAttribute(name, new THREE.BufferAttribute(data, 4)));
  return result;
}

const common = `
uniform mat3 rotation;
uniform vec4 look_, startup, view, motion;
uniform vec4 regions[${BANDS}];
const float eye = 4.0;
float sat(float x) { return clamp(x, 0.0, 1.0); }
float reaction(vec3 direction) {
  float calm = 1.0;
  for (int band = 0; band < ${BANDS}; band++) {
    vec3 away = direction - regions[band].xyz;
    float strength = regions[band].w;
    float reach = 0.26 + 0.14 * strength;
    calm *= 1.0 - strength * exp(-dot(away, away) / (reach * reach));
  }
  return 1.0 - calm;
}
vec2 project(vec3 p) { return p.xy * (eye / (eye - p.z)) * view.x; }
`;

const dotVertex = `${common}
attribute vec4 base, dust, flight, look;
uniform float layer;
uniform bool isHalo;
varying float vRadius, vSoftness, vExtent;
varying vec4 vColour;

vec3 turnY(vec3 p, float a) { float s = sin(a), c = cos(a); return vec3(p.x * c + p.z * s, p.y, p.z * c - p.x * s); }
float ballDistance(float fall) { float p = sat(fall / 1.25), left = 1.0 - p * p; return 0.98 * left * left; }
float angleTurned(float fall) {
  if (fall <= 0.0) return ${ORBIT}.0 * fall;
  float falling = min(fall / ${FALL}, 1.0);
  float turned = ${ORBIT}.0 * min(fall, ${FALL}) + ${IMPACT - ORBIT}.0 * ${FALL} * falling * falling * falling / 3.0;
  float after = max(0.0, fall - ${FALL});
  float left = 1.0 - min(after / ${SETTLE}, 1.0);
  return turned + ${SPIN} * after + ${IMPACT - SPIN} * ${SETTLE} * (1.0 - left * left * left) / 3.0;
}
vec3 dustPosition() {
  float lag = flight.x, loose = startup.x, orbit = startup.y, fall = startup.w;
  float then = fall - lag, trail = lag / 0.38;
  float behind = angleTurned(then) - angleTurned(fall) - loose * (0.3 + 2.8 * flight.y);
  vec3 centre = vec3(dust.w * ballDistance(then) * (1.0 + 0.12 * trail), 0.0, 0.0);
  float width = 0.42 * (1.0 - 0.6 * trail) * (1.0 + 0.5 * loose);
  return turnY(centre, orbit + behind) + width * turnY(dust.xyz, (lag > 0.0 ? 1.0 : 2.0) * orbit);
}
float landedShare() { return smoothstep(0.25, 1.0, sat((startup.w - ${FALL}) / (${SETTLE} * flight.w))); }
vec3 startupPosition() {
  float f = sat((startup.w - ${FALL}) / (${SETTLE} * flight.w));
  float landed = landedShare(), turn = startup.z;
  if (f >= 1.0) return turnY(base.xyz, turn);
  float height = 17.54 * f * sqrt(f) * (1.0 - f) * (1.0 - f) * (1.0 - f);
  vec3 place = turnY(base.xyz, turn - startup.y);
  float spray = max(0.0, flight.y * 4.0 - 3.0);
  float reach = 1.36 * height * (1.0 - spray) * (0.3 + 0.7 * flight.z) * place.x / sqrt(abs(place.x) + 0.1);
  vec3 thrown = landed * place + vec3(reach, 0.0, 0.0) + (0.36 + 1.1 * spray) * height * dust.xyz;
  return (1.0 - landed) * (1.0 - 0.5 * height) * dustPosition()
    + turnY(thrown, startup.y - 4.2 * f * abs(reach));
}
vec3 heatColour(float heat) {
  vec3 colour = mix(vec3(0.035, 0.035, 0.045), vec3(0.36, 0.045, 0.04), smoothstep(0.03, 0.34, heat));
  return mix(colour, vec3(0.894, 0.282, 0.227), smoothstep(0.26, 0.82, heat));
}

void main() {
  vec3 place = startupPosition();
  float landed = smoothstep(0.7, 1.0, landedShare());
  vec3 normal = rotation * turnY(base.xyz, startup.z);
  float heat = reaction(normal);
  place *= 1.0 + 0.24 * landed * heat * (0.75 + 0.5 * look.z);
  vec3 at = rotation * place;
  vec3 toEye = normalize(vec3(0.0, 0.0, eye) - at);
  float facing = mix(at.z, dot(normal, toEye), landed);
  float own = facing > 0.0 ? 1.0 : 0.0;
  float front = smoothstep(-0.16, 0.1, facing);
  float isSea = 1.0 - base.w;

  float radius = 0.0098 * look.x * mix(0.68, 1.0, front) * (1.0 + front * 0.95 * heat);
  float swell = sat(heat * 2.2);
  radius *= mix(1.0, 0.5 + 0.5 * swell, isSea);
  radius = mix(look_.w * (0.0056 + 0.0036 * look.x), radius, landed);
  radius *= view.x * view.y * (eye / (eye - at.z));

  vec3 colour = mix(vec3(0.26), heatColour(heat * (0.84 + 0.26 * look.z)), front);
  float alpha = mix(0.5, 1.0, front) * mix(1.0, 0.25 + 0.75 * swell, isSea);
  colour = mix(vec3(0.985, 0.985, 1.0) * mix(0.6, 1.0, look.y), colour, landed);
  alpha = mix(0.75 * view.w, alpha, landed);
  if (isHalo) {
    radius += 0.75 * view.z;
    colour = mix(vec3(0.42), vec3(0.965, 0.965, 0.975), landed);
    alpha *= mix(0.3, 0.55 * front, landed);
  }
  float drawn = max(radius, 0.6);
  alpha *= sat((radius * radius) / (drawn * drawn));

  vec2 p = project(at);
  gl_Position = own == layer ? vec4(p.x, p.y * motion.w, 0.0, 1.0) : vec4(4.0, 4.0, 0.0, 1.0);
  vSoftness = isHalo ? 0.75 * view.z : 0.5;
  vRadius = drawn;
  vExtent = 2.0 * (drawn + 1.0);
  gl_PointSize = vExtent;
  vColour = vec4(colour, 1.0) * alpha;
}`;

const dotFragment = `
varying float vRadius, vSoftness, vExtent;
varying vec4 vColour;
void main() {
  float distance = length(gl_PointCoord - 0.5) * vExtent;
  gl_FragColor = vColour * (1.0 - smoothstep(vRadius - vSoftness, vRadius + 0.5, distance));
}`;

const bodyVertex = `
varying vec2 vAt;
uniform vec4 motion;
void main() {
  vAt = vec2(position.x, position.y / motion.w);
  gl_Position = vec4(position.xy, 0.0, 1.0);
}`;

const bodyFragment = `${common}
varying vec2 vAt;
void main() {
  float limb = eye / sqrt(eye * eye - 1.0) * view.x;
  vec2 away = vAt / limb;
  if (length(away) > 1.6) discard;
  float outline = 1.0;
  vec2 rim = away / max(length(away), 0.001);
  for (int i = 0; i <= 4; i++) {
    float up = 0.15 * float(i);
    float risen = 1.0 + 0.24 * reaction(vec3(rim * cos(up), sin(up)));
    float seen = cos(up) * risen * eye / (eye - sin(up) * risen);
    outline = max(outline, seen * sqrt(eye * eye - 1.0) / eye);
  }
  float inside = 1.0 - smoothstep(outline - 0.14, outline + 0.1, length(away));
  gl_FragColor = vec4(0.985, 0.985, 0.995, 1.0) * look_.x * inside;
}`;

function angleTurned(fall) {
  if (fall <= 0) return ORBIT * fall;
  const falling = Math.min(fall / FALL, 1);
  const left = 1 - Math.min(Math.max(0, fall - FALL) / SETTLE, 1);
  return ORBIT * Math.min(fall, FALL) + ((IMPACT - ORBIT) * FALL * falling ** 3) / 3
    + SPIN * Math.max(0, fall - FALL) + ((IMPACT - SPIN) * SETTLE * (1 - left ** 3)) / 3;
}

/** Returns { frame(dt, bandStrengths) }, or throws where WebGL is not available. */
export async function createGlobe(canvas, { instant = false } = {}) {
  const renderer = new THREE.WebGLRenderer({ canvas, alpha: true, antialias: true, premultipliedAlpha: true });
  const dots = geometry(await landMask('land_mask.png'));
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches;

  const uniforms = {
    rotation: { value: new THREE.Matrix3() },
    look_: { value: new THREE.Vector4() },
    startup: { value: new THREE.Vector4() },
    view: { value: new THREE.Vector4() },
    motion: { value: new THREE.Vector4() },
    regions: { value: REGIONS.map((d) => new THREE.Vector4(d.x, d.y, d.z, 0)) },
  };
  const material = (vertexShader, fragmentShader, extra = {}) => new THREE.ShaderMaterial({
    uniforms: { ...uniforms, ...extra }, vertexShader, fragmentShader,
    transparent: true, depthTest: false, depthWrite: false,
    blending: THREE.CustomBlending, blendSrc: THREE.OneFactor, blendDst: THREE.OneMinusSrcAlphaFactor,
  });
  const scene = new THREE.Scene();
  const add = (object) => {
    object.frustumCulled = false;
    object.renderOrder = scene.children.length;
    scene.add(object);
  };
  add(new THREE.Mesh(new THREE.PlaneGeometry(2, 2), material(bodyVertex, bodyFragment)));
  for (const layer of [0, 1]) {
    for (const isHalo of [true, false]) {
      add(new THREE.Points(dots, material(dotVertex, dotFragment, { layer: { value: layer }, isHalo: { value: isHalo } })));
    }
  }
  const camera = new THREE.Camera();

  let time = still || instant ? END : 0;
  let rotationY = (-5 * Math.PI) / 180 - 0.45;
  let tiltExtra = 0;
  let drag = null;
  canvas.addEventListener('pointerdown', (e) => { drag = [e.clientX, e.clientY]; canvas.setPointerCapture(e.pointerId); });
  canvas.addEventListener('pointermove', (e) => {
    if (!drag) return;
    rotationY += (e.clientX - drag[0]) * 0.008;
    tiltExtra = Math.min(0.9, Math.max(-0.9, tiltExtra + (e.clientY - drag[1]) * 0.006));
    drag = [e.clientX, e.clientY];
  });
  for (const type of ['pointerup', 'pointercancel']) canvas.addEventListener(type, () => { drag = null; });

  const shown = new Array(BANDS).fill(0);
  return {
    frame(dt, strengths) {
      const width = canvas.clientWidth, height = canvas.clientHeight;
      if (!width || !height) return;
      const ratio = Math.min(devicePixelRatio, 2);
      if (canvas.width !== Math.floor(width * ratio) || canvas.height !== Math.floor(height * ratio)) {
        renderer.setPixelRatio(ratio);
        renderer.setSize(width, height, false);
      }
      time += dt;

      // StartupTimeline, without the model to wait for and the flight to the menu bar.
      const fall = Math.max(time - FALL_START, -1);
      const left = Math.max(0, END - time);
      const orbit = (ORBIT * Math.min(time, FALL_START) + angleTurned(Math.max(0, fall))) % (2 * Math.PI);
      const turn = left === 0 ? 0
        : angleTurned(Math.min(fall, FORMED)) - angleTurned(FORMED) - SPIN * Math.min(left, 0.95);
      const progress = (fall - FALL) / SETTLE;
      const formed = smooth(0.42, 1, progress);
      const tilt = mix(0.95, 0.35, smooth(0, 1, progress)) + tiltExtra;

      let loudness = 0;
      shown.forEach((value, i) => {
        const goal = strengths[i] || 0;
        shown[i] = value + (goal - value) * (1 - Math.exp(-dt / (goal > value ? 0.025 : 0.09)));
        uniforms.regions.value[i].w = shown[i];
        loudness = Math.max(loudness, shown[i]);
      });
      if (!drag && !still) rotationY += (0.15 + 0.6 * loudness) * dt;

      const sr = Math.sin(rotationY), cr = Math.cos(rotationY), st = Math.sin(tilt), ct = Math.cos(tilt);
      uniforms.rotation.value.set(cr, 0, sr, st * sr, ct, -st * cr, -ct * sr, st, ct * cr);
      const aspect = width / height;
      const half = (width * ratio) / 2;
      // Of half the width; limited by the height where the stage is wide.
      const radius = mix(0.53, 0.74, formed) * Math.min(1, 1 / aspect);
      const body = document.documentElement.dataset.theme === 'dark' ? 0.68 : 0.48;
      uniforms.look_.value.set(body * formed, 0, 1, 1);
      uniforms.startup.value.set(1 - smooth(0, 1, time / 0.8), orbit, turn, fall);
      uniforms.view.value.set(radius, half, ratio, smooth(0, 0.4, time));
      uniforms.motion.value.set(0, 0, 0, aspect);
      renderer.render(scene, camera);
    },
  };
}
