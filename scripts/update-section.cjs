#!/usr/bin/env node

const fs = require('node:fs');

const BEGIN_MARKER = '<!-- pr-screenshots:begin -->';
const END_MARKER = '<!-- pr-screenshots:end -->';

function splitLines(text) {
  return text.replace(/\r\n/g, '\n').split('\n');
}

function newlineFor(text) {
  return text.includes('\r\n') ? '\r\n' : '\n';
}

function isFence(line) {
  const match = line.match(/^ {0,3}(`{3,}|~{3,})/);
  return match ? { character: match[1][0], length: match[1].length } : null;
}

function isFenceClose(line, fence) {
  if (!fence) return false;
  const match = line.match(/^ {0,3}(`{3,}|~{3,})\s*$/);
  return match && match[1][0] === fence.character && match[1].length >= fence.length;
}

function ownedRange(lines) {
  let fence = null;
  let begin = -1;
  for (let index = 0; index < lines.length; index += 1) {
    const line = lines[index];
    if (isFenceClose(line, fence)) {
      fence = null;
      continue;
    }
    if (fence) continue;
    const opening = isFence(line);
    if (opening) {
      fence = opening;
      continue;
    }
    if (line.trim() === BEGIN_MARKER) {
      if (begin !== -1) throw new Error('PR description has more than one screenshots block');
      begin = index;
      continue;
    }
    if (line.trim() === END_MARKER) {
      if (begin === -1) throw new Error('PR description has an end marker without a begin marker');
      return { begin, end: index };
    }
  }
  if (begin !== -1) throw new Error('PR description has an unfinished screenshots block');
  return null;
}

function sectionLines(section, heading) {
  const lines = splitLines(section.replace(/\n+$/g, ''));
  if (!lines[0] || !/^ {0,3}#+\s+Screenshot/i.test(lines[0])) {
    throw new Error('section file must start with a screenshots heading');
  }
  if (heading) lines[0] = heading;
  return [lines[0], BEGIN_MARKER, ...lines.slice(1), END_MARKER];
}

function formatSection(section, heading) {
  return `${sectionLines(section, heading).join('\n')}\n`;
}

function replaceSection(body, section, heading) {
  const eol = newlineFor(body);
  const lines = splitLines(body);
  const replacement = sectionLines(section, heading);
  const range = ownedRange(lines);

  if (range) {
    const next = [
      ...lines.slice(0, range.begin),
      ...replacement.slice(1),
      ...lines.slice(range.end + 1),
    ];
    if (range.begin > 0 && /^ {0,3}#+\s+Screenshot/i.test(lines[range.begin - 1])) {
      next[range.begin - 1] = replacement[0];
    }
    return next.join(eol);
  }

  const prefix = body.length === 0 ? '' : body.endsWith('\n') ? `${body}\n` : `${body}\n\n`;
  return `${prefix}${formatSection(section, heading).replace(/\n/g, eol)}`;
}

function showSection(body) {
  const eol = newlineFor(body);
  const lines = splitLines(body);
  const range = ownedRange(lines);
  if (!range) return '';
  let start = range.begin;
  if (range.begin > 0 && /^ {0,3}#+\s+Screenshot/i.test(lines[range.begin - 1])) start -= 1;
  return `${lines.slice(start, range.end + 1).join(eol)}${eol}`;
}

function main(argv) {
  const [command, bodyPath, sectionPath, heading] = argv;
  if (!command || !bodyPath) throw new Error('usage: update-section.cjs <replace|show> BODY [SECTION] [HEADING]');
  const body = fs.readFileSync(bodyPath, 'utf8');
  if (command === 'show') {
    process.stdout.write(showSection(body));
    return;
  }
  if (command !== 'replace' || !sectionPath) throw new Error('usage: update-section.cjs replace BODY SECTION [HEADING]');
  process.stdout.write(replaceSection(body, fs.readFileSync(sectionPath, 'utf8'), heading || undefined));
}

if (require.main === module) {
  try {
    main(process.argv.slice(2));
  } catch (error) {
    console.error(error.message);
    process.exit(2);
  }
}

module.exports = { BEGIN_MARKER, END_MARKER, formatSection, replaceSection, showSection };
