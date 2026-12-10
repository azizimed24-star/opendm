/**
 * motion-dom reduced-motion query fix.
 *
 * motion-dom 12.43.0 reads the VALUELESS media query
 * "(prefers-reduced-motion)" — true in every Chrome session per Media
 * Queries Level 4 — which made useReducedMotion() always true and
 * MotionConfig reducedMotion="user" freeze every positional motion.dev
 * animation site-wide (live audit 2026-12-06: 7 of 10 checked surfaces
 * frozen, real reduced-motion setting OFF). The fix is a webpack
 * loader (scripts/webpack/motion-dom-reduced-motion-loader.cjs) wired
 * in next.config.ts that rewrites exactly that string to the standard
 * valued query "(prefers-reduced-motion: reduce)" at build time.
 *
 * Pins:
 *  - the loader rewrites the buggy query in the REAL installed
 *    motion-dom sources (ESM client module + bundled CJS server
 *    module) and changes nothing else;
 *  - clean / already-fixed source passes through untouched;
 *  - next.config.ts actually wires the loader rule for both
 *    motion-dom module paths (and nothing else).
 *
 * The built-bundle proof (valueless query absent from the app chunks
 * in .open-next) is verified at build time, not here — the bundle
 * does not exist when unit tests run.
 */
import { describe, it, expect } from 'vitest';
import { createRequire } from 'node:module';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import nextConfig from '../next.config';

const require = createRequire(import.meta.url);
const loader = require(
  '../scripts/webpack/motion-dom-reduced-motion-loader.cjs',
) as (source: string) => string;

const BUGGY = '"(prefers-reduced-motion)"';
const FIXED = '"(prefers-reduced-motion: reduce)"';

function count(haystack: string, needle: string): number {
  return haystack.split(needle).length - 1;
}

describe('motion-dom reduced-motion loader', () => {
  it('rewrites the buggy query in the real installed ESM source', () => {
    const source = readFileSync(
      join(
        process.cwd(),
        'node_modules/motion-dom/dist/es/render/utils/reduced-motion/index.mjs',
      ),
      'utf8',
    );
    expect(count(source, BUGGY)).toBe(1);

    const fixed = loader(source);
    expect(count(fixed, BUGGY)).toBe(0);
    expect(count(fixed, FIXED)).toBe(1);
    // Exactly one replacement: the output is the input with the
    // valued query in place of the valueless one, nothing else moved.
    expect(fixed.length - source.length).toBe(FIXED.length - BUGGY.length);
    expect(fixed.replace(FIXED, BUGGY)).toBe(source);
  });

  it('rewrites the buggy query in the real installed CJS bundle', () => {
    const source = readFileSync(
      join(process.cwd(), 'node_modules/motion-dom/dist/cjs/index.js'),
      'utf8',
    );
    expect(count(source, BUGGY)).toBe(1);

    const fixed = loader(source);
    expect(count(fixed, BUGGY)).toBe(0);
    expect(count(fixed, FIXED)).toBe(1);
    expect(fixed.replace(FIXED, BUGGY)).toBe(source);
  });

  it('passes through already-fixed source unchanged', () => {
    const source =
      'const q = window.matchMedia("(prefers-reduced-motion: reduce)");';
    expect(loader(source)).toBe(source);
  });

  it('passes through unrelated source unchanged', () => {
    const source = 'export const x = window.matchMedia("(max-width: 600px)");';
    expect(loader(source)).toBe(source);
  });

  it('leaves the rest of the init function intact', () => {
    const source = readFileSync(
      join(
        process.cwd(),
        'node_modules/motion-dom/dist/es/render/utils/reduced-motion/index.mjs',
      ),
      'utf8',
    );
    const fixed = loader(source);
    expect(fixed).toContain('function initPrefersReducedMotion()');
    expect(fixed).toContain('hasReducedMotionListener.current = true');
    expect(fixed).toContain('addEventListener("change"');
    expect(fixed).toContain('prefersReducedMotion.current = false');
  });
});

describe('next.config motion-dom loader wiring', () => {
  function runWebpackHook() {
    const rules: Array<{ test?: RegExp; use?: Array<{ loader?: string }> }> =
      [];
    const plugins: unknown[] = [];
    class IgnorePlugin {
      constructor(public options: unknown) {}
    }
    nextConfig.webpack!(
      { module: { rules }, plugins } as never,
      { webpack: { IgnorePlugin } } as never,
    );
    return rules;
  }

  it('adds a rule for both motion-dom module paths', () => {
    const rules = runWebpackHook();
    const rule = rules.find((r) => {
      const use = r.use?.[0];
      return (
        typeof use?.loader === 'string' &&
        use.loader.endsWith('motion-dom-reduced-motion-loader.cjs')
      );
    });
    expect(rule).toBeDefined();
    expect(rule!.test).toBeInstanceOf(RegExp);

    const esmPath =
      '/repo/node_modules/motion-dom/dist/es/render/utils/reduced-motion/index.mjs';
    const cjsPath = '/repo/node_modules/motion-dom/dist/cjs/index.js';
    expect(rule!.test!.test(esmPath)).toBe(true);
    expect(rule!.test!.test(cjsPath)).toBe(true);
    // The rule must not swallow unrelated motion-dom files.
    expect(
      rule!.test!.test(
        '/repo/node_modules/motion-dom/dist/es/render/VisualElement.mjs',
      ),
    ).toBe(false);
    expect(
      rule!.test!.test('/repo/node_modules/motion-dom/dist/es/index.mjs'),
    ).toBe(false);
  });

  it('points at a loader file that exists in the repo', () => {
    const rules = runWebpackHook();
    const loaderPath = rules
      .flatMap((r) => r.use ?? [])
      .map((u) => u.loader ?? '')
      .find((p) => p.endsWith('motion-dom-reduced-motion-loader.cjs'));
    expect(loaderPath).toBeDefined();
    expect(existsSync(loaderPath!)).toBe(true);
  });

  it('keeps the onnxruntime .node IgnorePlugin wired', () => {
    const plugins: unknown[] = [];
    class IgnorePlugin {
      constructor(public options: unknown) {}
    }
    nextConfig.webpack!(
      { module: { rules: [] }, plugins } as never,
      { webpack: { IgnorePlugin } } as never,
    );
    expect(plugins.length).toBe(1);
    expect((plugins[0] as IgnorePlugin).options).toEqual({
      resourceRegExp: /\.node$/,
    });
  });
});
