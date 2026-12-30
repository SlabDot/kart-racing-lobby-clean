# Streaming

What the engine guarantees, what it does not, and the rules a client-simulated kart has to follow to
survive them. Companion to `docs/loading.md` (what a join costs, why a hole never fills in) — this file
is the replication half. Roblox quotes are verbatim; sources at the bottom.

## The rule the rescue storm broke

> "Client-side physics simulation, including prediction and resimulations when server authority is
> implemented, only occurs in streamed areas, even for locally created instances and for Persistent
> instances."

Our kart is not engine physics. `OwnKartView` runs `Sim/Tick` — Luau raycasts — so an unstreamed region
does not stop it and does not read as *unloaded*: every probe simply misses, and a miss is
indistinguishable from air. The kart drives off a floor that is on its way.

That is the whole `[KartService] <Player> has been rescued 3 times in 20s` warning, and it is a loop:

1. The region under the kart is not resident (never arrived, or was evicted).
2. The client integrates a fall and streams falling poses up.
3. `KartService`'s fall watchdog sees `pos.Y < rescueYFor(inst)` and teleports the kart to a road node.
4. The teleport moves the replication focus into a region that is *also* not resident yet, so go to 1.

**The kart sim must therefore ask about the world before it steps.** `OwnKartView`'s world hold does it:
if the local player is `GameplayPaused`, or the floor vanished from under a kart that was grounded
within the last second, it stops stepping and stops sending poses until the ground comes back (12s
ceiling, then the fall is allowed to happen so a genuine void still ends in a rescue). Frozen, not
slowed: state is untouched, so the resume carries no fall speed and the server keeps the last pose it
accepted. `Kart_WorldHold = false` on Workspace turns it off. A hold over 1s warns with its duration —
that line is the live measurement of how often clients are outrunning the stream.

Being grounded is the answer without a probe, so the raycast only runs while airborne inside that
one-second window. What keeps a cliff a fall and not a hold is the **surface the kart last stood on**:
if that part is still in Workspace, the floor did not stream out, the kart drove off it. Do not probe
under the last grounded *position* instead — the suspension keeps a kart grounded a few studs past a
lip, so that point is already over the void, and on Underwater the water below is in a collision group
the `Probes` rays pass through. That version froze karts mid-air for the full 12s at every track edge.

## What the engine pause actually measures

> "PauseOutsideLoadedArea uses the bounding box of the replication focus to decide when to pause. If any
> part of the bounding box is not in a streamed-in area, it pauses." … "The replication focus will
> default to be the local character unless it is set via `Player.ReplicationFocus`."

Two consequences, both easy to get backwards:

- A racer with a **drawn rider has no character and is still covered**, because the pause rides
  `MatchStreaming`'s `_Focus_` part instead. Streaming with no character works as long as the focus is
  set **on the server** — a `LocalScript` write does nothing, which is the whole content of the
  best-known "streaming is broken without a character" bug report.
- `GameplayPaused` freezes the *engine's* simulation and input. **It does not stop a Luau loop**, so it
  protects a Roblox character and does nothing for our kart unless someone reads it. That is the signal
  the world hold above is built on.

Keep focus parts small (`_Focus_` is 1×1×1). The pause is measured on the focus's bounding box, so a
large focus part pauses more often for no benefit.

## Foci: the property is one slot, `AddReplicationFocus` is not

`Player.ReplicationFocus` is a single slot — assigning it moves the streaming centre, which is why
`MatchStreaming.refocus` refuses to point a player with a body at an arena 100k studs away.
`Player:AddReplicationFocus(part)` / `RemoveReplicationFocus(part)` are additive and follow a moving
part, so they add a region without taking the player's own surroundings away.

They are not free:

> "While there isn't a hard limit on the number of foci you can use, creators should exercise caution
> when adding them… a single player with nine dynamically moving foci could generate server networking
> and streaming processing comparable to ten players moving around the experience."

So the budget is **one steady-state focus per player**; anything else is a temporary hold with an owner
and a release path. Both APIs are server-only.

| Owner | Kind | Lifetime |
| --- | --- | --- |
| `MatchStreaming.refocus` | `ReplicationFocus` property — a `_Focus_` part moved at 4Hz, led one second of travel ahead of the kart's sim position | while the player perceives a match/training layer |
| `Match.setStreamFocus` | additive, on the grid | `STREAM_HOLD_AFTER_SPAWN` (5s), then released to whoever has a live anchor |
| `TrainingService.holdArea` | additive, on `TrainingSpawn` | the training session, released on every exit path |
| `GarageStreaming` | additive, on the showroom anchor | while the garage is open |

## Radii, and why memory is the real knob

`StreamingMinRadius` 64 (streamed at the highest priority), `StreamingTargetRadius` 1024, and the gap
between them is the buffer that stops a network stall becoming a pause. The engine scales between them
per device — raising the minimum is how you take that scaling away from low-end hardware.

`StreamOutBehavior` is what decides whether a resident region *stays*:

- `LowMemory` (the default): under memory pressure the client sheds everything past the **minimum**
  radius — 64 studs, which at a kart's 138 studs/s is under half a second of track. A client at its
  ceiling therefore cannot hold the road it is driving on, and will fall through it repeatedly. This is
  also why the focus lead above is capped at 64: past that the kart itself leaves the minimum-radius
  sphere, and under `LowMemory` we would be streaming the road ahead while shedding the road underneath.
- `Opportunistic`: drops everything past the target radius whether or not there is pressure. The mobile
  setting, and the one that makes a map larger than 2×1024 studs a permanent trickle rather than a load.

**The player's graphics quality is not this knob.** Streaming is driven by the radii, the focus and the
client's memory ceiling; a higher graphics setting makes the ceiling *worse*, not better. "The map does
not fully load" and "it unloads behind me" are both the eviction path above, and the fix is content —
see `docs/loading.md`: 1764 distinct meshes / 336 distinct textures, ~17k unsheddable instances before
anyone plays, **no `Atomic` model in any map**, and `Model.LevelOfDetail` unused across the place.

`RequestStreamAroundAsync` does not change this: it is a hint ("this API does not guarantee what will be
streamed around the requested location"), repeat calls can cancel earlier ones, and the only thing that
holds a region resident is a focus.

## Predictive streaming

`Workspace.PredictiveStreamingMode = Enabled` is opt-in and off by default. It adds temporary foci at
likely spawn points and, after a CFrame teleport, at the location the player left. Both cases are ours:
the grid spawn and the fall rescue are teleports into a cold region. It is free to turn on, needs no
code, and stops itself when the client is resource-constrained.

## Place settings — Studio only, and unverified

Not scriptable in this engine build; set them on Workspace in the Properties panel and save the place.
**Still unconfirmed, and it cannot be confirmed from code.** Read off a live Edit session 2026-09-16:
`StreamingEnabled` is `true`, and every other property in this table threw `<n/a>` — they are
NotScriptable, and the MCP instance inspector returns no properties for Workspace either. The
Properties panel is the only place these can be read or set, so someone has to eyeball them.

| Property | Set to |
| --- | --- |
| `StreamingEnabled` | `true` (verified) |
| `StreamOutBehavior` | `Opportunistic` |
| `StreamingIntegrityMode` | `PauseOutsideLoadedArea` |
| `PredictiveStreamingMode` | `Enabled` |
| `StreamingMinRadius` | leave at 64 |
| `StreamingTargetRadius` | leave at 1024 |

## Diagnosing

- `MatchStreaming.dump()` — every player's perceived layer, pinned kart count and focus, plus every kart
  and who can see it. `MatchStreaming.describe(player)` is one player's line, and the rescue-storm
  warning prints it inline: the per-rescue detail is `Log.print` and therefore silent in production, so
  the storm has to carry its own evidence.
- `[MatchStreaming] X is streaming nothing: …` / `focus recovered` — the latched fault pair from the
  stray-focus audit.
- `[OwnKartView] world hold 2.4s (the world arrived) at (…)` — a client that outran the stream.
- `player.GameplayPaused` on a live client answers "is the engine holding me" directly.

## Sources

- [Instance streaming](https://create.roblox.com/docs/workspace/streaming)
- [New Streaming Integrity Mode](https://devforum.roblox.com/t/new-streaming-integrity-mode/2129797)
- [Multiple Replication Foci](https://devforum.roblox.com/t/new-instance-streaming-feature-multiple-replication-foci/3848736)
- [Introducing Predictive Streaming](https://devforum.roblox.com/t/introducing-predictive-streaming-reduced-pausing-and-smoother-gameplay/4764052)
- [Content streaming does not work without a Character](https://devforum.roblox.com/t/content-streaming-streamingenabled-does-not-work-at-all-if-the-player-doesnt-have-a-character/954790)
