// The total number of app downloads, next to the download button. Loaded on its
// own, so nothing else on the page waits for GitHub.
const MIN_DOWNLOADS = 1; // never "0 downloads"
const RELEASES = 'https://api.github.com/repos/basekin/GlobeDictate/releases?per_page=100';
const CACHE = 'downloads';
const HOUR = 60 * 60 * 1000;

async function total() {
  let count = 0;
  for (let url = RELEASES; url;) {
    const response = await fetch(url);
    if (!response.ok) throw new Error(`GitHub answered ${response.status}`);
    for (const release of await response.json()) {
      // Only the disk images: the app reads appcast.xml to look for updates.
      for (const asset of release.assets) if (asset.name.endsWith('.dmg')) count += asset.download_count;
    }
    url = response.headers.get('Link')?.match(/<([^>]+)>;\s*rel="next"/)?.[1];
  }
  return count;
}

function remembered() {
  try {
    const saved = JSON.parse(localStorage.getItem(CACHE));
    return Number.isFinite(saved?.count) && Number.isFinite(saved?.at) ? saved : null;
  } catch {
    return null;
  }
}

// The space is always taken; without a number worth showing it stays invisible.
function show(count) {
  const element = document.getElementById('downloads');
  const visible = Number.isFinite(count) && count >= MIN_DOWNLOADS;
  const turkish = document.documentElement.lang === 'tr';
  const number = visible ? new Intl.NumberFormat(turkish ? 'tr-TR' : 'en-US').format(count) : '';
  const noun = turkish ? 'indirme' : count === 1 ? 'download' : 'downloads';
  element.textContent = visible ? `${number} ${noun}` : '';
  element.style.visibility = visible ? 'visible' : 'hidden';
}

let saved = remembered();
show(saved?.count);
new MutationObserver(() => show(saved?.count)).observe(document.documentElement, { attributeFilter: ['lang'] });

if (!saved || Date.now() - saved.at >= HOUR) {
  try {
    saved = { count: await total(), at: Date.now() };
    show(saved.count);
    localStorage.setItem(CACHE, JSON.stringify(saved));
  } catch {
    // Offline, over GitHub's hourly limit, or no storage: what was shown stays.
  }
}
