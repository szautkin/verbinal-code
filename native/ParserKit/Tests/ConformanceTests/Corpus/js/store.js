// store.js — a tiny observable store. JS/TS are highlighting-only, so even the
// FP-bait below (nested template interpolation, regex holding quotes/brackets,
// division-vs-regex ambiguity) must produce ZERO diagnostics.
const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const APOS = /it's (a|the) [a-z)]+/g; // regex with an apostrophe and a ] bracket

export class Store {
  #state;
  #listeners = new Set();

  constructor(initial = {}) {
    this.#state = initial;
  }

  get state() {
    return this.#state;
  }

  set(patch) {
    this.#state = { ...this.#state, ...patch };
    for (const fn of this.#listeners) fn(this.#state);
  }

  subscribe(fn) {
    this.#listeners.add(fn);
    return () => this.#listeners.delete(fn);
  }
}

// Nested template literals; the inner ${ } must not break bracket tracking.
export function summarize(items, total) {
  return `items: ${items.map((it) => `${it.id}:${it.label}`).join(", ")} of ${total}`;
}

// Division that is NOT a regex, then an actual regex after `return`.
export function normalize(x, y) {
  const ratio = x / y / 2;
  const ok = (s) => {
    return /^\d+(\.\d+)?$/.test(s);
  };
  return { ratio, ok: ok(String(ratio)) };
}

// Tagged template + a string holding backticks and braces.
const tag = (strings, ...vals) => strings.join("?");
export const QUERY = tag`select * from t where note = '{draft}' and depth < (3)`;
export const NOTE = "a string with a ` backtick and a } brace inside";
