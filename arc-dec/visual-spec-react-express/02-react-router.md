# React Router: Routes as Neighborhoods, Navigation as Sunlight

> Part of [README.md](README.md). Grammar: [../07-vision-visual-grammar-strata.md](../07-vision-visual-grammar-strata.md).

## 1. The route tree is the city's zoning plan

| Element | Visual | Detection |
|---|---|---|
| **Route** (`<Route path>`, `createBrowserRouter` entry) | A **neighborhood**: a named district whose street sign is the path (`/users`, `/users/:id`). Nested routes = **blocks within the neighborhood**; index route = the neighborhood's central plaza. | Router config object / `<Routes>` JSX — statically parseable in both styles |
| **Layout route** (`<Outlet/>`) | The neighborhood's **arcade/colonnade**: a frame structure that child blocks visibly sit inside — the one place containment (not roads) renders composition, because that is exactly what layout routes are. | Route with `children` + component containing `Outlet` |
| **Dynamic segment** (`:id`) | Street sign with a **blank plate** (`/users/:id`); at runtime/replay the plate shows the actual param value of the trace being viewed. | path pattern |
| **`<Link>` / `useNavigate`** | **Tram lines** between neighborhoods — a distinct transit network over the roads (roads = render/call; trams = navigation). Tram stop on the source component. | JSX `Link to`, `navigate()` calls — target resolvable statically when literal |
| **Redirects / guards** | Tram **switch points**: a guard redirect (`if (!user) navigate('/login')`) is a switch that can divert the tram to another neighborhood; visible condition on hover. | conditional `navigate`/`<Navigate>` |
| **Loader / action** (data routers) | The neighborhood's **supply depot**: a small building at the neighborhood entrance with its own **sky beam** (it fetches before render). Actions = the depot's outbound dock (form POSTs rise from here). | `loader:`/`action:` properties |
| **`useParams`/`useSearchParams`** | Riser from the neighborhood's street sign into the consuming storefront (params are neighborhood-supplied data). | hook calls |
| **404 / catch-all** | The city's **outskirts shed** (`path="*"`) at the map edge. | path `*` |

## 2. Navigation = where the sun shines

The single best mapping in this file: **the current route is the sunlit neighborhood.**

- The User anchor (sun) illuminates exactly one neighborhood (+ its layout arcades) at a time; the rest of the city stands in soft shade. SPA navigation = the **light moving** along a tram line to the next neighborhood.
- Instantly answers, at a glance: *what is the user looking at right now?* (live mode) and *what was the user's path?* (replay mode shows the light's trail — the user journey across neighborhoods, which is also the product analyst's funnel, derived from router events).
- Lazy-loaded routes (`React.lazy`/dynamic `import()`): neighborhoods rendered as **unbuilt lots with ghost outlines** until first visited at runtime — code-splitting made visible. The chunk boundary is literally the neighborhood boundary (and bundle size per neighborhood = a glanceable fact on the street sign).

## 3. Route ↔ API alignment (the mirrored cities)

- Each neighborhood shows small **departure pylons** for the API calls its components/loaders make; the beams arc to the **matching Express gate quarter directly opposite** ([README](README.md) mirrored layout).
- Misalignments become visible geometry: a neighborhood whose beams scatter to many unrelated gate quarters = high API coupling; a gate quarter receiving beams from everywhere = a hot endpoint.

## 4. Boring mode

Route tree (paths, components, loaders, lazy status, bundle size, guards) — essentially an enriched router config view; tram-line list per component.

## Open questions

- Search params / modal-as-route patterns: sub-lighting within a neighborhood, or ignore at v1? (Lean: plate text only.)
- Parallel/optimistic navigation (React Router v7 transitions): light *fading up* in the destination while still lit at the source — nice runtime detail, low priority.
- Should tram ridership (navigation frequency from analytics/replay) set tram line thickness? Yes when data exists — same weight rule as roads.
