// decorators.ts — decorators, enums, generics and a regex. Highlighting-only.

enum HttpMethod {
  Get = "GET",
  Post = "POST",
  Delete = "DELETE",
}

function logged(target: unknown, key: string, desc: PropertyDescriptor) {
  const original = desc.value as (...args: unknown[]) => unknown;
  desc.value = function (...args: unknown[]) {
    // regex literal with a quote and a bracket class inside.
    const safe = /^[A-Za-z0-9_'-]+$/;
    if (typeof args[0] === "string" && !safe.test(args[0])) {
      throw new Error(`bad key: ${args[0]}`);
    }
    return original.apply(this, args);
  };
  return desc;
}

export abstract class Handler<TReq, TRes> {
  abstract handle(req: TReq): Promise<TRes>;

  protected wrap(body: TRes): { status: number; body: TRes } {
    return { status: 200, body };
  }
}

export class EchoHandler extends Handler<string, string> {
  @logged
  async handle(req: string): Promise<string> {
    const parts = req.split("/").filter((p) => p.length > 0);
    return `echo(${parts.length}): ${parts.join(" / ")}`;
  }
}

export const METHODS: ReadonlyArray<HttpMethod> = [
  HttpMethod.Get,
  HttpMethod.Post,
  HttpMethod.Delete,
];

// Division vs regex disambiguation in a one-liner.
export const half = (n: number): number => n / 2;
