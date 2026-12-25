// The demo film: drawn "screen recordings" of dictating into six apps, one after another.
// Product names and colours only; no logos, and nothing is sent anywhere.

const words = {
  en: {
    note: 'An animated illustration, not a screen recording. Product names belong to their owners.',
    close: 'Close', pause: 'Pause', play: 'Play', message: 'Message', post: 'Post', happening: "What's happening?",
    reply: 'Reply', thinking: 'Thinking', online: 'online', newChat: 'New chat', notes: 'Notes', you: 'You', now: 'now',
  },
  tr: {
    note: 'Ekran kaydı değil, canlandırmadır. Ürün adları sahiplerine aittir.',
    close: 'Kapat', pause: 'Duraklat', play: 'Oynat', message: 'Mesaj', post: 'Gönder', happening: 'Neler oluyor?',
    reply: 'Yanıtla', thinking: 'Düşünüyor', online: 'çevrimiçi', newChat: 'Yeni sohbet', notes: 'Notlar', you: 'Sen', now: 'şimdi',
  },
};

const scenes = [
  {
    id: 'whatsapp', app: 'WhatsApp',
    en: { before: 'Are you still at home?', say: "I'm on my way, ten minutes. Do you want a coffee?", after: ['Yes please! A flat white ☕'] },
    tr: { before: 'Hâlâ evde misin?', say: 'Yoldayım, on dakikaya oradayım. Kahve ister misin?', after: ['Olur! Bir flat white ☕'] },
  },
  {
    id: 'x', app: 'X',
    en: { say: "Wrote this post with my voice, and the audio never left my Mac.", after: [] },
    tr: { say: "Bu gönderiyi sesimle yazdım, sesim Mac'imden hiç çıkmadı.", after: [] },
  },
  {
    id: 'cmux', app: 'cmux',
    en: { say: 'Add a test for the empty input case and run it.', after: ['⏺ Read(parser.py)', '⏺ Write(tests/test_parser.py)', '⏺ Bash(pytest -q)', '  ⎿  12 passed in 0.41s', 'Added the empty input test. All tests pass.'] },
    tr: { say: 'Boş girdi durumu için test ekle ve çalıştır.', after: ['⏺ Read(parser.py)', '⏺ Write(tests/test_parser.py)', '⏺ Bash(pytest -q)', '  ⎿  12 passed in 0.41s', 'Boş girdi testini ekledim. Tüm testler geçiyor.'] },
  },
  {
    id: 'claude', app: 'Claude',
    en: { say: 'Plan a relaxed two day trip to Yosemite.', after: ['Day one: Yosemite Valley loop, Bridalveil Fall, sunset at Tunnel View.', 'Day two: Glacier Point at sunrise, then a slow walk among the giant sequoias.'] },
    tr: { say: 'Yosemite için sakin, iki günlük bir gezi planla.', after: ['1. gün: Yosemite Vadisi turu, Bridalveil Şelalesi, Tunnel View’da gün batımı.', '2. gün: gün doğumunda Glacier Point, sonra dev sekoyaların arasında yürüyüş.'] },
  },
  {
    id: 'deepseek', app: 'DeepSeek Harness',
    en: { say: 'Find out why the nightly build got slow.', after: ['▸ Reading build logs', '▸ Comparing cache keys', 'The cache key includes a timestamp, so every run starts cold. Use the lockfile hash instead.'] },
    tr: { say: 'Gece derlemesi neden yavaşladı, bul.', after: ['▸ Derleme kayıtları okunuyor', '▸ Önbellek anahtarları karşılaştırılıyor', 'Önbellek anahtarında zaman damgası var, her çalışma sıfırdan başlıyor. Yerine lockfile özetini kullan.'] },
  },
  {
    id: 'notes', app: 'Notes',
    en: { say: 'Shopping: oat milk, lemons, coffee beans. And call Mum on Sunday.', after: [] },
    tr: { say: 'Alışveriş: yulaf sütü, limon, kahve çekirdeği. Pazar günü de annemi ara.', after: [] },
  },
];

const el = (tag, className = '', text = '') => {
  const node = document.createElement(tag);
  node.className = className;
  node.textContent = text;
  return node;
};

const box = (tag, className, ...children) => {
  const node = el(tag, className);
  node.append(...children);
  return node;
};

export function createDemo(dialog, createGlobe) {
  const find = (selector) => dialog.querySelector(selector);
  const screen = find('.screen'), holder = find('.window'), chips = find('.chips'), pauseButton = find('#demo-pause');
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
  let run = 0, paused = false, speaking = false, globe = null, language = 'en';
  const say = (key) => words[language][key] ?? key;

  // Drawn once per scene and theme; the menu bar's text colour changes with both.
  let paintMark = () => {};
  import('./mark.js')
    .then(({ createMark }) => { paintMark = createMark(find('.mark')); paintMark(); })
    .catch((error) => console.error(error));
  new MutationObserver(() => paintMark()).observe(document.documentElement, { attributeFilter: ['data-theme'] });

  scenes.forEach((scene, index) => {
    const chip = el('button', 'chip', scene.app);
    chip.type = 'button';
    chip.addEventListener('click', () => play(index));
    chips.append(chip);
  });
  find('#demo-close').addEventListener('click', () => dialog.close());
  // A click on the blurred page around the window closes it.
  let pressedOutside = false;
  const outside = (e) => {
    const r = dialog.getBoundingClientRect();
    return e.target === dialog && (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom);
  };
  dialog.addEventListener('pointerdown', (e) => { pressedOutside = outside(e); });
  dialog.addEventListener('click', (e) => { if (pressedOutside && outside(e)) dialog.close(); });
  dialog.addEventListener('close', () => { run++; speaking = false; });
  function showPaused(value) {
    paused = value;
    const label = say(paused ? 'play' : 'pause');
    pauseButton.classList.toggle('paused', paused);
    pauseButton.setAttribute('aria-label', label);
    pauseButton.title = label;
  }
  pauseButton.addEventListener('click', () => showPaused(!paused));

  // Waits for playing time; false once another scene has taken over.
  function wait(ms, mine) {
    return new Promise((done) => {
      let left = still ? 0 : ms, last = performance.now();
      const tick = () => {
        const now = performance.now();
        if (!paused) left -= now - last;
        last = now;
        if (mine !== run) done(false);
        else if (left <= 0) done(true);
        else setTimeout(tick, 30);
      };
      tick();
    });
  }

  function keys(down) {
    for (const key of dialog.querySelectorAll('.film-key')) key.classList.toggle('down', down);
  }

  function listening(on) {
    speaking = on;
    screen.classList.toggle('listening', on);
  }

  function build(scene) {
    const copy = scene[language];
    const L = (english, turkish) => (language === 'tr' ? turkish : english);
    const thread = el('div', 'thread');
    const input = el('span', 'typed');
    const field = el('div', 'field');
    field.append(input, el('span', 'caret'));
    const send = el('span', 'send', '↑');
    const window_ = box('div', `app app-${scene.id}`);
    const lights = () => box('div', 'lights', el('i'), el('i'), el('i'));
    const avatar = (name, tone) => {
      const node = el('span', 'avatar', name[0]);
      node.style.background = tone;
      return node;
    };
    const items = (cls, names, on = 0) => names.map((name, i) => el('div', i === on ? `${cls} on` : cls, name));

    if (scene.id === 'whatsapp') {
      const chats = [['Emma', copy.before, '#e8825f'], ['Olivia', L('See you Friday!', 'Cuma görüşürüz!'), '#8a6fd1'], ['Jake', L('📷 Photo', '📷 Fotoğraf'), '#3d9bd6'], ['Mom', L('Call me later ❤️', 'Sonra ara ❤️'), '#d0679a']];
      field.dataset.hint = say('message');
      window_.append(
        box('div', 'rail', lights(), ...items('glyph', ['💬', '📞', '◎', '⚙'])),
        box('div', 'list', el('h3', '', L('Chats', 'Sohbetler')), el('div', 'search', L('Search', 'Ara')),
          ...chats.map(([name, last, tone], i) => box('div', i ? 'chat' : 'chat on', avatar(name, tone), box('div', 'two', el('b', '', name), el('small', '', last))))),
        box('div', 'main', box('div', 'head', avatar('Emma', '#e8825f'), box('div', 'two', el('b', '', 'Emma'), el('small', '', say('online')))),
          thread, box('div', 'composer', el('span', 'plus', '+'), field, send)));
      thread.append(el('p', 'bubble theirs', copy.before));
    } else if (scene.id === 'x') {
      send.textContent = say('post');
      field.dataset.hint = say('happening');
      const nav = [['⌂', L('Home', 'Anasayfa')], ['⌕', L('Explore', 'Keşfet')], ['♢', L('Notifications', 'Bildirimler')], ['✉', L('Messages', 'Mesajlar')], ['◯', L('Profile', 'Profil')]];
      window_.append(
        box('div', 'nav', lights(), ...nav.map(([icon, name], i) => box('div', i ? 'item' : 'item on', el('span', '', icon), el('span', '', name))), el('div', 'big-post', say('post'))),
        box('div', 'main', box('div', 'tabs', ...items('tab', [L('For you', 'Sana özel'), L('Following', 'Takip')])),
          box('div', 'composer', avatar(say('you'), '#536471'), field, box('div', 'tools', el('span', '', '▣  GIF  ☰  ☺'), send)), thread),
        box('div', 'trends', el('div', 'search', L('Search', 'Ara')), box('div', 'card', el('b', '', L('Trending', 'Gündem')), ...items('trend', ['#macOS', '#Swift', '#BuildInPublic'], -1))));
      thread.append(box('div', 'post', avatar('Ryan', '#2f8f6b'), box('div', '', el('b', '', 'Ryan Miller'), el('p', '', L('Shipping day. Coffee is doing the heavy lifting.', 'Yayın günü. Bütün yük kahvede.')), el('small', '', '♥ 24    ⇄ 3'))));
    } else if (scene.id === 'cmux') {
      const spaces = [['globe-dictate', 'main · ~/code/parser'], ['website', 'docs · :8765'], ['api', 'fix/retry · ~/code/api']];
      send.remove();
      thread.append(box('div', 'welcome', el('b', '', '✻ Welcome to Claude Code'), el('small', '', 'cwd: ~/code/parser')));
      window_.append(
        box('div', 'spaces', lights(), ...spaces.map(([name, path], i) => box('div', i ? 'space' : 'space on', el('b', '', name), el('small', '', path)))),
        box('div', 'main', box('div', 'tabs', ...items('tab', ['✻ claude', 'zsh', '+'])), thread,
          box('div', 'composer', el('span', 'prompt', '>'), field), el('div', 'hints', '? for shortcuts')));
    } else if (scene.id === 'claude') {
      field.dataset.hint = L('How can I help you today?', 'Bugün nasıl yardımcı olabilirim?');
      const greeting = box('div', 'greeting', el('span', 'spark', '✻'), el('span', '', L('Good afternoon, Sam', 'İyi günler, Sam')));
      window_.append(
        box('div', 'sidebar', lights(), el('div', 'new', `⊕  ${say('newChat')}`), ...items('row', [L('Chats', 'Sohbetler'), L('Projects', 'Projeler'), 'Artifacts'], -1),
          el('small', '', L('Recents', 'Son kullanılanlar')), ...items('row', [L('Trip ideas', 'Gezi fikirleri'), L('Dinner recipes', 'Akşam yemeği'), L('Cover letter', 'Ön yazı')], -1)),
        box('div', 'main', greeting, thread, box('div', 'composer', field, box('div', 'tools', el('span', '', '+'), el('span', 'model', 'Claude ⌄'), send))));
    } else if (scene.id === 'deepseek') {
      field.dataset.hint = L('Describe a task…', 'Bir görev yaz…');
      window_.append(
        box('div', 'sidebar', lights(), el('b', 'brand-name', 'DeepSeek Harness'), el('div', 'new', `+  ${L('New session', 'Yeni oturum')}`),
          ...items('row', ['nightly-build', 'flaky-tests', 'release-notes']), el('div', 'plugins', `⌘  ${L('Plugins', 'Eklentiler')}  12`)),
        box('div', 'main', box('div', 'head', el('b', '', 'nightly-build'), el('span', 'tag', '~/code/api'), el('span', 'tag', 'main')),
          thread, box('div', 'composer', field, box('div', 'tools', el('span', 'tag', 'DeepThink'), el('span', 'tag', L('Auto-approve', 'Oto onay')), send))));
    } else {
      field.dataset.hint = '';
      send.remove();
      const notes = [[L('Shopping', 'Alışveriş'), '14:05'], [L('Gift ideas', 'Hediye fikirleri'), L('Yesterday', 'Dün')], [L('Road trip', 'Yol gezisi'), L('Monday', 'Pazartesi')]];
      window_.append(
        box('div', 'sidebar', lights(), el('small', '', 'iCloud'), ...items('row', [`▢  ${say('notes')}`, `▢  ${L('Work', 'İş')}`, `▢  ${L('Personal', 'Kişisel')}`])),
        box('div', 'list', ...notes.map(([title, when], i) => box('div', i ? 'memo' : 'memo on', el('b', '', title), el('small', '', when)))),
        box('div', 'main', el('div', 'toolbar', '✎    Aa    ☑    ▦    ⇧    ⌕'), el('div', 'date', `${say('now')}, 14:05`), box('div', 'composer', field)));
    }
    return { window_, thread, input, field, send, copy };
  }

  async function respond(scene, ui, mine) {
    const { thread, input, send, copy } = ui;
    if (scene.id === 'notes') return wait(2200, mine);

    send.classList.add('pressed');
    if (!(await wait(280, mine))) return false;
    send.classList.remove('pressed');
    const text = input.textContent;
    input.textContent = '';

    if (scene.id === 'x') {
      const post = el('div', 'post');
      const mine_ = el('span', 'avatar', say('you')[0]);
      const body = el('div');
      const stats = el('small', '', '♡ 0    ⇄ 0');
      body.append(el('b', '', `${say('you')} · ${say('now')}`), el('p', '', text), stats);
      post.append(mine_, body);
      thread.prepend(post);
      for (const [likes, reposts] of [[3, 0], [12, 2], [48, 9]]) {
        if (!(await wait(550, mine))) return false;
        stats.textContent = `♥ ${likes}    ⇄ ${reposts}`;
      }
      return wait(900, mine);
    }

    dialog.querySelector('.greeting')?.remove();
    thread.append(el('p', scene.id === 'cmux' ? 'line asked' : 'bubble mine', scene.id === 'cmux' ? `> ${text}` : text));
    if (!(await wait(600, mine))) return false;
    const busy = el('p', 'busy', scene.id === 'whatsapp' ? '' : `✻ ${say('thinking')}`);
    busy.append(el('i'), el('i'), el('i'));
    thread.append(busy);
    if (!(await wait(1500, mine))) return false;
    busy.remove();
    for (const line of copy.after) {
      const step = scene.id === 'cmux' || /^▸/.test(line);
      thread.append(el('p', step ? 'line' : scene.id === 'whatsapp' ? 'bubble theirs' : 'answer', line));
      thread.scrollTop = thread.scrollHeight;
      if (!(await wait(step ? 520 : 900, mine))) return false;
    }
    return wait(2000, mine);
  }

  async function play(index) {
    const mine = ++run;
    showPaused(false);
    listening(false);
    keys(false);
    const scene = scenes[index];
    [...chips.children].forEach((chip, i) => chip.setAttribute('aria-current', String(i === index)));
    dialog.dataset.scene = scene.id;
    paintMark();
    find('.menubar b').textContent = scene.id === 'notes' ? say('notes') : scene.app;
    const ui = build(scene);
    holder.replaceChildren(ui.window_);

    // With less motion: each scene as it ends, and the visitor moves on with the chips.
    if (still) {
      ui.input.textContent = ui.copy.say;
      await respond(scene, ui, mine);
      return;
    }
    if (!(await wait(900, mine))) return;
    ui.field.classList.add('focused');
    keys(true);
    listening(true);
    if (!(await wait(350, mine))) return;
    const spoken = ui.copy.say;
    for (let i = 1; i <= spoken.length; i++) {
      ui.input.textContent = spoken.slice(0, i);
      if (!(await wait(42, mine))) return;
    }
    keys(false);
    listening(false);
    if (!(await wait(700, mine))) return;
    if (!(await respond(scene, ui, mine))) return;
    play((index + 1) % scenes.length);
  }

  const quiet = new Array(7).fill(0);
  let last = 0;
  function draw(now) {
    if (!dialog.open) return;
    const voice = speaking && !paused
      ? quiet.map((_, i) => Math.max(0, 0.5 + 0.45 * Math.sin(now / 85 + i * 2.1) * Math.sin(now / 310 + i)))
      : quiet;
    globe?.frame(Math.min((now - last) / 1000, 0.1), voice);
    last = now;
    requestAnimationFrame(draw);
  }

  return {
    async open(chosenLanguage) {
      language = chosenLanguage;
      find('.film-note').textContent = say('note');
      find('#demo-close').setAttribute('aria-label', say('close'));
      find('#demo-close').title = say('close');
      dialog.showModal();
      dialog.focus(); // or the first chip starts with a focus ring
      play(0);
      last = performance.now();
      requestAnimationFrame(draw);
      try {
        globe ??= await createGlobe(find('.film-globe'), { instant: true });
      } catch (error) {
        console.error(error);
      }
    },
  };
}
