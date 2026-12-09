// Writes $OUT_DIR/summary.tsv (default /out), one line per shot:
//   name<TAB>OUT/after-<name>.png<TAB>OUT/before-<name>.png
//   name<TAB>OUT/after-<name>.png<TAB>BEFORE-MISSING<TAB>reason
//   name<TAB>FAILED<TAB>reason   when there is no after picture
const fs = require('fs');
const OUT = process.env.OUT_DIR || '/out';
const spec = JSON.parse(fs.readFileSync(`${OUT}/spec.json`, 'utf8'));
const read = f => { try { return JSON.parse(fs.readFileSync(f, 'utf8')); } catch { return null; } };
const flat = s => String(s).replace(/\s+/g, ' ');
const lines = spec.shots.map(({ name }) => {
  const after = `${OUT}/after-${name}.png`;
  if (!fs.existsSync(after)) {
    const note = read(`${OUT}/after-${name}.json`);
    return `${name}\tFAILED\t${flat((note && note.error) || 'no after picture was taken')}`;
  }
  const before = `${OUT}/before-${name}.png`;
  if (fs.existsSync(before)) return `${name}\t${after}\t${before}`;
  const note = read(`${OUT}/before-${name}.json`);
  if (!note) return `${name}\t${after}\tBEFORE-MISSING\tno before run (after only)`;
  const reason = !note.error || note.error.startsWith('area not found')
    ? 'not on the page before this change'
    : note.error === 'page returned HTTP 404'
      ? 'the page did not exist before this change (HTTP 404)'
      : `the before page could not be loaded: ${note.error}`;
  return `${name}\t${after}\tBEFORE-MISSING\t${flat(reason)}`;
});
fs.writeFileSync(`${OUT}/summary.tsv`, lines.join('\n') + '\n');
