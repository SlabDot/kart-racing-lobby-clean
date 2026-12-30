# Reserved match servers

**On by default.** `MatchmakingConfig.MatchesTravel` arms the whole path; nothing else changes.
With it on, a match reserves a server of `MatchTargetPlaceId()` — this place unless `MatchPlaceId`
names another — and the party teleports in. Turn it off and every match runs in-lobby on a
`MatchManager` arena slot instead.

It is also the switch the cross-server queue depends on: `GlobalQueue` can only match players from
different lobby servers if there is somewhere neither of them is to send them. See `docs/scale.md`.

## What a match server actually is

Not a separate game mode — the *same* `MatchManager` match, hosted on a server with one party on it.
The old `Services/Round/MatchPlace` round loop was deleted and does **not** need restoring, because:

- `MatchManager` and `Match` are not `MatchOnly`, so they already load and run on a reserved server.
- The `MatchOnly` gate only *removes* modules on a **lobby** server. A reserved server loads the full
  stack — DataService, KartService, MapService, BotDriver, everything a match needs.
- `MatchService` already ingested the party's teams and mode off TeleportData.

So the only genuinely new piece is `MatchHost`: wait for the party, call `MatchManager:Begin`, and
hand the server to them as their own hub afterwards.

## The flow

1. A queue forms a party. `MatchLaunch.destination()` returns `Teleport`.
2. `MatchLaunch` reserves a server of `MatchPlaceId` and teleports the party with the plan in
   TeleportData: `teams`, `mode`, `teamSize`, `expectedUserIds`, `funnelSessions`, **`bots` +
   `botTeamIds`**, `mapName` + `mapBallot`, `parties`, and `homePlaceId`. The AI fill travels, so a queue that
   timed out short-handed races the shape it promised instead of arriving as a 1v0. So does the map:
   without it the hosted match builds its own random ballot, which is how a first race — configured
   to pin `Desert` and skip the vote — arrived on a random track behind a vote screen.
3. `MatchService.ingestTeleportData` parses it on the far side (bots are taken **only** with their
   team tags — a count alone would put every bot on FFA and quietly turn a 2v2 into a free-for-all).
4. `MatchHost` waits up to `ArrivalTimeout` for the roster, starting the instant the last one lands,
   then hands the party to `MatchManager:Begin`.
5. When nothing has been running for `IdleReturnSeconds` — and only if `RematchService.pending()`
   says a rematch is on its way; without one the wait is `NO_REMATCH_IDLE_RETURN` (3s), since the
   vote was settled during teardown — `MatchService:HostedMatchDone()` releases the lobby and the
   party keeps the server (below). A tutorial is the one match that still goes home: the plan's `homePlaceId` (where the launch came
   from), falling back to `HomePlaceId()`. The plan wins because the config answer ends at
   `game.PlaceId`, and on the **tutorial place** that is the tutorial place — a finished first race
   went to another tutorial server, where nothing queues and nothing would ever move them on. The
   return trip carries `parties` again, for the same reason it went out.

## Arriving

A party lands on a server whose lobby they cannot use, seconds before a race. The boot screen covers
the whole of it: it holds until `Match` stamps `MatchPhase`, and the map vote opens under it and is
revealed by its fade. See **The boot screen** in `docs/loading.md` for the two attributes and for why
`ClientBootDone` is reported off `ClientBootReady` here — the host waits for the clients, so the
clients must not wait for the host.

The wait is narrated on `MatchArrivalStatus` — "Waiting for players (2/4)… 12s", then "Getting
everyone ready…", then "Starting the match…" — which is also the heartbeat that keeps the screen up:
a host still posting it holds the cover, one that has gone quiet loses it. And the party is planted
where they land (walk speed 0 until `MatchManager:Begin`), with `TrainingService` refusing the pad on a
reserved server outright: this server ships the whole lobby build, and a player standing in the
training area when the grid is built is a racer the round never gets.

**`parties` is how a party survives the round trip.** A party only ever lives in one server's memory
(`PartyService`), so travelling used to disband it: every member left, `PlayerRemoving` ran `leave()`,
and they came home strangers. `PartyService.TravelSnapshot` writes each travelling roster into the
plan, and the far side rebuilds a party only from the arrivals whose copies AGREE — one player's
TeleportData can never invent a party around someone whose own copy says otherwise. A member who
lands late joins the party the others already rebuilt; the claim is kept for two minutes for that.

## When a launch fails

`ReserveServer` and `TeleportAsync` are each retried (`ATTEMPTS`, `RETRY_GAP`). Throughout,
`MatchLaunch` fires `MatchLaunchStatus` to the party — `launching` / `retrying` / `fallback` /
`failed` — and `TeleportScreen` holds the boot loading screen over the whole round trip, so a
teleport in flight is never an unresponsive lobby. The same art is handed to Roblox as the teleport
GUI (`SetTeleportGui`), so the trip itself doesn't drop to the default blue screen either.

If the trip is genuinely impossible the party still races: `MatchLaunch` falls back to an in-lobby
arena and reports `done(true, "ran-here")` (callers that care where the match runs must check that
reason rather than re-asking `destination()`). Only a refused fallback is a real failure. Either way
the reason is logged and an `Analytics.custom("TeleportFailed", …)` event carries `reason`, place id
and mode — the funnel side of it is the drop between `TeleportIssued` and `MatchArrived`, since a
failure is not a step a healthy run passes through.

## Three things only a match server needs

- **Arrival.** A teleport is neither instant nor guaranteed. `MatchHost` races with whoever made it
  rather than stranding them, and logs who never showed.
- **The handover.** Nothing else would ever say the hosted match is finished.
  `MatchHost.sendHome` is still there for the exceptions (a tutorial, a refused `Begin`, a host that
  errored) and is retried, because a failed return leaves someone on a live server with no way off it.
- **Stragglers.** Anyone landing after the grid is built (a late-resolving teleport, someone
  following a friend into the instance) is on the wrong server and goes home — until the handover,
  after which this is a lobby and a joiner is just a joiner.

The idle window is deliberately longer than the win screen so a **rematch relaunches here** instead
of bouncing the party out and back: `RematchService` passes `runHere`, and `MatchLaunch.destination()`
answers `Lobby` for anything launched while `MatchHost.hosting()` is still true — without that every
rematch would reserve a fresh server and the one being stood on would empty and die.

## The party keeps the server

**A finished match sends nobody home.** Home is a *public* instance of this place, chosen per player,
so the trip back split up the very party the cross-server queue had gathered out of several lobbies —
two people who queued ranked together landed on different servers. A reserved instance ships the whole
lobby build, so the server they are already standing on together is the better lobby.

**Everything runs from boot, on every server.** There is no switching a match server into a hub
half-way through a session, and nothing to race: the pads (`LobbyQueueService`), the Play menu queue
(`MatchmakingService`, local *and* cross-server), duels, training and the whole lobby HUD start here
exactly as they do on a public server. The one difference is a flag:

`MatchService:HostedMatchPending()` — true from boot on a reserved server (a party is on its way),
cleared by `MatchService:HostedMatchDone()` the moment `MatchHost` puts that party on a grid, or finds
there was never one to put there (no plan arrived, nobody arrived, `Begin` refused, the host errored).
The window it covers is **landing to grid** and only that: `MatchId` is not stamped until the match
begins, so for those seconds every ordinary "are you busy" gate reads a party being assembled as free.
While it is true the lobby services refuse *players*, not themselves:

| Asked by | Refusal |
| --- | --- |
| `LobbyQueueService.padUnderPlayer` | no pad is available |
| `MatchmakingService.queueBlock` | `"match"` — they *are* in one, `MatchId` is just not stamped yet |
| `MatchmakingService.EnqueueGroup` | `false` |
| `DuelService.isFree` | `false` |
| `TrainingService.enterTraining` | refused, with the reason logged |

That is the only thing a match server ever needed protecting from: a second match formed under the one
being assembled. Once the grid exists, `MatchId` does the refusing exactly as it does on the hub — so a
player who presses **Leave** on the win screen can queue again immediately, rather than waiting out the
rest of their old match. The pad scan parks for the same window, and `AfkService` recycles idle players
off this server like any other lobby (racers are held by `heldByMatch`).

`MatchHost` keeps its own `hosting` flag for the second question — *is the hosted match still running* —
which is what stragglers are judged on, and it drops at the handover: after that a joiner is just a
joiner.

`MatchmakingConfig.IsMatchServer()` stays true for the life of the server, but `MatchLaunch.destination`
only answers `Lobby` **while `MatchHost.hosting()` is true** (plus the pending window above). It used to
answer `Lobby` for ever, and that switched the cross-server queue off on a kept server for good:
`GlobalQueue.available()` asks `destination() == Teleport`, so nothing was ever published, every press of
Play could only see the one or two people still standing here, and the search ran out into the bot fill —
45s of ranked queue for a grid of AI. Past the handover this is a lobby, so a queue formed here travels
like any other: a pad or `lobby`-channel match still runs on an arena right here, a `global` one is
claimed through `GlobalQueue` and teleports, and that server becomes the group's in turn.

Pressing **Leave** on the win screen therefore teleports nobody: `MatchManager` releases the player
into this server's lobby, which is a real one. `MatchHost.leave` only acts on a tutorial server, where
matchmaking genuinely refuses to run.

**The way out is the HUB button** (`LobbyHUD.Hub`, driven by `HubButtonController`): it is shown only
where `MatchmakingConfig.IsMatchServer()` is true — a hub already IS the place it would send anyone —
and fires `HubReturnRequest`, which `HubRemotes` answers with `MatchHost.sendHome`. A public instance
of this place, so the player rejoins the general population; the boot cover goes up on the same
`TeleportPending` attribute every other trip uses. It hides itself (and the server refuses) while the
hosted match is still landing — `MatchService` mirrors that onto `workspace.HostedMatchPending` for the
client — and mid-race the win screen's Leave is the exit instead.

## Setting it up

**Point `MatchPlaceId` at this place's own id.** A reserved instance of the same place is already a
match server (`PrivateServerId` set, no owner), it has the same lobby geometry the post-race return
spawns players into, and the trip home is a teleport to a public server of the same place — no second
place to keep in sync. A separate match place additionally needs `LobbyPlaceId` set and its own copy
of the lobby build, or the post-race return has nowhere to put anyone.

Studio can never reserve a server, so a Studio session always runs matches in-lobby whatever this
says. **The reserve + teleport half can only be tested on a published place.**

### Testing it in Studio

Two Workspace booleans stand in for the parts a hub cannot show. Set them in **Edit** mode — Play-mode
attribute writes are discarded on Stop — and turn `LogVerbose` on to see the lines below.

- `Kart_ForceMatchServer` (`/matchserver on [mode]`, read at boot, needs Stop+Play) — this session boots
  as a reserved match server: `MatchHost` hosts one match of `Kart_ForceMatchMode` (default 2v2) with
  the bot fill a short queue would have used, and hands the server to you afterwards. Watch for
  `[MatchService] the hosted match is on its grid …` when it starts and `[MatchHost] match over — the
  party keeps this server as its lobby` about 3s after it ends. `[MatchHost] (Studio) would send N
  player(s) home` must NOT appear — that is the retired trip home.
- `Kart_ForceMatchArrival` (`/matchserver arrival`, read live, no re-Play) — holds the landing-to-grid
  window for the full `ArrivalTimeout` instead of starting the instant somebody is here. That window is
  the only thing the lobby services refuse on, so it is where you check them: the boot screen counts
  down ("Waiting for players…"), the character is planted, and the Play menu, the queue board's Join
  and the training pad all say no. Clear it and the grid is built at once.

`Kart_ForceHub` is the opposite switch: a server that looks reserved (a Team Test does) behaves as a
hub. `/matchserver status` prints all three plus whether this instance is really reserved.

## Which front-end stays, which leaves

The front-end decides, not the grid:

| Launched from | Where it runs |
| --- | --- |
| Queue pads (`LobbyQueueService`) | always this server (`runHere = true`) |
| Play menu, `global` channel | reserved server, bots included |
| Play menu, `lobby` channel | this server — the player asked to stay |
| Onboarding | `OnboardingRunsHere` (false: it takes the global trip) |

Bot fill never changes the answer: `bots`/`botTeamIds` travel in the TeleportData and `MatchHost`
rebuilds the same grid on the far side. The old `BotFillRunsHere` knob, which kept queued bot matches
in the lobby, is gone — a queued match with three bots in it now reserves a server like any other.

With `MatchPlaceId = 0` (the default) or in Studio, everything still falls back to an in-lobby arena.

## What this does NOT solve

Spectating is per-server, so a lobby player cannot watch a match running on a reserved server. Party
state, the queue boards and the social panels are all lobby-server-local too. Those are the reasons
to leave this off until the lobby server is actually the bottleneck.
