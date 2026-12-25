const KINDS = ['cat','rabbit','bear','frog','robot','ghost','dog','fox'];
// fur, shade, pale, outline, coat, coat shade
const LOOK = {
  cat: ['#9aa1b0','#7d8494','#f1f2f5','#555c6d','#4a7cc4','#335a94'], rabbit: ['#f3e4da','#dcc6b8','#ffffff','#94776a','#3d95a0','#2a6c75'],
  bear: ['#a87850','#8c6140','#e6c9a8','#5f3f28','#7f8c42','#5c662d'], frog: ['#86c05f','#69a044','#e4f3cf','#3f6b29','#a266b5','#75458a'],
  robot: ['#c3ced9','#9aa8b6','#24313d','#5b6a79','#5a69ad','#3d497f'], ghost: ['#d9d4f8','#bdb5ec','#ffffff','#7a6fbd','#4f86cf','#34609c'],
  dog: ['#efdab4','#a4764b','#fff8ea','#7d5a38','#cf5a55','#983a37'], fox: ['#d4693f','#b04f2b','#fdf1e6','#7c331a','#d8749b','#a84d73'] };
const EYES = { cat: [7, 10, 3], rabbit: [8, 11, 3], bear: [7, 11, 2], ghost: [8, 9, 4], dog: [7, 10, 3], fox: [7, 11, 3], robot: [8, 10, 3] };
function draw(kind, act, tick, bust, closed) {
  // Head and shoulders: only a wave shows a hand, because that one means "I need you".
  if (bust && (act === 'work' || act === 'cheer')) act = act === 'work' ? 'rest' : 'glad';
  const out = Array.from({ length: 28 }, () => Array(24).fill('.')), beat = tick % 2 === 0;
  const sleep = act === 'sleep', work = act === 'work', cheer = act === 'cheer', happy = cheer || act === 'glad', sad = act === 'sad', wave = act === 'wave';
  const dy = sleep ? 2 : act === 'rest' && tick % 8 >= 4 ? 1 : cheer && beat ? -1 : 0;
  // Each part is its own layer with its own darker edge, so parts stay readable where they overlap.
  const layer = (fn, edge) => {
    const g = Array.from({ length: 28 }, () => Array(24).fill('.'));
    const px = (x, y, c) => { if (x >= 0 && x < 24 && y >= 0 && y < 28) g[y][x] = c; };
    const box = (x, y, w, h, c) => { for (let j = y; j < y + h; j++) for (let i = x; i < x + w; i++) px(i, j, c); };
    const oval = (cx, cy, rx, ry, c) => { for (let j = 0; j < 28; j++) for (let i = 0; i < 24; i++) if (((i - cx) / rx) ** 2 + ((j - cy) / ry) ** 2 <= 1) px(i, j, c); };
    const both = (x, y, w, h, c) => { box(x, y, w, h, c); box(24 - x - w, y, w, h, c); };
    fn({ px, box, oval, both });
    const full = (x, y) => y >= 0 && y < 28 && x >= 0 && x < 24 && g[y][x] !== '.';
    for (let y = 0; y < 28; y++) for (let x = 0; x < 24; x++) if (full(x, y)) out[y][x] = edge && !(full(x - 1, y) && full(x + 1, y) && full(x, y - 1) && (full(x, y + 1) || (y === 27 && !closed))) ? edge : g[y][x];
  };
  const mark = (fn) => layer(fn, '');
  // Behind: tails.
  if (kind === 'fox' && !work) layer(({ oval, box }) => { oval(19.5, 21, 3.6, 4.6, 'F'); oval(20.5, 18, 2.2, 2.4, 'p'); }, 'o');
  if (kind === 'cat' && !work) layer(({ box }) => { box(17, 23, 4, 3, 'F'); box(19, 17, 3, 7, 'F'); }, 'o');
  // Body.
  if (kind === 'ghost') layer(({ box, oval, px }) => { oval(11.5, 11, 7.6, 9, 'F'); box(4, 11, 16, 14, 'F'); box(4, 25, 16, 2, 'F'); for (const x of (beat ? [7, 12, 17] : [6, 11, 16])) { px(x, 26, '.'); px(x + 1, 26, '.'); } box(5, 22, 14, 3, 'f'); }, 'o');
  else {
    layer(({ both }) => { both(7, 25, 4, 3, 'F'); }, 'o');
    layer(({ box }) => { box(7, 16, 10, 10, 'U'); box(6, 17, 12, 9, 'U'); box(9, 22, 6, 2, 'u'); box(7, 24, 10, 1, 'u'); }, 'O');
  }
  const side = (left) => (x, w) => (left ? 24 - x - w : x), skin = kind === 'ghost' ? 'o' : 'O', sleeve = kind === 'ghost' ? 'F' : 'U';
  const down = (left) => { const s = side(left); layer(({ box }) => box(s(17, 3), 18, 3, 6, sleeve), skin); if (kind !== 'ghost') mark(({ box }) => box(s(17, 3), 23, 3, 2, 'F')); };
  const up = (left) => { const s = side(left), tall = kind === 'dog' || kind === 'robot', high = (tall ? 1 : 7) + (beat ? 0 : 1); layer(({ box }) => { box(s(17, 5), 17, 5, 3, sleeve); box(s(20, 3), tall ? 5 : 12, 3, tall ? 14 : 7, sleeve); }, skin); layer(({ box }) => box(s(20, 4), high, 4, 5, 'F'), 'o'); };
  const over = kind === 'dog' || kind === 'robot', raise = () => { if (cheer) up(true); if (cheer || wave) up(false); };
  if (over) raise();
  if (!work && !cheer) { down(true); if (!wave) down(false); }
  // Head.
  const h = (y) => y + dy;
  if (kind === 'cat') layer(({ both, box, oval }) => { both(3, h(2), 3, 6, 'F'); both(4, h(3), 4, 5, 'F'); both(5, h(4), 1, 3, 'i'); oval(11.5, h(11), 8.6, 6.4, 'F'); box(10, h(5), 1, 2, 'f'); box(13, h(5), 1, 2, 'f'); oval(11.5, h(15), 4.2, 2.4, 'p'); }, 'o');
  if (kind === 'rabbit') layer(({ box, oval }) => { box(6, h(0), 4, 9, 'F'); box(7, h(1), 2, 6, 'i'); box(14, h(0), 4, 9, 'F'); box(15, h(1), 2, 6, 'i'); oval(11.5, h(12), 7.4, 5.6, 'F'); oval(11.5, h(15), 3.4, 2, 'p'); }, 'o');
  if (kind === 'bear') layer(({ oval }) => { oval(4.5, h(5), 3, 3, 'F'); oval(18.5, h(5), 3, 3, 'F'); oval(4.5, h(5), 1.2, 1.2, 'i'); oval(18.5, h(5), 1.2, 1.2, 'i'); oval(11.5, h(11), 8.6, 7, 'F'); oval(11.5, h(14), 4.4, 3, 'p'); }, 'o');
  if (kind === 'frog') layer(({ oval }) => { oval(6, h(6), 3.7, 3.7, 'F'); oval(17, h(6), 3.7, 3.7, 'F'); oval(11.5, h(12), 9.6, 5.6, 'F'); oval(11.5, h(16), 6, 1.6, 'p'); }, 'o');
  if (kind === 'robot') { layer(({ box }) => { box(11, h(1), 2, 5, 'F'); }, 'o'); mark(({ box }) => box(11, h(0), 2, 2, 'i')); layer(({ both, box }) => { both(2, h(9), 3, 5, 'f'); box(4, h(6), 16, 11, 'F'); box(5, h(5), 14, 12, 'F'); }, 'o'); mark(({ box }) => { box(7, h(8), 10, 6, 'p'); box(6, h(9), 12, 4, 'p'); }); }
  if (kind === 'dog') { layer(({ oval }) => { oval(11.5, h(10.5), 7.8, 6.6, 'F'); oval(15.5, h(9), 3.6, 4, 'f'); oval(11.5, h(14), 4.4, 2.8, 'p'); }, 'o'); layer(({ both }) => { both(1, h(6), 4, 8, 'f'); both(2, h(5), 3, 10, 'f'); }, 'o'); }
  if (kind === 'fox') layer(({ both, oval, box }) => { both(2, h(1), 2, 8, 'f'); both(3, h(2), 4, 7, 'F'); both(4, h(4), 2, 3, 'f'); oval(11.5, h(10.5), 8.6, 5.6, 'F'); both(1, h(11), 4, 3, 'p'); box(4, h(13), 16, 2, 'p'); box(6, h(15), 12, 1, 'p'); box(8, h(16), 8, 1, 'p'); box(10, h(17), 4, 1, 'p'); box(10, h(11), 4, 3, 'F'); }, 'o');
  // Face.
  mark(({ px, box, both }) => {
    const shut = sleep || (act === 'rest' && tick % 11 === 7), look = work && Math.floor(tick / 2) % 2 ? 1 : 0;
    const eye = (x, y, tall, light) => { const e = kind === 'robot' ? 'C' : 'E';
      if (shut) box(x - (tall > 3 ? 0 : 0), y + tall - 1, 2, 1, e);
      else if (happy) { px(x - 1, y + 1, e); px(x, y, e); px(x + 1, y, e); px(x + 2, y + 1, e); }
      else { box(x, y, 2, tall, e); if (light) px(x + (kind === 'dog' ? 1 : 0), y, 'W'); } };
    if (kind === 'frog') { for (const x of [5, 17]) { if (!shut && !happy) box(x - 1, h(5), 3, 3, 'W'); eye(x + look - (x > 9 ? 1 : 0), h(5), shut ? 2 : 3, false); } const end = sad ? 14 : 12; box(7, h(end), 1, 1, 'N'); box(16, h(end), 1, 1, 'N'); box(8, h(13), 8, 1, 'N'); if (happy || wave) box(9, h(14), 6, 1, 'r'); both(3, h(12), 2, 1, 'i'); return; }
    const [a, y, tall] = EYES[kind];
    const shine = kind !== 'robot' && kind !== 'bear'; eye(a + look, h(y), tall, shine); eye(22 - a + look, h(y), tall, shine);
    if (kind === 'robot') { box(10, h(15), 4, 1, 'f'); return; }
    const open = happy || wave;
    if (kind === 'ghost') { box(11, h(14), 2, open ? 2 : 1, 'N'); both(6, h(14), 2, 1, 'i'); { box(6, 18, 12, 2, 'U'); box(14, 20, 3, 3, 'U'); box(14, 23, 1, 1, 'u'); box(16, 23, 1, 1, 'u'); } return; }
    const n = { cat: 13, rabbit: 14, bear: 12, dog: 12, fox: 15 }[kind], wide = kind === 'bear' || kind === 'dog' ? 4 : 2;
    box(12 - wide / 2, h(n), wide, wide === 4 ? 2 : 1, 'N');
    const lip = n + (wide === 4 ? 2 : 1); if (sad) { if (kind !== 'rabbit' && kind !== 'fox') box(10, h(lip + 1), 4, 1, 'N'); } else if (open) box(11, h(lip), 2, kind === 'rabbit' ? 1 : kind === 'dog' ? 3 : 2, 'r'); else if (kind === 'cat') { px(9, h(lip), 'N'); px(14, h(lip), 'N'); box(10, h(lip + 1), 4, 1, 'N'); } else if (kind !== 'rabbit' && kind !== 'fox') { px(10, h(lip), 'N'); px(13, h(lip), 'N'); box(11, h(lip + 1), 2, 1, 'N'); }
    if (kind === 'rabbit') { both(6, h(14), 2, 1, 'i'); if (!open) box(11, h(15), 2, 2, 'W'); }
    if (kind === 'cat') both(4, h(13), 2, 1, 'i');
  });
  if (!over) raise();
  if (act === 'listen') { mark(({ box, px, both }) => { const top = { frog: 2, robot: 4, rabbit: 6, bear: 4, ghost: 2 }[kind] ?? 5, snug = kind === 'rabbit' || kind === 'ghost' ? 1 : 0, cup = 1 + snug; box(6 + (kind === 'ghost' ? 1 : 0), h(top), kind === 'ghost' ? 10 : 12, 1, 'K'); both(4 + (kind === 'ghost' ? 1 : 0), h(top + 1), 2, 1, 'K'); both(3 + snug, h(top + 2), 1, 9 - top, 'K'); both(cup, h(8), 3, 6, 'K'); both(cup + 1, h(9), 1, 4, 'k'); }); }
  if (work) { layer(({ box }) => { box(5, 18, 14, 8, 'G'); }, 'g'); mark(({ box }) => { box(11, 21, 2, 2, 'g'); }); layer(({ box }) => box(3, 26, 18, 2, 'g'), ''); layer(({ box }) => { box(3, beat ? 23 : 24, 3, 3, 'F'); }, 'o'); layer(({ box }) => { box(18, beat ? 24 : 23, 3, 3, 'F'); }, 'o'); }
  if (sleep) mark(({ box, px }) => { const t = [2, 1, 0][Math.floor(tick / 3) % 3]; box(20, t, 4, 1, 'Z'); px(22, t + 1, 'Z'); px(21, t + 2, 'Z'); box(20, t + 3, 4, 1, 'Z'); });
  if (kind === 'ghost' && !work) { out.pop(); out.unshift(Array(24).fill('.')); }
  if (bust) for (let x = 0; x < 24; x++) if (out[19][x] !== '.') out[19][x] = kind === 'ghost' ? 'o' : 'O';
  return out;
}
