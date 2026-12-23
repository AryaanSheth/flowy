const reduce = matchMedia('(prefers-reduced-motion: reduce)');
const motion = document.querySelector('#motion');
const animations = [];
let stopped = false;
function updateMotion() {
  const quiet = stopped || reduce.matches;
  document.body.classList.toggle('still', quiet);
  motion.hidden = reduce.matches;
  motion.textContent = quiet ? 'Enable motion' : 'Reduce motion';
  animations.forEach(refresh => refresh());
}
motion.addEventListener('click', () => {
  stopped = !stopped;
  updateMotion();
});
reduce.addEventListener('change', updateMotion);
const phrase = document.querySelector('#phrase');
const title = document.querySelector('.note strong');
const app = document.querySelector('.sample .bar span');
const notes = [
  [app.textContent, title.textContent, phrase.textContent],
  ['Messages', 'Maya', 'I’m by the pier. Want me to grab you a coffee?'],
  ['Reminders', 'Dinner tonight', 'Pick up fresh basil, two lemons and a loaf of sourdough.']
];
const envelope = [0, -0.18, 0.26, -0.62, 0.91, -1, 0.6, -0.28, 0.14, 0];
function draw(path, level) {
  const span = 50 / (envelope.length - 1);
  let curve = 'M1 8';
  let previous = 8;
  for (let i = 1; i < envelope.length; i++) {
    const x = 1 + span * i;
    const mid = x - span / 2;
    const y = 8 + envelope[i] * 7 * level;
    curve += `C${mid} ${previous} ${mid} ${y} ${x} ${y}`;
    previous = y;
  }
  path.setAttribute('d', curve);
}

function example(container, render) {
  const path = container.querySelector('.meter path');
  let frame, started, last, visible = false;
  function tick(now) {
    started ??= now;
    if (last === undefined || now - last >= 30) {
      const elapsed = now - started;
      const speaking = render(elapsed);
      const level = 0.64 + 0.22 * Math.sin(elapsed / 103) + 0.13 * Math.sin(elapsed / 47);
      draw(path, speaking ? level : 0.22);
      last = now;
    }
    frame = requestAnimationFrame(tick);
  }
  function refresh() {
    cancelAnimationFrame(frame);
    if (stopped || reduce.matches) {
      render(null);
      draw(path, 0.8);
    } else if (visible && !document.hidden) {
      started = undefined;
      last = undefined;
      frame = requestAnimationFrame(tick);
    }
  }
  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    refresh();
  }).observe(container);
  animations.push(refresh);
  document.addEventListener('visibilitychange', refresh);
}

example(document.querySelector('.sample'), elapsed => {
  const [name, heading, text] = notes[elapsed === null ? 0 : Math.floor(elapsed / 7400) % notes.length];
  const progress = elapsed === null ? 1 : Math.min(1, elapsed % 7400 / 4200);
  const words = text.split(' ');
  const draft = words.slice(0, 1 + Math.floor(words.length * progress)).join(' ');
  if (app.textContent !== name) app.textContent = name;
  if (title.textContent !== heading) title.textContent = heading;
  if (phrase.textContent !== draft) phrase.textContent = draft;
  return progress < 1;
});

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
  hotspot(page, `Show ${page}`, 12, 84 + index * 42, 148, 38);
});
subtargets.push(hotspot('Library', 'Show History', 588, 37, 69, 28));
subtargets.push(hotspot('Dictionary', 'Show Dictionary', 659, 37, 88, 28));

function selectScreen(page) {
  const [file, description] = screens[page];
  if (screenImage.getAttribute('src') !== `assets/${file}`) screenImage.src = `assets/${file}`;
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
selector.hidden = false;
const spoken = document.querySelector('.spoken');
const parts = document.querySelectorAll('.draft span');
const cues = [
  [0, 3000, 'Hi Maya comma new paragraph'],
  [3000, 7300, 'Let’s meet at the studio at three period'],
  [7300, 11300, 'I’ll bring the first two sketches period']
].map(([start, end, speech], i) => ({
  start, end, speech, part: parts[i], words: parts[i].textContent.match(/\s*\S+/g)
}));
example(document.querySelector('.mail'), elapsed => {
  const time = elapsed === null ? 11300 : elapsed % 14000;
  let quote = '';
  for (const {start, end, speech, part, words} of cues) {
    const count = time < start ? 0 : 1 + Math.floor(words.length * (time - start) / (end - start));
    const text = words.slice(0, count).join('');
    if (part.textContent !== text) part.textContent = text;
    if (time >= start) quote = `“${speech}”`;
  }
  if (spoken.textContent !== quote) spoken.textContent = quote;
  return time < 11300;
});
updateMotion();
