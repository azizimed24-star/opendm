/**
 * English-only UI sweep: fails if Hinglish strings appear in src/
 * UI copy. Generated-content features that intentionally support
 * Hinglish would need an explicit allowlist entry here.
 */

import { describe, it, expect } from 'vitest';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';

const SRC_DIR = join(__dirname, '..', 'src');

/** Exact strings removed by the sweep — they must never come back. */
const REMOVED_STRINGS = [
  'Is link ko samajh nahi paye',
  'Is post ko load nahi kar paye',
  'Post list mein nahi dikh raha?',
  'Agar tumhara post',
];

/** Distinctive Roman-Hindi words (word-boundary matched). */
const HINGLISH_WORDS = [
  'nahi', 'karo', 'tumhara', 'tumhare', 'aata', 'jaise', 'samajh',
  'chahiye', 'hoga', 'kya', 'kaise', 'kyun', 'mera', 'meri', 'apna',
  'wala', 'wali', 'kaafi', 'sirf', 'abhi', 'karna', 'dekh', 'bana',
  'rahe', 'raha', 'rahi', 'hain', 'hai', 'bhi', 'mujhe', 'humaare',
  'ye', 'yeh', 'sab', 'kuch', 'koi', 'bilkul', 'bahut', 'bohot',
  'bhot', 'accha', 'theek', 'kabhi', 'aur', 'lekin', 'iska', 'uska',
];
const HINGLISH_RE = new RegExp(`\\b(${HINGLISH_WORDS.join('|')})\\b`);

/** Files whose Hinglish is intentional (see the header comment). */
const ALLOWLISTED_FILES = new Set<string>([]);

function* walk(dir: string): Generator<string> {
  for (const entry of readdirSync(dir)) {
    const full = join(dir, entry);
    if (statSync(full).isDirectory()) yield* walk(full);
    else if (/\.(ts|tsx)$/.test(entry)) yield full;
  }
}

describe('English-only UI sweep', () => {
  it('the removed Hinglish strings do not appear anywhere under src/', () => {
    const hits: string[] = [];
    for (const file of walk(SRC_DIR)) {
      const content = readFileSync(file, 'utf8');
      for (const removed of REMOVED_STRINGS) {
        if (content.includes(removed)) hits.push(`${file}: ${removed}`);
      }
    }
    expect(hits).toEqual([]);
  });

  it('no Roman-Hindi words appear in product UI strings outside the allowlist', () => {
    const hits: string[] = [];
    for (const file of walk(SRC_DIR)) {
      const rel = file.slice(SRC_DIR.length + 1);
      if (ALLOWLISTED_FILES.has(rel)) continue;
      const lines = readFileSync(file, 'utf8').split('\n');
      lines.forEach((line, i) => {
        const match = HINGLISH_RE.exec(line);
        if (match) hits.push(`${rel}:${i + 1}: ${match[0]} — ${line.trim().slice(0, 120)}`);
      });
    }
    expect(hits).toEqual([]);
  });

  it('the allowlisted files are still the only intentional keeps', () => {
    // Guard against the allowlist silently growing stale: every listed
    // file must still exist and still contain Hinglish (otherwise the
    // allowlist entry — and the reason for it — is dead).
    for (const rel of ALLOWLISTED_FILES) {
      const content = readFileSync(join(SRC_DIR, rel), 'utf8');
      expect(HINGLISH_RE.test(content)).toBe(true);
    }
  });
});
