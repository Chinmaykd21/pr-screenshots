const test = require('node:test');
const assert = require('node:assert/strict');

const {
  BEGIN_MARKER,
  END_MARKER,
  formatSection,
  replaceSection,
  showSection,
} = require('./update-section.cjs');

const section = (heading, ...lines) => `${heading}\n${lines.join('\n')}\n`;

test('inserts a marked section using the section file heading', () => {
  const body = 'Opening text\n';
  const result = replaceSection(body, section('## Screenshots', '![home](home.png)'));

  assert.equal(
    result,
    `Opening text\n\n## Screenshots\n${BEGIN_MARKER}\n![home](home.png)\n${END_MARKER}\n`,
  );
});

test('replaces only the owned block and preserves surrounding text', () => {
  const body = [
    'Opening text',
    '',
    '## Screenshots',
    BEGIN_MARKER,
    '![old](old.png)',
    END_MARKER,
    '',
    '## Notes',
    'Keep this note.',
    '',
  ].join('\n');
  const result = replaceSection(body, section('## Screenshots', '![new](new.png)'));

  assert.equal(
    result,
    [
      'Opening text',
      '',
      '## Screenshots',
      BEGIN_MARKER,
      '![new](new.png)',
      END_MARKER,
      '',
      '## Notes',
      'Keep this note.',
      '',
    ].join('\n'),
  );
});

test('repeated rounds replace the same block without duplicating markers', () => {
  const first = replaceSection('Context\n', section('### Screenshots', 'round one'));
  const second = replaceSection(first, section('### Screenshots', 'round two'));
  const third = replaceSection(second, section('### Screenshots', 'round two'));

  assert.equal(third, second);
  assert.equal((third.match(/pr-screenshots:begin/g) || []).length, 1);
  assert.equal((third.match(/pr-screenshots:end/g) || []).length, 1);
  assert.equal(showSection(third), `### Screenshots\n${BEGIN_MARKER}\nround two\n${END_MARKER}\n`);
});

test('does not treat marker-looking lines inside fenced code as boundaries', () => {
  const body = [
    'Example:',
    '```md',
    BEGIN_MARKER,
    'old screenshot example',
    END_MARKER,
    '```',
    '',
  ].join('\n');
  const result = replaceSection(body, section('## Screenshots', '![new](new.png)'));

  assert.match(result, new RegExp(`\\n${BEGIN_MARKER.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&')}\\nold screenshot example`));
  assert.match(result, new RegExp(`\\n## Screenshots\\n${BEGIN_MARKER.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&')}\\n!\\[new\\]`));
  assert.equal(showSection(result), `## Screenshots\n${BEGIN_MARKER}\n![new](new.png)\n${END_MARKER}\n`);
});

test('keeps nested headings inside the owned block', () => {
  const body = [
    '## Screenshots',
    BEGIN_MARKER,
    '### Desktop',
    'old desktop image',
    '#### Details',
    'old details',
    END_MARKER,
    '## Release notes',
    'unchanged',
    '',
  ].join('\n');
  const result = replaceSection(body, section('## Screenshots', '### Mobile', 'new mobile image'));

  assert.equal(
    result,
    [
      '## Screenshots',
      BEGIN_MARKER,
      '### Mobile',
      'new mobile image',
      END_MARKER,
      '## Release notes',
      'unchanged',
      '',
    ].join('\n'),
  );
});

test('preserves unrelated HTML comments', () => {
  const body = [
    'Intro',
    '<!-- author note -->',
    '<!-- pr-screenshots:begin: not a boundary -->',
    'Keep this text.',
    '<!-- pr-screenshots:end: not a boundary -->',
    '',
  ].join('\n');
  const result = replaceSection(body, section('## Screenshots', '![new](new.png)'));

  assert.match(result, /<!-- author note -->\n<!-- pr-screenshots:begin: not a boundary -->\nKeep this text\./);
  assert.equal((result.match(/pr-screenshots:begin/g) || []).length, 2);
  assert.equal(showSection(result), `## Screenshots\n${BEGIN_MARKER}\n![new](new.png)\n${END_MARKER}\n`);
});

test('formats the heading before the owned content markers', () => {
  assert.equal(
    formatSection(section('## Screenshots', 'content')),
    `## Screenshots\n${BEGIN_MARKER}\ncontent\n${END_MARKER}\n`,
  );
});
