const wave = document.querySelector('#tide');
const lines = wave.querySelector('g');
const toggle = document.querySelector('.motion');
const reduce = matchMedia('(prefers-reduced-motion: reduce)');
const strands = Array.from({length: 42}, (_, index) => {
  const path = document.createElementNS(wave.namespaceURI, 'path');
  path.setAttribute('stroke-opacity', String(0.14 + 0.76 * (1 - index / 42) ** 3));
  path.setAttribute('stroke-width', index === 0 ? '1.8' : '0.85');
  path.setAttribute('vector-effect', 'non-scaling-stroke');
  return path;
});
lines.replaceChildren(...strands);

function draw(time) {
  strands.forEach((line, index) => {
    const u = index / (strands.length - 1);
    const rise = Math.sin(time + 3.1 * u);
    const drift = 65 * Math.sin(time * 0.71 + 2 * u);
    const left = 90 + 135 * u + 50 * rise;
    const center = 302 - 58 * u + 23 * Math.cos(time + 4 * u);
    const right = 85 + 165 * u + 58 * Math.cos(time * 0.82 + 4 * u);
    line.setAttribute('d', `M-20 ${left + 65}
      C${220 + drift} ${left - 245 * u} ${392 + drift} ${center + 175 * u} 780 ${center}
      S${1290 + drift} ${right - 165 * u} 1620 ${right + 36 * rise}`);
  });
}

let paused = false;
let visible = true;
let tick = 0;
let frame = 0;
let last = 0;
function animate(now) {
  if (now - last >= 30) {
    tick += Math.min(60, now - last) / 2400;
    draw(tick);
    last = now;
  }
  frame = requestAnimationFrame(animate);
}
function updateMotion() {
  cancelAnimationFrame(frame);
  toggle.hidden = reduce.matches;
  if (reduce.matches) draw(0);
  else if (!paused && visible && !document.hidden) {
    last = performance.now();
    frame = requestAnimationFrame(animate);
  }
}
toggle.addEventListener('click', () => {
  paused = !paused;
  toggle.title = paused ? 'Play waves' : 'Pause waves';
  toggle.setAttribute('aria-label', toggle.title);
  toggle.querySelector('path').setAttribute('d', paused ? 'M4 2l10 6-10 6z' : 'M4 3h3v10H4zM9 3h3v10H9z');
  updateMotion();
});
draw(0);
reduce.addEventListener('change', updateMotion);
document.addEventListener('visibilitychange', updateMotion);
new IntersectionObserver(([entry]) => {
  visible = entry.isIntersecting;
  updateMotion();
}).observe(wave);
updateMotion();

const screens = {
  Dictation: ['Dictation.png', document.querySelector('.explain p').textContent],
  Library: ['Library.png', 'Search saved transcripts, copy a passage, or try a different writing mode. Choose Dictionary inside the window to teach Flowy your vocabulary.'],
  Dictionary: ['Dictionary-780.png', 'Add names, correct phrases you say often, and turn a short spoken cue into a longer snippet. Find Dictionary next to History in Library.'],
  AI: ['AI-780.png', 'Choose an optional local Ollama model and set the tone of your writing. Leave polish off to skip the extra step.'],
  Settings: ['Settings-780.png', 'Review permissions, choose which apps to skip, and back up your preferences without exporting your transcript history.']
};
const screenImage = document.querySelector('#screen');
const targets = document.querySelector('#targets');
const selector = document.querySelector('.choices');
const subtargets = [];
function hotspot(page, name, x, y, width, height) {
  const button = document.createElement('button');
  button.type = 'button';
  button.dataset.page = page;
  button.setAttribute('aria-label', name);
  button.title = name;
  Object.assign(button.style, {
    left: `${x / 7.8}%`, top: `${y / 6}%`, width: `${width / 7.8}%`, height: `${height / 6}%`
  });
  targets.append(button);
  return button;
}
['Dictation', 'Library', 'AI', 'Settings'].forEach((page, index) => {
  hotspot(page, `Show ${page}`, 12, 80 + index * 42, 148, 38);
});
subtargets.push(hotspot('Library', 'Show History', 568, 34, 85, 35));
subtargets.push(hotspot('Dictionary', 'Show Dictionary', 653, 34, 97, 35));

function selectScreen(page) {
  const [file, description] = screens[page];
  screenImage.src = `assets/${file}`;
  screenImage.alt = `${page} preview. ${description}`;
  document.querySelector('.expand').href = screenImage.src;
  document.querySelector('.explain h3').textContent = page;
  document.querySelector('.explain p').textContent = description;
  for (const button of subtargets) button.hidden = page !== 'Library' && page !== 'Dictionary';
  for (const button of document.querySelectorAll('[data-page]')) {
    button.setAttribute('aria-pressed', String(button.dataset.page === page));
  }
}
for (const group of [targets, selector]) {
  group.addEventListener('click', event => {
    const button = event.target.closest('button');
    if (button) selectScreen(button.dataset.page);
  });
}
selectScreen('Dictation');
const movie = document.querySelector('video');
document.querySelector('.watch').addEventListener('click', event => {
  if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
  movie.focus({preventScroll:true});
  movie.play().catch(() => movie.focus());
});
