# Third-party notices

Verbinal Code links the following open-source components into the shipped application.

## swift-syntax — Apache License 2.0

<https://github.com/swiftlang/swift-syntax> (pinned 603.x)

Used (via the ParserKit package's `SwiftSyntaxAdapter`) for Swift syntax highlighting and
diagnostics. Licensed under the Apache License, Version 2.0. Per the license, the NOTICE is
reproduced here:

> Copyright © Apple Inc. and the Swift project authors. Licensed under Apache License v2.0
> with Runtime Library Exception. See <https://swift.org/LICENSE.txt> for license information.

A full copy of the Apache License 2.0 is available at
<https://www.apache.org/licenses/LICENSE-2.0>.

---

## Test-only (NOT distributed in the app)

The following ship in the repository for the test suite only — they are wired exclusively into
test targets and are verified absent from the shipped binary by a pre-push symbol scan, so no
distribution attribution is required for the app:

- tree-sitter and grammars (SwiftTreeSitter, tree-sitter-json, and the vendored TreeSitter*
  C grammars) — used only by ParserKit's conformance oracle.
