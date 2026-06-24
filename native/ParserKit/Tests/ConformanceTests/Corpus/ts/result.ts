// result.ts — a Result/Either type with TypeScript generics and conditional
// types. TS is highlighting-only; the type-level `<...>`, template-literal types
// and interpolation must yield zero diagnostics.

export type Result<T, E = Error> =
  | { readonly ok: true; readonly value: T }
  | { readonly ok: false; readonly error: E };

export const ok = <T>(value: T): Result<T, never> => ({ ok: true, value });
export const err = <E>(error: E): Result<never, E> => ({ ok: false, error });

export interface Logger {
  info(msg: string): void;
  error(msg: string, cause?: unknown): void;
}

// Template-literal type plus a mapped/conditional type.
type Route = `/${string}`;
type Unwrap<R> = R extends Result<infer T, unknown> ? T : never;

export function map<T, U, E>(r: Result<T, E>, f: (t: T) => U): Result<U, E> {
  return r.ok ? ok(f(r.value)) : r;
}

export async function fetchJson<T>(url: Route): Promise<Result<T, string>> {
  try {
    const res = await fetch(url);
    if (!res.ok) {
      return err(`HTTP ${res.status} for ${url}`);
    }
    const data = (await res.json()) as T;
    return ok(data);
  } catch (cause) {
    return err(`network error: ${String(cause)}`);
  }
}

const config = {
  retries: 3,
  base: "/api" as Route,
} satisfies { retries: number; base: Route };

export const SUMMARY = `config(retries=${config.retries}, base=${config.base})`;
