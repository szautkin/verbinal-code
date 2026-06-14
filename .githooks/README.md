# Git hooks

Version-controlled code-quality gates for the `native/` Swift app.

| Hook | When | Checks |
|------|------|--------|
| `pre-commit` | every commit touching `native/**.swift` | no `FIXME`/`XXX`/`HACK`/`TEMP-SPRAY` in added lines; `swift build` succeeds |
| `pre-push`   | every push | `swift test` passes |

## Enable (one time, per clone)

```sh
git config core.hooksPath .githooks
```

Bypass in an emergency with `git commit --no-verify` / `git push --no-verify`.
