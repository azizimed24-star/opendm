/**
 * Area — Post picker scroll (SelectPostStep, "Choose a post", 2026-12-01).
 *
 * Regression: the picker grid did not scroll at all — the wheel did
 * nothing, older posts never appeared, and the "Load more" button
 * (rendered below the grid, inside the same scroll container) was
 * unreachable. Live on the owner's Mac (Safari): posts Nov 30 down
 * to Nov 21 visible, everything below the fold cut off, zero
 * movement across the whole recording.
 *
 * Root cause: the modal panel only got a definite height (`h-full`)
 * on step 2 (Configure). On step 1 the panel sized to content, so
 * the `h-full` percentage chain (content wrapper -> step transition
 * -> SelectPostStep -> grid) never resolved to a definite height;
 * the grid grew to its full content height, the panel's
 * `overflow-hidden` clipped everything below the fold, and the
 * grid's `overflow-y-auto` never engaged. Server-side pagination
 * was fine (both IG and FB routes return a nextCursor; the hooks
 * and shouldShowLoadMore were already correct) — the posts were
 * loaded, the user just could not scroll to them or to Load more.
 *
 * Fix: the panel is `h-full` on every step except step 0 (short
 * trigger list, content-driven as before), and the step area is a
 * flex column all the way down (content wrapper -> motion.div ->
 * step root), each link `flex-1 min-h-0`, so no height depends on
 * a percentage resolving through a flex item.
 *
 * Note: this repo's Vitest runs in a node environment with no DOM
 * and no React testing library, so the picker itself cannot be
 * render-tested here; the height contract is pinned through source
 * inspection, and the live browser check is the proof that the grid
 * scrolls and Load more is reachable.
 */

import { describe, it, expect } from 'vitest';
import { readFileSync } from 'node:fs';
import path from 'node:path';

const readSrc = (rel: string): string =>
  readFileSync(path.resolve(process.cwd(), 'src', rel), 'utf8');

const modal = () =>
  readSrc('components/automations/new-flow/NewAutomationModal.tsx');
const picker = () =>
  readSrc('components/automations/new-flow/steps/SelectPostStep.tsx');
const typeStep = () =>
  readSrc('components/automations/new-flow/steps/SelectTypeStep.tsx');
const configure = () =>
  readSrc('components/automations/new-flow/steps/ConfigureStep.tsx');

describe('post picker scroll — modal panel has a definite height on step 1', () => {
  it('the panel is h-full on the picker step, not only on configure', () => {
    const src = modal();
    // The old conditional gave h-full to step 2 only — the picker
    // step sized to content and its grid could never scroll.
    expect(src).not.toContain('step === 2 ? "h-full" : ""');
    // Step 0 keeps its content-driven height; steps 1 and 2 get h-full.
    expect(src).toContain('step === 0 ? "" : "h-full"');
    expect(src).toContain('max-h-[92vh]');
  });

  it('the step area is a flex column, not a percentage-height chain', () => {
    const src = modal();
    // Content wrapper: flex column so the transition child is a flex item.
    expect(src).toContain('flex-auto min-h-0 overflow-hidden flex flex-col');
    // Step transition: flex-1 min-h-0, never h-full.
    expect(src).toContain('w-full flex-1 min-h-0 flex flex-col');
    expect(src).not.toContain('className="w-full h-full"');
  });

  it('every step root is flex-1 min-h-0, so each gets a constrained height', () => {
    // Picker root: the grid below it is flex-auto min-h-0
    // overflow-y-auto, so it scrolls once this root is constrained.
    expect(picker()).toContain('flex flex-col w-full flex-1 min-h-0');
    expect(picker()).not.toContain('flex flex-col w-full h-full');
    // Type step and configure roots follow the same chain (they share
    // the modal's step transition), so they must not reintroduce h-full.
    expect(typeStep()).toContain('flex flex-col items-center justify-center w-full flex-1 min-h-0 p-6 overflow-y-auto');
    expect(configure()).toContain('flex flex-col flex-1 min-h-0 overflow-hidden');
  });
});

describe('post picker scroll — grid is scrollable and Load more is reachable', () => {
  it('the grid container is the scroll container and Load more sits inside it', () => {
    const src = picker();
    // The scroll container: constrained by flex, scrolls vertically.
    expect(src).toContain('flex-auto min-h-0 overflow-y-auto p-5 custom-scrollbar');
    // Load more is rendered below the grid inside the same scroll
    // container (not outside it), so scrolling reaches it. (Match
    // the button's ternary, not the bare words — the file's own
    // comments mention "Load more" earlier.)
    const gridIdx = src.indexOf('flex-auto min-h-0 overflow-y-auto p-5 custom-scrollbar');
    const loadMoreIdx = src.indexOf('{isFetchingNextPage ? "Loading…" : "Load more"}');
    expect(loadMoreIdx).toBeGreaterThan(gridIdx);
    expect(src).toContain('onClick={() => void fetchNextPage()}');
  });

  it('pagination plumbing is intact (the posts were loaded, just unreachable)', () => {
    const src = picker();
    // Infinite query pages are flattened; the button shows whenever
    // another page exists (see post-picker-load-more.test.ts).
    expect(src).toContain('data?.pages.flatMap(p => p.posts)');
    expect(src).toContain('shouldShowLoadMore(hasNextPage)');
  });
});
