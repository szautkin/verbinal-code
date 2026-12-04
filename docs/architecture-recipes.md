# Building an architecture on the board

Verbinal Code has **no architecture built in**. A layered, hexagonal or pipeline view is something you (or an
assistant) build from a few small parts, all of which you can also do by hand:

| Part | By hand | By tool |
| :-- | :-- | :-- |
| The parts of the architecture | Slabs ▸ Add, with a filter (`under` one folder or several — ↵ adds each as a token) | `create_slab` (`under`: a folder, or a list of them) |
| Where each part stands — on the ground (x, z), how high (y), turned | Move tool: drag, ⇧-drag to raise, ⌥-drag to tumble, arrows to nudge; or type x / y / z / turn on the island's card | `set_island` |
| What each part is (free words) | — (tags are typed by an assistant or in a rule) | `set_island` `tags` |
| Several parts moved together | ⇧-click their plates, then drag | `set_island` `ids` / `match` |
| Only the architecture on the board | Slabs ▸ Show slabs only | `set_slabs_only` |
| What may depend on what | Slabs ▸ Dependency rules | `set_dependency_rules` |
| Which dependencies break the rules | Slabs ▸ “N rule breaks” (selects the files); the island card | `check_dependencies` |

`apply_changes` runs any number of these as **one change**: one approval, one undo step. If any step fails,
nothing changes and the answer names the step.

## Stacking islands

An island reaches below its plate — its packages hang 6 units under it, or else just its plate — and above it, to
its tallest building. Two islands stacked over each other must clear both: `list_islands` gives each island's
`reach` (`bottom`, `top`, and whether packages or the plate reach down) and names any collision in words
(“Application”'s packages reach into “Domain”'s buildings by 1.0). Placed islands are never moved to fix it —
the board rings them amber — and ⇧-drag snaps to "just clear above" or "below" the island under or over the one in
hand. Hiding the underground tier (`set_tier_visibility`) takes the packages out of the reach.

## Rules

A rule is `{from, to, allow, why?}`. `from` and `to` select islands: an island's name or id, `tag:<word>`,
`kind:slab`, `kind:base`, or `*`. Rules are read in order and the **first match decides**. A dependency no rule
names follows the default: `allow` (shown neutral) or `deny` (a break). Island links are coloured by the rules:
a break is red, an allowed link cool, an uncovered one neutral.

## Five worked recipes

`architecture_recipes` returns each of these as a ready `apply_changes` batch. Replace each slab's `under` with
your repository's folders (a folder with no files is refused, with the nearest one that has some), keep or change
the names, positions and tags, and run it. The app's tests run every
recipe as written.

1. **Layered, in stepped tiers** — Domain on the ground, Application a tier up, Presentation (two folders,
   `presentation` and `ui`: a slab may claim several) and Infrastructure on top (tagged `outer`). Rules: the domain depends on neither application nor outer; application not on outer.
2. **Hexagonal (ports and adapters)** — the domain in the middle, its ports beside it, the adapters outside.
   Rules: the core (domain and ports) never depends on an adapter; adapters may use ports, but not the domain
   directly.
3. **Model–View–Controller** — three rising tiers. Rules: the model depends on neither the view nor the controller.
4. **A left-to-right pipeline** — stages in a row. Default deny; each stage may use only the next.
5. **Microkernel (a core with plug-ins)** — a core in the middle, plug-ins in a ring turned to face it. Rules: the
   core never depends on a plug-in; plug-ins never depend on each other.

## Composing your own

The same way: `list_islands` to see what is there and where, then one `apply_changes` that creates slabs, places
and tags them, and declares the rules. A walk-through (`present_code_flow`) can carry the same calls as
`lens.changes` (the whole view) and `step.changes` (built up step by step), so a tour can raise the adapters at
step 3 and go back exactly with ◀.
