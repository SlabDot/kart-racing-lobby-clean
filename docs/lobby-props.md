# Animated lobby props

How a prop in the lobby moves: the wheels, the spotlights, the pedestal turntables, the NPC heads. All of
it is client-side and cosmetic — the parts are anchored and server-owned, so nothing here replicates.

`Shared/PropAnim` holds the four things every one of them was writing out again. A prop module should be
the thing it animates and nothing else.

## The contract: tags, never names

A prop is found by a **CollectionService tag**, never by a name walk.

The lobby streams in long after the client boots and is handed back as a *new* model on re-entry. A name
lookup (`Lobby:FindFirstChild(name, true)` — a recursive walk) therefore has to be re-run forever, which is
what turns into a 1s poll for the life of the session. A tag arrives with the model and fires a signal.

| Prop | Tag | Attributes |
| --- | --- | --- |
| Wheel stand | `WheelStand` | `Crate` (which crate its pad sells), `NearRange`, `MidRange`, `SpinRange`, `SpinDegreesPerSecond`, `NearSpinDegreesPerSecond` |
| Wheel pad (the prompt beside a stand) | `LobbyInteract` | `Action` (`shop-wheels` / `shop-wheels-basic`), `Title`, `Prompt`, `Desc`, `Range`, plus `Key` / `PadKey` where the default E / ✕ would collide with a kart's abilities (the training pads use G / D→) |
| Wheel disc (child of the stand) | `WheelStandDisc` | — |
| Spotlight | `SpotlightWatch` | needs a `Handle` part |
| Kart pedestal | `KartStand` | `StandIndex`, see docs/kart stand contract |
| Limited-skin podium (training) | `LimitedSkinDisplay` | `Skin` (the KartSkinConfig id it shows), `NearRange`, `MidRange`, `CullRange`, `SpinDegreesPerSecond`, `NearSpinDegreesPerSecond`; the kart is the child Model, a plate is any part named First*/Second*/Third* |
| Limited-skin pad | `LobbyInteract` | `Action` (`shop-limited`) — it BUYS, no shelf in between, like the golden wheels; `Skin`, `Range` — 34, not the lobby's 16: the kart is fifteen studs of bodywork, so a lobby-width prompt only arms once you are stood inside the podium |
| Limited-skin sign | `LimitedStockSign` | `Skin`; a BillboardGui whose `Left` label is the count and whose `Title` / `Shadow` pair is the name. Repainted on a push, never animated |
| Ranked podium | `RankedDisplay` | `NearRange`, `MidRange`, `CullRange`, `SpinDegreesPerSecond`, `NearSpinDegreesPerSecond`; the emblem is the child named `Circle`, a place is any part named First*/Second*/Third* |

Untagged is not a bug and gets no warning: it is simply not part of the display.

## PropAnim

```lua
local rig = PropAnim.rig({
    tag = "WheelStand",
    system = "wheels",              -- the MotionTuning lobby rung this prop obeys
    bind = bind,                    -- (Model) -> ()   measure it, connect to it
    unbind = unbind,                -- (Model) -> ()   park it on its authored pose
    ready = function() return next(props) ~= nil end,
    step = function(dt, at, clock) ... end,
})
rig.refresh()                       -- when `ready` changes for a reason only you know
```

A rig steps only while the player is **lobby-side**. A prop standing somewhere else says so with
`active = function() return PlayerState.isLobby() or PlayerState.isTraining() end` — the training room's
golden wheels do. Without it the prop binds, never steps, and looks like dead art.

`PropAnim.due(prop, center, at, dt) -> (dt?, near)` is the whole LOD decision for one prop: `nil` means
leave it alone this frame. `prop` is anything matching `PropAnim.Lod` — an `owed` accumulator plus
`near` / `mid` / `cull` in studs — so the prop's own state table is usually already one
(`type Stand = PropAnim.Lod & { ... }`).

Also: `PropAnim.eye()` (the local player's position, camera as fallback) and `PropAnim.perf()`. The eye is
the CAMERA for the whole of training and every match: a drawn rider has no character at all, and the body it
did have was destroyed on the server -- which leaves its parts still parented on the client, so the eye is
held by `IsDescendantOf(Workspace)` rather than by `.Parent`.

## The rules these encode

- **The render step is connected, not early-returned.** It exists only while the player is lobby-side, the
  lobby motion rung allows the prop, and something is bound. In a match, or in the match place where there
  is no lobby at all, the module costs literally nothing. An `if not inLobby then return end` at the top of
  a live `RenderStepped` is not the same thing.
- **No polling, no `while true`.** Binding is the tag signal; re-measuring is a `task.defer` armed by
  `DescendantAdded`/`DescendantRemoving`, debounced so a streaming batch costs one re-measure, not one per
  part.
- **The write is the cost.** Everything else here is arithmetic; the lever is how often `PivotTo` runs.
  The ladder: full frame rate inside `near`, 24Hz to `mid`, 8Hz to `cull`, nothing past it. Perf mode caps
  everything at 30Hz and pulls `cull` in to 60%.
- **Time is carried, not the frame's `dt`.** Accumulating into `owed` means an 8Hz prop turns exactly as far
  per second as a 144Hz one.
- **Time owed while unseen is dropped.** Banking it spends it in one frame on the way back, which is a prop
  that jumps and a facing that snaps.
- **The screen test sits behind the tick gate**, so scenery projects its centre 8 times a second rather than
  every frame. Margin is generous because the test is the prop's *centre*.
- **Re-measure off the authored pose, never the live one.** A prop that is mid-spin when its last part
  streams in will bake that turn into its rest pose and walk off its base a little further every time. Hold
  the authored `CFrame` and restore it before measuring — it is also what `unbind` parks on.
- **Ledgers are weak-keyed.** A prop dies with the streamed-out room and the bind table must not be what
  keeps it alive.
- **A tagged prop is `ModelStreamingMode = Atomic`.** Under `Default` its parts arrive in bursts, and a
  gap between two of them reads as "finished" to any settle test — the spotlights bound without their
  `Handle` that way and gave up for the session. Atomic makes the model arrive whole or not at all. Set it
  on the Model in Studio; the settle poll stays as the belt, not the fix.
- **Reduced Motion is asked per frame.** It has no changed signal, so it cannot gate the connect.

## Tuning lives in Studio

Ranges and speeds are attributes on the prop, read at measure time, with a code default behind each. The
room gets rearranged in Studio; a distance that has to be found in code is a distance nobody retunes.
Editing one re-measures via `AttributeChanged`, so it lands live.

## Not yet migrated

`SpotlightWatcher`, `KartStandKarts` and `AbilityShopDisplay/Ring` each still carry their own `eye()` and
their own step gating (`SpotlightWatcher`'s is the same shape as `PropAnim.rig`; `KartStandKarts` rides
`KartStandDisplay`'s shared step). They work — move them when one of them next needs a change, not as a
sweep.
