import strings from './i18n.js';

const $ = (id) => document.getElementById(id);
const talk = $('talk'), text = $('text'), status = $('status'), install = $('install');
const Recognition = window.SpeechRecognition || window.webkitSpeechRecognition;
// Phones give the microphone to one listener at a time, so there the globe cannot measure it.
const sharedMic = !/Android|iPhone|iPad|iPod/i.test(navigator.userAgent);
const root = document.documentElement;
const t = (key) => strings[root.lang][key];
const idle = () => t(sharedMic ? 'idle' : 'idleTouch');
// What the status line says, kept as a key so that it can change language.
let statusKey = null;
const say = (key) => { statusKey = key; status.textContent = key === 'idle' ? idle() : t(key); };

$('how').addEventListener('click', () => install.showModal());

let film = null;
$('watch').addEventListener('click', async () => {
  endShow();
  stop();
  const [{ createDemo }, { createGlobe }] = await Promise.all([import('./demo.js'), import('./globe.js')]);
  film ??= createDemo($('film'), createGlobe);
  film.open(root.lang);
});

// ---- theme and language -------------------------------------------------

function save(name, value) {
  try { localStorage.setItem(name, value); } catch {}
}

function showTheme(theme) {
  root.dataset.theme = theme;
  for (const button of document.querySelectorAll('.daynight')) button.setAttribute('aria-pressed', String(theme === 'dark'));
}
showTheme(root.dataset.theme);
for (const button of document.querySelectorAll('.daynight')) {
  button.addEventListener('click', () => {
    showTheme(root.dataset.theme === 'dark' ? 'light' : 'dark');
    save('theme', root.dataset.theme);
  });
}

function showLanguage(language) {
  root.lang = language;
  document.title = t('title');
  for (const element of document.querySelectorAll('[data-i18n]')) element.innerHTML = t(element.dataset.i18n);
  text.placeholder = t('placeholder');
  $('language').setAttribute('aria-label', t('switchLanguage'));
  for (const button of document.querySelectorAll('.daynight')) button.setAttribute('aria-label', t('darkMode'));
  talk.setAttribute('aria-label', t('talk'));
  if (statusKey) say(statusKey);
}
$('language').addEventListener('click', () => {
  stop();
  showLanguage(root.lang === 'tr' ? 'en' : 'tr');
  save('lang', root.lang);
});

const keys = { fn: talk.querySelector('.fn'), m: talk.querySelector('.m') };
const hold = (key, down) => {
  const cap = keys[key];
  // During the show each press also sends out a ring, so two quick ones can be counted,
  // and the same key goes down in the headline, where a first visitor is looking.
  if (show.running && down && !cap.classList.contains('down')) {
    const ring = document.createElement('i');
    ring.className = 'ring';
    ring.addEventListener('animationend', () => ring.remove());
    cap.append(ring);
  }
  cap.classList.toggle('down', down);
  document.querySelectorAll('h1 kbd')[key === 'fn' ? 0 : 1]?.classList.toggle('down', down && show.running);
};
const holdBoth = (down) => { hold('fn', down); hold('m', down); };

// ---- one dictation ------------------------------------------------------

let session = null;
let lastShortPress = 0;

function start() {
  const s = { pressed: performance.now(), handsFree: false, stopped: false };
  session = s;
  talk.setAttribute('aria-pressed', 'true');
  say('listening');

  // What was there before and after the cursor stays; speech goes in between.
  s.before = text.value.slice(0, text.selectionStart);
  s.after = text.value.slice(text.selectionEnd);
  if (s.before && !/\s$/.test(s.before)) s.before += ' ';

  if (Recognition) {
    const r = new Recognition();
    s.recognition = r;
    r.lang = root.lang === 'tr' ? 'tr-TR' : 'en-US';
    r.continuous = true;
    r.interimResults = true;
    r.onresult = (event) => {
      const heard = Array.from(event.results, (result) => result[0].transcript).join('').trimStart();
      text.value = s.before + heard + s.after;
      const cursor = s.before.length + heard.length;
      text.setSelectionRange(cursor, cursor);
      text.scrollTop = text.scrollHeight;
      s.heardAt = performance.now();
    };
    r.onerror = (event) => {
      if (event.error === 'aborted') return;
      s.message = {
        'not-allowed': 'blocked',
        'no-speech': 'nothing',
        network: 'network',
        'language-not-supported': 'unsupportedLanguage',
      }[event.error] || 'failed';
    };
    r.onend = () => finish(s);
    r.start();
  } else {
    s.message = 'noSpeech';
    say(s.message);
  }
  if (sharedMic || !Recognition) listen(s);
}

function stop() {
  const s = session;
  if (!s || s.stopped) return;
  s.stopped = true;
  closeMic(s);
  if (s.recognition) s.recognition.stop();
  else finish(s);
}

function finish(s) {
  if (session !== s) return;
  closeMic(s);
  s.stopped = true;
  if (s.recognition) s.recognition.onresult = null;
  session = null;
  talk.setAttribute('aria-pressed', 'false');
  talk.setAttribute('aria-label', t('talk'));
  say(s.message || 'idle');
}

// ---- push to talk and hands-free ----------------------------------------

function press() {
  takeOver();
  holdBoth(true);
  // The browser may still be closing the last one; a double press must not wait for it.
  if (session?.stopped) {
    session.recognition?.abort();
    finish(session);
  }
  if (session?.handsFree) return stop();
  if (session) return;
  const double = performance.now() - lastShortPress < 500;
  start();
  if (double) {
    session.handsFree = true;
    talk.setAttribute('aria-label', t('stop'));
    say('handsFree');
  }
}

function release() {
  holdBoth(false);
  if (!session || session.handsFree) return;
  if (performance.now() - session.pressed < 300) lastShortPress = performance.now();
  stop();
}

talk.addEventListener('pointerdown', (e) => {
  if (e.button !== 0) return;
  talk.setPointerCapture(e.pointerId);
  press();
});
talk.addEventListener('pointerup', release);
talk.addEventListener('pointercancel', release);
talk.addEventListener('contextmenu', (e) => e.preventDefault());

const isTalkKey = (e) =>
  (e.code === 'KeyM' && document.activeElement !== text && !e.metaKey && !e.ctrlKey && !e.altKey)
  || ((e.code === 'Space' || e.code === 'Enter') && document.activeElement === talk);

addEventListener('keydown', (e) => {
  if (document.querySelector('dialog[open]') || !isTalkKey(e)) return;
  e.preventDefault();
  if (!e.repeat) press();
});
addEventListener('keyup', (e) => {
  if (!isTalkKey(e)) return;
  e.preventDefault();
  release();
});
function leave() {
  if (show.running) return;
  holdBoth(false);
  stop();
}
addEventListener('blur', leave);
document.addEventListener('visibilitychange', () => { if (document.hidden) leave(); });

// ---- showing how the keys work, now and then, until the visitor tries -----

const show = { running: false, speaking: false };
const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
const busy = () => session || document.hidden || document.querySelector('dialog[open]');
let tried = false;
let rest;

// Not for people who asked for less motion, nor once the visitor has tried it.
function showAfter(ms) {
  clearTimeout(rest);
  if (still || tried) return;
  rest = setTimeout(() => (busy() ? showAfter(8000) : playShow()), ms);
}

function endShow() {
  if (!show.running) return;
  show.running = show.speaking = false;
  holdBoth(false);
  root.classList.remove('showing');
  status.setAttribute('aria-live', 'polite');
  say('idle');
  showAfter(45000);
}

// The visitor's turn: the show stops and does not come back.
function takeOver() {
  tried = true;
  clearTimeout(rest);
  endShow();
}

// Once through: push to talk, then hands-free.
async function playShow() {
  // Each step waits, then tells whether this show is still on.
  const mine = (show.turn = (show.turn || 0) + 1);
  const after = (ms) => new Promise((done) => setTimeout(() => done(show.running && show.turn === mine), ms));
  const tap = async () => {
    hold('m', true);
    if (!(await after(220))) return false;
    hold('m', false);
    return after(220);
  };
  show.running = true;
  root.classList.add('showing');
  status.setAttribute('aria-live', 'off');

  say('showPush');
  if (!(await after(900))) return;
  hold('fn', true);
  if (!(await after(300))) return;
  hold('m', true);
  show.speaking = true;
  if (!(await after(2600))) return;
  holdBoth(false);
  show.speaking = false;
  if (!(await after(1400))) return;

  say('showHandsFree');
  if (!(await after(900))) return;
  hold('fn', true);
  if (!(await after(450)) || !(await tap()) || !(await tap())) return;
  hold('fn', false);
  show.speaking = true;
  say('showTalking');
  if (!(await after(2800))) return;
  say('showFinish');
  holdBoth(true);
  if (!(await after(300))) return;
  holdBoth(false);
  show.speaking = false;
  if (!(await after(1800))) return;
  endShow();
}

$('text').addEventListener('focus', takeOver);
// The first time, after the globe has formed.
showAfter(4200);

showLanguage(root.lang);
say('idle');

// ---- the voice the globe shows ------------------------------------------

async function listen(s) {
  try {
    const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
    if (session !== s || s.stopped) return stream.getTracks().forEach((t) => t.stop());
    const context = new AudioContext();
    const analyser = context.createAnalyser();
    analyser.fftSize = 2048;
    analyser.smoothingTimeConstant = 0;
    context.createMediaStreamSource(stream).connect(analyser);
    s.mic = { stream, context, analyser, bins: new Float32Array(analyser.frequencyBinCount) };
  } catch {
    if (!Recognition) s.message = 'blocked';
  }
}

function closeMic(s) {
  if (!s.mic) return;
  s.mic.stream.getTracks().forEach((t) => t.stop());
  s.mic.context.close();
  s.mic = null;
}

// Seven bands from 80 to 7000 Hz, as in the app (VoiceBands.swift).
const TILT = [5, 0, 0, 6, 13, 17, 18];
const quiet = new Array(7).fill(0);
const pretend = (now) => quiet.map((_, i) => Math.max(0, 0.45 + 0.45 * Math.sin(now / 90 + i * 2.1)));
function strengths(now) {
  if (show.speaking) return pretend(now);
  if (!session || session.stopped) return quiet;
  const { mic } = session;
  // No level to measure: move while words are arriving.
  if (!mic) return now - session.heardAt < 700 ? pretend(now) : quiet;
  mic.analyser.getFloatFrequencyData(mic.bins);
  const hz = mic.context.sampleRate / mic.analyser.fftSize;
  const levels = TILT.map((tilt, band) => {
    const from = Math.round((80 * 87.5 ** (band / 7)) / hz), to = Math.round((80 * 87.5 ** ((band + 1) / 7)) / hz);
    let power = 0;
    for (let i = from; i < to; i++) power += 10 ** (mic.bins[i] / 10);
    return 10 * Math.log10(Math.max(power, 1e-12)) + tilt;
  });
  const strongest = Math.max(...levels);
  const unit = (v) => Math.min(1, Math.max(0, v));
  const room = unit((strongest + 58) / 10);
  const loudness = room * (0.52 + 0.48 * unit((strongest + 48) / 25));
  return levels.map((level) => loudness * unit(1 - (strongest - level) / 16));
}

// ---- drawing ------------------------------------------------------------

function fallback() {
  const image = new Image();
  image.src = 'https://raw.githubusercontent.com/basekin/GlobeDictate/main/assets/listening-light.gif';
  image.alt = 'The dotted globe swells in red where the voice is loud';
  image.style.cssText = 'position:absolute;inset:0;margin:auto;max-width:100%;max-height:100%';
  $('globe').replaceWith(image);
}

// Loaded on its own, so the demo works even if Three.js does not arrive.
try {
  const { createGlobe } = await import('./globe.js');
  const globe = await createGlobe($('globe'));
  let last = performance.now();
  const draw = (now) => {
    globe.frame(Math.min((now - last) / 1000, 0.1), strengths(now));
    last = now;
    requestAnimationFrame(draw);
  };
  requestAnimationFrame(draw);
} catch (error) {
  console.error(error);
  fallback();
}
