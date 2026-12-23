// The controller on the menu: drawn to match the one in the player's hands, with every control
// named and lit while it is held. Our own drawing, not a picture of anyone's product.
const FACE = {
  xbox: { a: ['#5fb336', 'A'], b: ['#d8281f', 'B'], x: ['#2670da', 'X'], y: ['#f0b21a', 'Y'] },
  sony: { a: ['#7fa3f2', 'M-5-5 5 5M5-5-5 5'], b: ['#f2645c', 'M0-6a6 6 0 1 0 .01 0z'], x: ['#ea8fc6', 'M-5-5h10v10h-10z'], y: ['#4ccfae', 'M0-6 6 5H-6z'] },
};
const TOPS = { xbox: { lt: 'LT', lb: 'LB', rt: 'RT', rb: 'RB' }, sony: { lt: 'L2', lb: 'L1', rt: 'R2', rb: 'R1' } };

/** One face button as an svg group centred on x, y. */
function face(family, k, x, y, r = 15) {
  const [ink, mark] = FACE[family][k], s = r / 15;
  const art = family === 'xbox'
    ? `<circle r="${r}" fill="${ink}"/><path d="M${-r * 0.72} ${-r * 0.28}A${r * 0.8} ${r * 0.8} 0 0 1 ${r * 0.72} ${-r * 0.28}" fill="none" stroke="#fff" stroke-opacity=".45" stroke-width="${2 * s}" stroke-linecap="round"/><text y="${5.6 * s}" font-size="${16.5 * s}" fill="#fff" text-anchor="middle" font-weight="900">${mark}</text>`
    : `<circle r="${r}" fill="#17171a" stroke="#48484f"/><path d="${mark}" transform="scale(${s})" fill="none" stroke="${ink}" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/>`;
  return `<g transform="translate(${x} ${y})"><g data-b="${k}" class="btn">${art}</g></g>`;
}

/** A small picture of button `k`, for sitting in a line of text. */
export function glyph(family, k) {
  if (FACE.xbox[k]) return `<svg class="glyph" viewBox="-16 -16 32 32" role="img" aria-label="${family === 'xbox' ? FACE.xbox[k][1] : { a: 'Cross', b: 'Circle', x: 'Square', y: 'Triangle' }[k]}">${face(family, k, 0, 0)}</svg>`;
  if (TOPS.xbox[k]) return `<span class="glyph cap">${TOPS[family][k]}</span>`;
  if (k === 'start') return `<span class="glyph cap">${family === 'xbox' ? 'Menu' : 'Options'}</span>`;
  return '';
}

const stick = (name, x, y) => `<g transform="translate(${x} ${y})"><circle r="35" class="well"/><g data-s="${name}"><g data-b="${name}" class="btn"><circle r="25" class="cap"/><circle r="17" class="dish"/></g></g></g>`;
const arm = (k, turn) => `<path data-b="${k}" class="btn pad" transform="rotate(${turn})" d="M-9-8V-27a4 4 0 0 1 4-4H5a4 4 0 0 1 4 4V-8L0 1z"/>`;
const cross = (x, y) => `<g transform="translate(${x} ${y})"><circle r="36" class="well"/>${arm('up', 0)}${arm('right', 90)}${arm('down', 180)}${arm('left', 270)}</g>`;

export function drawing(family) {
  const sony = family === 'sony', hi = [355, 170], lo = [418, 244], ls = sony ? lo : hi, dp = sony ? hi : lo, t = TOPS[family], F = [595, 170];
  const say = (x, y, what, more, end) => `<text x="${x}" y="${y}" class="does"${end ? ' text-anchor="end"' : ''}>${what}</text>${more ? `<text x="${x}" y="${y + 19}" class="also"${end ? ' text-anchor="end"' : ''}>${more}</text>` : ''}`;
  const lead = (d) => `<path class="lead" d="${d}"/>`;
  const L = 236, R = 714, list = [['y', 'Switch gun'], ['b', 'Crouch'], ['a', 'Jump'], ['x', 'Reload']];
  return `<svg viewBox="0 -4 950 444" class="controller ${family}" role="img" aria-label="Controller layout">
  <defs>
    <linearGradient id="shell" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#3b3a3d"/><stop offset=".45" stop-color="#232225"/><stop offset="1" stop-color="#121113"/></linearGradient>
    <radialGradient id="dish" cx=".5" cy=".35" r=".7"><stop offset="0" stop-color="#19181a"/><stop offset="1" stop-color="#39383c"/></radialGradient>
    <clipPath id="skin"><use href="#body"/></clipPath>
    <filter id="rag" x="-30%" y="-30%" width="160%" height="160%"><feTurbulence type="fractalNoise" baseFrequency=".028" numOctaves="4" seed="8"/><feDisplacementMap in="SourceGraphic" scale="58" xChannelSelector="R" yChannelSelector="G"/></filter>
    <linearGradient id="gore" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#b20a13"/><stop offset="1" stop-color="#5c0307"/></linearGradient>
  </defs>
  <g transform="translate(0 -20)"><g data-b="lt" class="btn top"><path d="M338 84c2-34 30-50 62-44 8 2 12 8 12 16l1 24c-26-6-52-5-75 4z"/><text x="376" y="68">${t.lt}</text></g></g>
  <g transform="translate(0 -20)"><g data-b="rt" class="btn top"><path d="M612 84c-2-34-30-50-62-44-8 2-12 8-12 16l-1 24c26-6 52-5 75 4z"/><text x="574" y="68">${t.rt}</text></g></g>
  <g transform="translate(0 -12)"><g data-b="lb" class="btn top"><path d="M314 118c14-24 58-38 112-30v18c-44-8-82-2-112 12z"/><text x="376" y="101">${t.lb}</text></g></g>
  <g transform="translate(0 -12)"><g data-b="rb" class="btn top"><path d="M636 118c-14-24-58-38-112-30v18c44-8 82-2 112 12z"/><text x="574" y="101">${t.rb}</text></g></g>
  <path id="body" d="M340 104c42-14 74-4 100 0h70c26-4 58-14 100 0 54 18 82 104 98 196 14 80-8 118-40 118-38 0-60-52-92-84-14-14-28-20-52-20h-98c-24 0-38 6-52 20-32 32-54 84-92 84-32 0-54-38-40-118 16-92 44-178 98-196z" fill="url(#shell)" stroke="#55535a" stroke-width="1.5"/>
  <g clip-path="url(#skin)"><g filter="url(#rag)" fill="url(#gore)"><circle cx="668" cy="330" r="44"/><circle cx="640" cy="286" r="17"/><circle cx="700" cy="262" r="12"/><circle cx="622" cy="330" r="7"/><circle cx="652" cy="246" r="6"/><circle cx="330" cy="116" r="30"/><circle cx="386" cy="112" r="13"/><circle cx="294" cy="176" r="10"/><circle cx="420" cy="140" r="5"/><circle cx="286" cy="352" r="16"/><circle cx="312" cy="312" r="6"/><circle cx="470" cy="262" r="8"/><circle cx="488" cy="276" r="4"/><path d="M322 120v66M344 116v104M680 340v80M650 330v60" stroke="url(#gore)" stroke-width="6" stroke-linecap="round"/></g></g>
  ${sony ? '<rect x="425" y="112" width="100" height="58" rx="9" class="well"/>' : '<path d="M475 128c9 13 14 19 14 27a14 14 0 0 1-28 0c0-8 5-14 14-27z" fill="#a80912"/>'}
  <g data-b="back" class="btn mini"><rect x="${sony ? 402 : 431}" y="${sony ? 116 : 172}" width="17" height="11" rx="5"/></g><g data-b="start" class="btn mini"><rect x="${sony ? 531 : 502}" y="${sony ? 116 : 172}" width="17" height="11" rx="5"/></g>
  ${stick('ls', ...ls)}${stick('rs', 532, 244)}${cross(...dp)}
  ${face(family, 'y', F[0], F[1] - 31)}${face(family, 'x', F[0] - 31, F[1])}${face(family, 'b', F[0] + 31, F[1])}${face(family, 'a', F[0], F[1] + 31)}
  ${lead(`M${L + 10} 45H340`)}${say(L, 51, 'Aim', '', 1)}
  ${lead(`M${L + 10} 105H322`)}${say(L, 111, 'Slap with a blood bag', '', 1)}
  ${lead(sony ? `M${L + 10} 292H${ls[0] - 60}L${ls[0] - 27} ${ls[1] + 24}` : `M${L + 10} 165H${ls[0] - 37}`)}${say(L, sony ? 290 : 171, 'Move', 'click to sprint', 1)}
  ${lead(sony ? `M${L + 10} 165H${dp[0] - 37}` : `M${L + 10} 252H${dp[0] - 37}`)}${say(L, sony ? 171 : 258, 'Up: transfusion', 'left and right: switch gun', 1)}
  ${lead(`M${R - 10} 45H610`)}${say(R, 51, 'Fire')}
  ${lead(`M${R - 10} 105H628`)}${say(R, 111, 'Throw a blood bag')}
  ${list.map(([k, what], n) => `${face(family, k, R + 11, 157 + n * 34, 12)}${say(R + 34, 163 + n * 34, what)}`).join('')}
  ${lead(`M${R - 10} 314H598L558 268`)}${say(R, 320, 'Look', 'click to slap')}
  ${lead(sony ? 'M540 112V84L510 40V32' : 'M511 168V32')}${say(505, 26, 'Pause', '', 1)}
</svg>`;
}
