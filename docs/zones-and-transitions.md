# Zones and transitions

How a player moves between lobby, queue, garage, training, match and spectate — and how each
subsystem cleans up on the way out. Read this before adding a state a player can be "in".

## The zone

`ReplicatedStorage/Scripts/Zones.luau` defines the vocabulary. A player is in exactly one zone:

| Zone | Means |
|---|---|
| `Lobby` | standing in the hub, nothing else going on |
| `Queue` | standing on a matchmaking pad |
| `Garage` | the kart showroom is open |
| `Training` | driving in the training area |
| `Match` | racing in an instanced match |
| `Spectate` | watching someone else's match |

`ServerScriptService/Services/World/ZoneService.luau` is the **only writer** of the `Zone` player
attribute. It does not assign the zone — it *derives* it from state the rest of the server already
sets:

```
MatchId ~= ""                      -> Match
ViewMatchId ~= "" (and no MatchId) -> Spectate
InTraining == true                 -> Training
InGarage == true                   -> Garage
InQueue == true                    -> Queue
otherwise                          -> Lobby
```

Derived, not assigned, because the writers of `InTraining` / `MatchId` are spread across
TrainingService, Match, LobbySpawnService and MatchDebug. If each also had to announce a zone, any
one of them forgetting would be a silent desync. This way there is nothing to forget.

`InGarage` and `InQueue` are the two opt-in flags: the garage reports itself over the `GarageState`
remote, and LobbyQueueService stamps `InQueue` from its pad poll. Both are cleared automatically
when the player enters a zone that outranks them, so a match starting while the showroom is open
revokes the garage rather than leaving it half-torn-down.

**Training is the one exception**: the garage is also reachable from the training area (the `M`
prompt), where the player keeps their kart. Training outranks Garage, so the zone stays `Training`
and only the flag records that the showroom is up — `Zones.allowsGarage` is the predicate for
"`InGarage` may be set / may survive", and anything that must follow the showroom rather than the
zone (GarageStreaming's replication pin) reads the flag, not `Zone`. Owners registered for the
garage therefore list **both** zones (see `KartShowcaseController`), or their `exit` fires the
instant it opens in training.

Because the zone holds still there, `ZoneService.Changed` does not fire either — and that is the
event every transition reset hangs off. `ZoneService.GarageToggled` covers the gap: it fires when
`InGarage` moves and the zone does *not*, and is wired to `PlayerReset.apply` so a Giant / Mini /
cloak cast a moment before pressing `M` is cleared instead of riding into the showroom and back out
again. It deliberately does **not** run `onZoneChanged` — nobody entered or left a zone, and
clearing cooldowns on it would make opening the garage a free cooldown reset.

The same blind spot bit three separate features, so the rule is worth stating plainly: **while the
showroom is up, the zone is not the question — the flag is.** Ask `PlayerState.isShowroom()` on the
client (`PlayerState.ShowroomChanged` fires when `Changed` won't) and read `Zones.GARAGE_ATTR` on the
server. `InGameHud` gates on it, or the whole driving HUD stays dealt over the podium;
`AbilityService.tryActivate` refuses on it (`in-garage`), or a player browsing the garage is still
casting into the training area behind it.

One more thing the showroom must not do from training: **freeze the character**. The rider is already
kart-mounted, and the mount owns their WalkSpeed/JumpPower (stashed on the Humanoid — see
`DriverSeat.mountHolds`). A second freezer captures the mount's zeroes as "the original" and writes
them back after the unmount has restored the real values, which left players at WalkSpeed 0 in the
lobby with no way to recover. Anything that immobilises a character must stand down while
`DriverSeat.mountHolds(humanoid)`.

`MatchId` / `ViewMatchId` are always `""` when empty, never `nil`. Read them through
`MatchLayer.KART_ATTR` / `VIEW_ATTR`, not string literals.

**The zone trails its inputs by a frame.** Recomputation is coalesced to the end of the frame,
because a zone is derived from several attributes and callers set them one at a time —
`Match.setLayer` writes `ViewMatchId` then `MatchId`, and a synchronous recompute would see the
half-written state and announce a transition *through* `Spectate` on the way into every race (and
the mirror image on the way out, since `returnToLobby` clears them in the other order). Deferring
makes a batch of writes one transition whatever order they were made in — the same reason the zone
is derived at all: nothing for a caller to get wrong. If you need the answer in the same tick you
changed it, read the underlying attribute, not the zone.

## Client: PlayerState

`Controllers/Shared/PlayerState.luau` reads the attribute. It does not compute anything.

`isKarting()` (Training or Match) is the gate for anything that belongs to *driving* — the ability
cards, the touch pad, the race HUD. None of them may gate on kart presence alone: a kart model can
outlive the match on a client, and every one of those HUDs has at some point been left sitting over
the lobby because of it.

One trap: **`isLobby()` is the loose test** — true in `Lobby`, `Queue` *and* `Garage`, because
Queue and Garage are places you stand in the lobby world and every caller that predates them (HUD
contexts, lighting) means "not karting" by it. Use `isExactly(Zone.Lobby)` when you really mean the
bare lobby.

## Client: Transitions

`Controllers/Shared/Transitions.luau` runs every subsystem's enter/exit as one ordered pass. An
owner declares the zones it is **active** in; the module derives the calls:

```lua
Transitions.register("Garage", {
    zones = { Transitions.Zone.Garage },
    enter = function(zone, prev) end,
    exit  = function(zone, next) end,   -- `zone` is the one being left
    audit = function() return open and "showroom still open" or nil end,
})
```

- Every `exit` runs before any `enter`, so a resource is released before its successor claims it.
  CameraKit's claim stack depends on this.
- Handlers are pcall-isolated. One that throws is reported; the rest still run.
- Registering while your zone is already current runs `enter` immediately, so a later `exit` never
  fires against state that was never set up.

Use this instead of a raw `PlayerState.Changed` connection for anything that **acquires** a
resource in a zone — a camera claim, a streaming pin, cloned instances, a bound action. A plain
`Changed` connection is still fine for things that only *read* the zone.

### Leak checking

`audit` is optional and answers one question: *am I still holding anything?* Return a description
string if so, `nil` if clean.

After every transition settles (1s later, so async exits can finish unwinding), each **inactive**
owner is asked, and anything that answers non-nil is warned about by name. `Transitions.report()`
runs the same sweep on demand and returns the list.

`Transitions.exitAll()` force-exits every active owner without waiting for a zone change — for hard
resets where the zone may not move but everything holding a resource must let go.

## Registered owners

| Owner | Zones | Holds |
|---|---|---|
| `Garage` | Garage | camera claim, `ReplicationFocus` pin, cloned podium karts, `showcase` context |
| `Spectate` | Spectate | camera claim, 3 ContextActions, `spectate` context, lighting override |
| `MatchCameraScope` | Match, Spectate | retires leaked `Scope.Match` camera claims |
| `RaceSpectate` | Match, Spectate | camera claim, `spectate` context, cycle bar (legacy race path) |
| `WinnerShowcase` | Match, Spectate | render-step camera hold, frozen kart views |
| `Voting` | Match, Spectate | `vote` context, MatchBackdrop refcount |
| `RematchBar` | Match, Spectate | exclusive `results` context (blanks lobby chrome) |
| `AbilitySwitchPanel` | Training | exclusive `abilityPick` context, interaction suppression |
| `ChatGate` | Match | the chat window + input bar, restored to the state they were in — TOUCH devices only, and only while the phase is `Racing` |
| `MatchView` | Match, Spectate | **audit only** — see below |
| `InGameHud` | Training, Match | **audit only** — reports driving-HUD sections still visible outside a karting zone |
| `Menus` | Lobby, Queue, Garage, Training | every open `MenuManager` panel (see below) |
| `RequestPrompt` | Lobby, Queue, Garage, Training | the shared Accept/Decline popup — cancelled, so its sender hears a "no" |
| `LobbyEntry` | Lobby | **holds nothing** — asserts the clean-lobby baseline on the way IN (see below) |

### Menus close on the way into a race

A menu belongs to the zone it was opened in, and a match is not somewhere any of them may follow you.
Every path into one ends in the same zone change however it started — a queue launching, an accepted
1v1, a party pulled in, an admin teleport — so `UIController` closes them there and nothing that
*opens* a panel has to know about matches at all. Two triggers, because one edge is invisible to the
other:

- The `Menus` owner's `exit` covers **Training → Match/Spectate**, which no lobby-side test sees.
- `UIController`'s zone observer covers **lobby side → Training**, which is active-zone to
  active-zone for the owner and fires no exit.

Both call `MenuManager.closeAll()` — everything, not the `panel` group. A layered child (an item card,
the gift picker, the garage's stats sheet) has no group of its own, and whether it went along with the
panel underneath came down to which key `entries` happened to hand out first.

### Nothing may reopen itself after the teardown

Two panels hand each other back and forth: a button in the garage opens the shop and leaves a
breadcrumb, and the shop deep-links into the garage and leaves one of its own, so closing either
reopens the other where the player left it. Both hang off `MenuManager.observe`, which fires for
*every* close — including the `closeAll` above. So walking into training closed the pair and then one
of them immediately reopened, on the far side of the teardown, with nothing left to close it again: the
showroom built over the training area, or the shop dealt over the driving HUD.

The observer's third argument is what tells them apart. `silent` is already "a close the player did not
ask for" (a grouped peer swapping in, `closeAll`, the `Transitions` exit), so a hook that OPENS
something gates on it and drops its breadcrumb. A detour only ends when the player ends it.

Each hook asks the **zone** as well, and the two questions are not the same one. `silent` says why the
panel closed; the zone says whether the panel coming back has anywhere to land — and the hook runs a
frame later, so even a close the player made themselves can resolve somewhere the panel cannot follow
(accepting a 1v1 from inside the garage is the case that named this). The shop is lobby-side only;
the garage also belongs in Training, since the `M` prompt opens it from in there. Use the loose
`isLobby()` for both: the zone trails its inputs, so the closing panel's own zone may still be current.

### A closed panel must stay closed

Closing is only half of it. An exclusive context blanks every screen it is not told about and **hands
back exactly what it hid** when it clears — so a panel closed *while* one was up came back on, over
whatever was on screen by then, with `MenuManager` reading it as shut (which is also why its close
button did nothing: `close()` early-returns on a menu already flagged closed).

`UI.own` is the answer, and `MenuDef.roots` is how a menu declares it. Name whatever `UI` reasons about
as a **unit**: a Frame inside a container, but the ScreenGui itself for a menu that owns one — claiming
the Frame inside a screen the pass switches off whole leaves the screen unclaimed, which is the half
that gets handed back. `build` menus are claimed automatically (the manager owns their ScreenGui);
a screen that only resolves later calls `MenuManager.addRoots` when it lands. A `setOpen` menu with
neither warns about itself twenty seconds after registering.

### The enter half

Every owner above tears down what *it* holds on the way out, which is only correct when the exit
actually runs. `LobbyEntryController` is the other half: on entering the Lobby zone it retires leaked
`Scope.Match` camera claims, hands the camera back to the player if nothing has claimed it, and
re-applies the UI registry. Nothing it does is destructive to a legitimate owner — every step is
conditional on nobody claiming — so it is safe to assert on every arrival, including the one
`Transitions` performs at registration when the lobby is already the live zone.

**Respawn is an arrival too, and no zone change covers it**: same zone, brand new `Humanoid`, and a
camera still pointed at the old one shows nothing. The same controller re-asserts on `CharacterAdded`
(camera only, outside the lobby side, where a kart or spectate view legitimately owns the view).
`MenuManager` handles its own half: a respawn hands back default-enabled controls, so an open menu's
movement freeze is re-applied off the same open-set.

`MatchView` is deliberately audit-only. Its `handoff()` drops the camera with an 8-second unclaim
grace so a slow client's kart can stream in without the watchdog firing; a zone-triggered `leave()`
would pop the camera home mid-handoff. The zone signal is a safe place to *observe* it, not to tear
it down.

## UI contexts

`UI.setContext(context, active, owner)` — the owner is **required** and errors if missing. A context
stays raised until every owner releases it. This exists because `spectate` has two independent
raisers (the match and legacy race spectate controllers) and as a plain boolean whichever released
first switched it off under the other. The side benefit is that a stuck context names whoever
failed to release it, which is what `audit` reports.

## Why this exists

Before this, the client modelled three zones for seven actual states: Garage, Queue and Spectate
were all "Lobby", so nothing could fire on entering or leaving them. Each one hand-rolled its own
enter/exit and none of them cleared the others. The symptoms, all now handled by the registry:

- Opening the garage while on a queue pad let you be teleported into a match from inside the
  showroom, with `ReplicationFocus` still pinned 2000 studs away.
- A throw inside the garage's unprotected `task.spawn` leaked a `Global`-scope camera claim, which
  both pinned the camera and silenced CameraKit's watchdog for the rest of the session.
- Spectate needed three separate backstops (a zone hook, a 3Hz heartbeat, and CameraKit's watchdog)
  because nothing guaranteed its `stop()` ran.

If you find yourself adding a fourth backstop, add an `audit` instead and find out what is actually
leaking.

## Idempotency is the contract

A registered `exit` does **not** replace the module's existing trigger — the remote or poll that
already tore it down stays. The owner is a guaranteed backstop for the paths that trigger misses (a
teardown that throws, a player who left the party, a state change with no remote behind it), which
means both can fire for one logical event. Every teardown routed through `Transitions` must
therefore be a no-op on a second call. Guard on a flag; do not assume ordering.

## Adding a zone

1. Add it to `Zones.Zone` and to `ORDER` in `Zones.luau` (higher = outranks).
2. Add its input to `ZoneService.compute` — an existing attribute if one already implies it, or a
   new opt-in flag plus whatever sets it.
3. Decide whether it is `isLobbySide` and/or `isKarting`. Those two predicates are what most
   existing callers actually branch on.
4. Register the subsystems that hold resources in it with `Transitions.register`, each with an
   `audit`.
