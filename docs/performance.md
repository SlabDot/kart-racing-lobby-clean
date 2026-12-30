# Performance

**Write the fast version first.** Not because the game is slow today, but because the expensive
patterns here are all *invisible*: nothing errors, nothing warns, and the cost turns up as a frame
rate on a phone weeks later, with no line number attached. Every entry below is something that
actually shipped and had to be undone.

This is the rules page. `docs/client-cpu-hybrid-job.md` is the tooling — what the Creator Hub chart
can and cannot tell you, and the ScriptProfiler-first ladder for finding a hot script.

## Measure before you optimise, and before you explain

A dashboard cannot name a script. Take a ScriptProfiler capture, or add a `debug.profilebegin` label
around the suspect (see `PropAnim.rig`, which labels every prop step) and read the MicroProfiler.
Guessing which of two loops is hot is how the wrong one gets rewritten.

`/leak now` and `/leak <path>` count instances (`docs/instance-census.md`) when the symptom is memory
rather than CPU.

## Per-frame code

Anything on `RenderStepped` / `Heartbeat` is multiplied by ~60-144 a second, per prop, per player.

- **Never `Model:PivotTo` a rigid prop per frame.** It re-walks the model's descendants on every call.
  Cache the parts and their offsets from a base CFrame at bind time, then write CFrames. The limited-skin
  podium (`Lobby/World/LimitedSkinDisplay`) shipped as one `PivotTo` on a 127-descendant kart and read as
  stutter; SeaLife's jellyfish were the same bug (`docs/lobby-props.md`, `Race/_PropAnimator`).
- **Move many parts with one `Workspace:BulkMoveTo`**, `Enum.BulkMoveMode.FireCFrameChanged`. One call,
  one signal batch, instead of a property write each.
- **No allocation per frame.** Keep a scratch table and refill it in place; hoist `math.rad`, table
  lookups and service calls out of the loop. A table per frame per prop is a table per frame per prop.
- **No `GetDescendants`, `FindFirstChild` or `IsA` sweeps per frame.** They belong in the bind/measure
  step, re-run on `DescendantAdded` (deferred, so a streaming batch measures once).
- **No per-frame `SetAttribute`** — attributes replicate. Kart poses go through `KartPoseCache`.
- **Write an authored property only when it changed**, with an epsilon: the beam brightness on every
  podium is guarded by `math.abs(glow - appliedGlow) < 0.005`, and dropped outright in perf mode.

## Only run when it can be seen

- **A loop must park.** No bare `while true`; use `Shared/Loop.every` with an `active` gate, or an
  event. A `RenderStepped` that early-returns still costs a call every frame, in every match.
- **Distance + screen LOD.** `PropAnim.due` is the ladder: full rate inside `near`, 24Hz to `mid`, 8Hz
  to `cull`, nothing off screen, and perf mode caps 30Hz and shrinks the ranges 40%.
- **Tune the bands to where a player actually stands.** The ladder is not free smoothness: past `near`
  the prop *is* running at 24Hz. The limited podium inherited the ranked emblem's 20/70/220 and was
  visibly choppy from everywhere in the training room it can be looked at (now 60/120/260). A showpiece
  wants wide bands; a lamp does not.
- **Gate by zone, not by hope.** `PropAnim.rig{active=...}` — the training-room props are the reason it
  exists; on the default lobby-side gate they bound and were never stepped.

## Discovery

- **Found by tag, never by a name walk.** The lobby streams in after boot and is a *new* model on
  re-entry, so a recursive `FindFirstChild` becomes a poll for the life of the session
  (`docs/lobby-props.md`).
- **Bind once.** Hook the folder or the tag, not `Workspace.DescendantAdded`.

## Assets and memory

- Sounds decode eagerly on the client: music is raw ids in `MusicConfig`, never library entries.
- Heavy ability VFX are pre-built as warm spares (`docs/ability-asset-cost.md`).
- What a join costs, and the five streaming settings that decide whether a phone can hold the game:
  `docs/loading.md`.
- Connections to a signal on a `Player` or a world instance must be wrapped (`Conns` / `PlayerConns`),
  or the closure pins the instance forever.

## Perf mode

One client flag (`PerfMode`), default ON for touch, that caps prop tick rate, shrinks LOD ranges and
drops the cosmetic property writes. Anything new and per-frame should ask `PropAnim.perf()` before
doing its most expensive part.

## Related

- `docs/client-cpu-hybrid-job.md` — the profiling ladder and the client's scheduler census.
- `docs/lobby-props.md` — `PropAnim`, the tag contract, the distance ladder.
- `docs/scale.md` — what breaks first as concurrency grows (server side).
- `docs/instance-census.md` — counting instances and finding what leaks.
- `docs/loading.md` — join cost, preloading, streaming settings.

## Native code generation is server-only

`--!native` compiles a script to machine code **on the server**; on a client it does nothing. It is not
free either — it adds server startup compile time, costs extra memory, and there is a hard limit on
total natively compiled code per game. So it belongs only on server-hot code that is mostly Luau maths
on tables, never as a blanket.

Audited 2026-09-06. It was on 22 files, every one client-only or vendored code we never call (`_Zone`
Geometry/BVH, `_CollisionParticles`, `_Quaternion`, `_Shake`, `_Bezier`, `_Signal`, both `Tweener/Spring`s,
`FunctionUtils/_math`, `_Sera`), while the actual server hot path had none. Stripped from those 15; added
to what the server really runs every step — `Kart/Sim` (`Tick`, `Steering`, `SuspensionPhysics`, the four
`Step/*` modules, `Surface/SurfaceFollow`), `RoadPath` and `Round/Bots/BotPilot`, since `BotDriver` calls
`Tick.run` for every bot on every fixed step. Kept on `_Octree` (KartService's server contact octree) and
the Blink files.

Deliberately NOT native: `Sim/Wall/*` (`Wallcast`, `WallProbe`, `Engulf`). They are mostly `Blockcast` /
`GetPartsInPart` engine calls, and API-bound code gains little while still spending the budget.

**This is unverified as a win.** Confirm with the Script Profiler on a live server before adding more;
the annotations are one line each and trivially reverted.

## Collision fidelity is memory you may not be using

A MeshPart whose `CanCollide`, `CanTouch` and `CanQuery` are all false can never use its collision
geometry, so any fidelity above `Box` is pure memory. 389 such meshes were switched to `Box` on
2026-09-06 (Underwater 109, Training 114, Desert 84, Lobby 55, Forest 17, LongHallway 8, Studs 2).

Still open, because neither is provably safe to sweep:

- **Underwater carries 185 `PreciseConvexDecomposition` meshes that ARE queried or collided.** Precise is
  the most expensive fidelity there is. Each one needs an eye: decor goes to `Box`, the drivable surface
  stays (the kart sim raycasts the road, so dropping road fidelity changes how the game drives).
- **`KartTemplates`: 482 meshes, all with `CanCollide`/`CanQuery`/`CanTouch` true.** Bodywork that only
  needs to be seen is carrying a hull per mesh on every client. Auditing which parts genuinely need to
  answer a query is the largest single memory item left in the templates.
- **`CanTouch` is on far more parts than have Touched handlers** — 663 of 1452 in LongHallway, 619 in the
  Lobby, 485 in KartTemplates. Which parts a service connects by name or tag cannot be read statically,
  so this needs an authoring pass, not a script.
- **Unanchored static parts**: Lobby 105, LongHallway 91, ~17 per map.

## UI layout

Measured 2026-09-06 across `StarterGui` (12,833 instances, cloned into every PlayerGui):
5,337 GuiObjects · **1,238 `TextScaled`** · 462 `UIAspectRatioConstraint` · 273 layouts · 239 `UIScale` ·
125 `AutomaticSize` · 28 `AutomaticCanvasSize` · 2,575 `UIStroke` · 1,778 `UIGradient`.

What actually costs layout time, in order:

1. **Rebuilding rows instead of pooling them.** `RaceHUDController.renderStandings` destroyed every row
   and cloned MAX_ROWS fresh ones from the template on each `RacePositions` broadcast — 2.5 Hz for the
   whole race, into a `UIListLayout`, onto `TextScaled` labels. Every clone parented is a layout pass and
   every text write is a text-fit measure. Now pooled: rows are built once, repainted, and every write is
   guarded on its previous value, so an unchanged order writes nothing. `docs/ui-architecture.md` ships
   `ListView` for exactly this; anything painting a list should use it rather than clone-per-update.
2. **`TextScaled`** re-measures the string against the box on every size change. 80 of ours sit directly
   in a list/grid and 71 are on the same object as `AutomaticSize`, where the measure feeds the size solve.
   A fixed `TextSize` in an `AutomaticSize` container is the cheaper shape.
3. **Animating a `UIScale` that sits above a layout** re-solves that layout, repeatedly, per frame of the
   animation. Nine sites; the two that are on screen during a race are `Match.MatchTop.MiniLeaderboard`
   (10 layouts under it) and `Match.Actions.ActionFeed` (5, and `ActionFeedController` popIn/popOuts each
   row). Scale a wrapper that contains no layout, or animate Position/Transparency instead.
4. **Nested `AutomaticSize`** (6 sites) is a multi-pass solve: `QueueCard`'s two team holders and four
   `LeaderboardDisplay` shadow-text pairs.

Everything lives under ScreenGuis that stay `Enabled` at rest (SharedUI 1,662 visible GuiObjects, LobbyUI
1,146), so the layout system walks all of it. That is deliberate — see the SharedUI container note — but it
means the counts above are paid, not skipped.
