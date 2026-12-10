/**
 * Webpack loader — motion-dom reduced-motion query fix.
 *
 * motion-dom 12.43.0 (and 15.0.1 — upstream has NOT fixed this;
 * verified 2026-12-06 against the published 15.0.1 tarball) reads the
 * VALUELESS media query "(prefers-reduced-motion)" in
 * initPrefersReducedMotion (dist/es/render/utils/reduced-motion/index.mjs
 * and the bundled dist/cjs/index.js). Per Media Queries Level 4 a
 * valueless boolean-feature query is TRUE whenever the feature has any
 * value — and prefers-reduced-motion always has one (no-preference or
 * reduce) — so it is TRUE in every Chrome session. That made
 * useReducedMotion() always true and MotionConfig reducedMotion="user"
 * freeze every positional motion.dev animation site-wide (live audit
 * 2026-12-06: 7 of 10 checked surfaces frozen, while the browser's
 * real setting is NOT reduced motion).
 *
 * This loader rewrites exactly that one string to the standard valued
 * query "(prefers-reduced-motion: reduce)" at build time, so the
 * bundled motion-dom reads the user's real preference. It touches
 * nothing else: if the buggy string is absent (upstream fixed it, or
 * the file changed) the source passes through untouched.
 *
 * Why a loader and not a node_modules patch: node_modules is wiped on
 * every npm ci, and postinstall hooks do not run here (plain npm ci
 * fails on onnxruntime-node). The loader lives in the repo and runs
 * inside the build itself, for both the client (ESM) and server (CJS)
 * compilations. It deliberately does NOT set reducedMotion="never" —
 * a real reduced-motion preference must still be honoured.
 */
"use strict";

const BUGGY_QUERY = '"(prefers-reduced-motion)"';
const FIXED_QUERY = '"(prefers-reduced-motion: reduce)"';

module.exports = function motionDomReducedMotionLoader(source) {
  if (typeof source !== "string" || !source.includes(BUGGY_QUERY)) {
    return source;
  }
  return source.split(BUGGY_QUERY).join(FIXED_QUERY);
};
