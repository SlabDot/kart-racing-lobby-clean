# Analytics and funnels

What the game measures, where each step is logged, and the rules you have to respect when adding
one. Read this before adding any `Analytics.*` call.

## The three pieces

| Piece | Where | Job |
|---|---|---|
| `Config/AnalyticsConfig.luau` | shared | Declares every funnel, its ordered steps, the field whitelist, and which steps a client may report. **Step numbers exist only here.** |
| `Services/Core/Analytics.luau` | server | The only thing that talks to Roblox's `AnalyticsService`. Sink-agnostic: call sites name a funnel and a step. |
| `Controllers/Shared/Telemetry.luau` | client | `Telemetry.step(funnel, stepName, fields?)` for UI-only moments. Allowlisted server-side. |

Call sites never pass a step *number*. `Analytics.funnel(p, "Match", "RaceStart")` looks the number
up in the config, so the lobby place and the match place can't drift apart when a step is inserted.

## Hard constraints (Roblox's, not ours)

- **Server only, published place only.** Events are rejected from the client and in Studio.
  `Analytics` detects Studio and *prints* each step instead of sending — that print is the only way
  to verify step order during development.
- **Repeated steps are ignored but still cost rate limit.** `Analytics` dedupes per
  (player, funnel, session, step) so a re-fire is free.
- **Logging step 3 auto-completes steps 1 and 2.** A missing intermediate step is backfilled, not a
  gap. This is why a dropped step is survivable.
- **A recurring funnel needs a `funnelSessionId`; a one-time funnel must not have one.**
  `Analytics.funnel` opens a session automatically on step 1. **A step > 1 with no open session is
  silently dropped** — if you add a step to the middle of a flow, make sure something opens the
  funnel first.
- **Custom fields are capped at 8,000 unique value-combinations across the entire experience.**
  Never a userId, matchId, score or timestamp. Only closed sets: `kartId`, `mapName`, `device`,
  `currency`. `AnalyticsConfig.MaxFieldLength` drops anything suspiciously long with a warning.
- **Breakdowns are computed from step 1 only.** A dimension attached at step 4 is stored but never
  charted. `AnalyticsConfig.Fields` lists at most three per funnel, in `CustomField01..03` order.
- Ten funnels per experience, total. Eight are used.
- **A session belongs to the server that opened it.** Combined with the rule above, a funnel whose
  steps span a teleport must carry its session id in the TeleportData or everything after the hop is
  dropped. `Match` and `Tutorial` do (see `MatchLaunch.teleportData`); anything else must not span
  places. This is the single easiest way to build a funnel that silently records nothing.

## The funnels

### Session — recurring, the join→playable ladder

| # | Step | Logged at |
|---|---|---|
| 1 | `Joined` | `Analytics.bindLifecycle`, off `PlayerAdded` |
| 2 | `ProfileLoaded` | `DataService.ProfileLoaded` |
| 3 | `CharacterSpawned` | `player.CharacterAdded` |
| 4 | `ScreenLifted` | client (`ClientInit`), when `BootScreenDone` is stamped |

Every step is something that must happen before the player can do anything, so the gap between any
two is a load somebody didn't wait out. `ScreenLifted` is client-reported because the moment the boot
overlay is actually gone doesn't exist anywhere else — and that overlay holds for the whole client
boot (controllers Started **and** the authored StarterGui screens dressed), so 3→4 is the real
"waiting at a logo" number. See `docs/client-boot-and-imports.md`.

**No fields, on purpose.** The one breakdown worth having is device — a phone loads nothing like a
PC — but `DeviceType` is reported *by* the client and lands mid-boot, so at step 1 it is still
`unknown`, and breakdowns are computed from step 1 only. The device cut lives on `SessionEnd` below.

**Leaving is not a step here, and can't be.** Logging step N auto-completes 1..N-1, so a `Left` step
would backfill the whole ladder for exactly the players who quit *during* the boot — erasing the
drop-off the funnel exists to measure. It's a custom event instead.

### Onboarding — one-time, `LogOnboardingFunnelStepEvent`

| # | Step | Logged at |
|---|---|---|
| 1 | `Joined` | `Analytics:Start`, off `DataService.ProfileLoaded` |
| 2 | `ProfileLoaded` | same handler |
| 3 | `LobbySpawn` | `player.CharacterAdded` |
| 4 | `FirstMatchJoin` | `ZoneService.Changed` → `Zone.Match` while `Tutorial.Completed` is false (the tutorial race) |
| 5 | `FirstRaceFinish` | `Match.payout` |
| 6 | `FirstQueue` | `Analytics.queued`: a pad (`Zone.Queue`) or a ticket (`MatchmakingService` enqueue — Play, PLAY AGAIN) |
| 7 | `SecondMatchJoin` | `ZoneService.Changed` → `Zone.Match` once `Tutorial.Completed` |
| 8 | `SecondRaceFinish` | `Match.payout`, a finished non-tutorial race with `Races` >= 2 |
| 9–12 | `Level2` … `Level5` | `Match.payout`, on the account level-up; stops at the ranked unlock (`RankConfig.Unlock.MinLevel`) |

**The order is the race-first journey** (2026-09-26): tutorial race, then the first queue and the race
it forms. It was queue-first before, which made the tutorial's `FirstRaceFinish` backfill a
`FirstQueuePad` nobody had reached; charts before that date carry the old six-then-levels shape.

`Level2`–`Level5` live here and not in `Tutorial` because they land races or joins later, long after
the tutorial's recurring session is gone; a one-time funnel needs no session. A multi-level jump logs
each level it crossed.

Steps 1 and 2 both fire from `ProfileLoaded` on purpose: the gate is the profile's
`Onboarding.Step` high-water mark (`DataTemplate`), and before the profile exists there is nothing
to write it to, so `Analytics.onboarding` drops the step rather than re-sending it every join.

### Match — recurring, spans two places

| # | Step | Logged at |
|---|---|---|
| # | Step | Logged at |
|---|---|---|
| 1 | `Queued` | `Analytics.queued`: a pad (`Zone.Queue`) or a Play ticket (`MatchmakingService` enqueue) — **this is what opens the session** |
| 2 | `QueueFull` | `LobbyQueueService.tick` when a pad's countdown starts, or `MatchmakingService` when a ticket launches |
| 3 | `TeleportIssued` | `LobbyQueueService.launch` / `MatchmakingService.startGlobal` |
| 4 | `MatchArrived` | `MatchService.ingestTeleportData` (or the in-lobby launch, which has no teleport) |
| 5 | `MapChosen` | `Match.run`, the line both the voted and the single-candidate ballot pass through |
| 6 | `GridSelection` | the `phase()` chokepoint, `Enums.Phase.Selection` |
| 7 | `GridSpawned` | the end of `spawnGrid` |
| 8 | `MapLoaded` | the chokepoint, `Enums.Phase.Loading` |
| 9 | `CountdownStart` | the chokepoint, `Enums.Phase.Countdown` |
| 10 | `RaceStart` | the chokepoint, `Enums.Phase.Racing` |
| 11 | `RaceFinish` | the payout loop, per player |
| 12 | `ResultsSeen` | the chokepoint, `Enums.Phase.PostRace` |
| 13 | `RematchOffered` | `RematchService.offer`, called from the chokepoint at `Enums.Phase.PostRace` |
| 14 | `Requeued` | `RematchService` relaunch or requeue — they went again |

13–14 sit past the finish deliberately: nothing after them can backfill them, which is the only way
an optional action reports honestly. This is also why 13 is logged from the PostRace phase and not
from `RematchService.open` — that runs at *launch*, so the step landed ahead of 5–12 and marked the
whole middle of the funnel complete for every match played. The mid-race optional ones are custom events for the same
reason — `MatchFirstLap` (this is a *time* race, so a player who never moves still reaches the
results screen), `MatchLoadoutLocked` (selection times out on its own).

`Voting` is **not** a step: a single-candidate ballot skips the phase, so it would read as complete
for those matches regardless. `MapChosen` covers both branches instead.

`QueueFull` used to fire only for a full house, so every party that started early by all pressing
Start skipped it and read as a drop-off on the way to a race they did play.

**The session id crosses the teleport.** The lobby writes `funnelSessions = { [tostring(userId)] =
sessionId }` into `TeleportData`; `MatchService.ingestTeleportData` re-adopts it with
`Analytics.beginSession(player, "Match", carried)`. String keys because `TeleportData` is
JSON-serialised. Without this the funnel breaks in half at exactly the drop-off worth measuring.

Most of the middle is logged from `Match.luau` via its `FUNNEL_STEP_BY_PHASE` mapping — adding a
phase-aligned step is one line there, and the enum key must exist or the table build throws on a nil
index. The second logger, the reserved-match-server `RoundService`, was deleted with that path.

**The Play button opens a session too** (step 1 was pad-only as `QueuePad` until 2026-09-26, so every
Play-menu race backfilled it). Duels and a rematch relaunch still skip it, and the tutorial race opens
no Match session at all (`MatchLaunch`): it has its own funnel. A rematch also re-enters `MatchArrived` on
the *same* session, so a rematch chain collapses into one funnel run rather than counting as two
races. Both are known gaps, not bugs to be surprised by.

Stepping on and off a pad opens a fresh session each time. That is intentional — a session that
never gets past step 1 is a real "looked at the queue and walked away" datapoint.

**`MatchField` — who the race was actually against.** The funnel cannot answer it: its three
dimensions are spent on `device` / `teamSize` / `mapName`, and `RaceFinished`’s on map / kart / won,
so a race against three bots and a race against three people were the same row in every report. The
custom event fills that gap, from `Match.luau`:

| | |
| --- | --- |
| value | humans on the grid at the lights |
| field 1 | `modeId` |
| field 2 | `humans` (no fill) / `mixed` (people **and** bots) / `solo-bots` (one human) |
| field 3 | `start` (lights) / `finish` (flag) |

Both ends carry the SAME label, latched at the lights: by the flag the quitters are gone, and a 1v1
whose opponent left would otherwise report as an AI grid it never was. So `finish ÷ start` per label
is finish rate by kind of field — whether a bot grid is a race people stay in.

Fired where the grid is REAL (the Racing phase), not at the launch line, and once per match: a
cross-server launch sends each server only its own share of the roster, so composition measured there
would read `solo-bots` on every server that contributed one player. Overtime re-enters Racing and is
latched out. A match that dies before the lights is counted by the funnel only.

### Purchase — recurring, Robux and Volts in one funnel

| # | Step | Logged at |
|---|---|---|
| 1 | `ShopOpened` | client (`LobbyUIController`), **and** server-side on garage open |
| 2 | `ItemViewed` | client, shop tile click |
| 3 | `PromptShown` | `MonetizationService` request handlers; every Volts buy path |
| 4 | `PaymentFinished` | `PromptGamePassPurchaseFinished` / `PromptProductPurchaseFinished`; immediate for Volts |
| 5 | `ItemGranted` | `ProcessReceipt` / gamepass award; immediate for Volts |

Robux and Volts share the funnel and are told apart by the `currency` field, so the two are
directly comparable.

Opening the **garage** also opens a Purchase session (`Analytics.luau`, on the `InGarage`
attribute). Without that, every kart / skin / ability purchase would land on step 3 of a funnel
nobody opened and be dropped for having no session. The garage is a shop.

Two honest caveats:
- A Volts purchase runs steps 3→5 in the same frame, so its 3→5 conversion is always 100%. The
  interesting drop-off for Volts is 1→3 (opened the shop, didn't buy).
- Breakdowns come from step 1, and step 1 (`ShopOpened`) carries no fields. To compare items you
  want the **economy** events below, not the funnel.

### Garage and Crate — recurring

`Garage`: `GarageOpened` (the `InGarage` attribute, **not** the zone — the garage is also reachable
from training, where `Training` outranks `Garage` and the zone never changes, see
`docs/zones-and-transitions.md`) → `KartSelected` / `SkinPreviewed` (client) → `PurchasePrompted` →
`Equipped` (`KartShopService`).

`Crate`: `CrateObtained` (`InventoryService:AddItem`, when the item is a crate) → `OpenPressed` →
`RewardShown` (both in `OpenCrate`). Crates persist across sessions, so `OpenCrate` opens a session
itself when step 1 never fired on this server — otherwise opening yesterday's crate reported nothing.

### Tutorial and LobbyGuide — recurring, the first race and what follows it

`Tutorial`: `Offered` → `Launched` (both on the hub, `TutorialService`) → `Arrived` → `Started` →
`Countdown` → `MapLoaded` → `Lights` → `Round1` → `FirstMove` → `FirstLap` → `Lesson2Cued` →
`Lesson3Cued` → `LessonsDone` → `RaceEnded` → `ResultsShown` → `Finished` (all wherever the race runs).
`Round1` is the green light, `LessonNCued` the card being shown (answering it is the
`TutorialLessonTaught` event). The tutorial became one race on 2026-09-26 and lost its four
between-round steps, which renumbered everything after `FirstLap`. It **spans two places** whenever `MatchmakingConfig.MatchPlaceId` is armed,
so its session id rides the teleport in `tutorialSessions` — see the constraint above; without that
the last seven steps recorded nothing. `FirstMove` is the one that catches a player who never found
the accelerator.

`TeleportIssued` sat between `Launched` and `Arrived` until 2026-09-04 and reported 100.00% of runs:
the tutorial does not travel (`TutorialPlaceId` is 0), so its match answers inside `MatchLaunch.start`
and all three steps fired in one breath. What it was really for — telling a refused launch apart from
one that never landed — is the `TutorialLaunchRefused` custom event now, which only the failures log.

`LobbyGuide`: `Greeted` → `Returned` → `Bought` → `Queued` → `Raced` → `SprayBought` → `Wore` → `Left`
(`LobbyGuideService.LADDER`), the beats after the first race. `Greeted` is the guide opening on join,
`Returned` the shelf arrow actually going up in the lobby after the first race, `Raced` the race after
the purchase finishing (which unlocks the spray). Every rung is something the player did, so the gap
before each one means one thing. Deliberately **not** more `Tutorial` steps: those beats run after a round trip, so
they would have needed a session opened on a server the player has since left. Starting at step 1
opens one where they actually are. `LobbyGuideService` also calls `beginSession` up front, since a
player who already owns Mini Mode enters on the queue beat.

`Merchant` and `Queue` — the two arrows GOING UP — were steps here until 2026-08-19 and reported
100.00% for their whole life: the guide raises the merchant arrow in the same tick as `Returned` and
the queue arrow in the same tick as `Bought`, so neither could ever differ from the step before it.
Charts before that date carry the old five-step shape.

**A run is an OFFER, not a player.** A session that ends with beats still owed leaves them owed, so the
same player can open up to
`LobbyGuideConfig.MaxSessions` runs of this funnel on separate joins — each with its own session id and
its own `Returned`. Read step 2 as "of the times we asked, how often did they buy"; for "how many
players own Mini Mode", read ownership.

What the beats cannot get done is a custom event, so the population is countable without inventing a
step Roblox would backfill: `GuideLeft` (they left mid-beat; beside it a name-free `warn`, or an `error` row when
they left having bought nothing — both name-free `warn`s, so the log view can collapse them into a
count). The abandon was an `error` row until 2026-09-08; a funnel report ranking above every real
fault in the log view was not worth the extra weight, and a warn tallies identically.

See `docs/tutorial.md` for what each step means and where it drops.

## Economy events

Every Volts source and sink logs `LogEconomyEvent` **next to** the `DataService:Increment(player,
"Coins", …)` that moves the money:

```lua
DataService:Increment(player, "Coins", -price)
Analytics.spentVolts(player, price, AnalyticsConfig.Transaction.KartPurchase, kartId)
```

`spentVolts` / `earnedVolts` read the balance back off the profile for you. Transaction types come
from the closed `AnalyticsConfig.Transaction` vocabulary — don't pass a bare string.

Volts sources: `RacePayout` + `FinishBonus` (`Match.payout`), `LevelUp` (account) and `KartLevelUp` (`KartProgress.accrue`),
`QuestReward`, `ItemSold` (sold back to the shop), `ItemUsed` (consumable cashed in),
`DuplicateRefund` (a crate roll that couldn't be granted), `ProductPurchase`, `GamepassAward`,
`VoltPickup` (a bolt off the road, including the finale drop — capped per race by `RaceVolts`),
`LapReward` / `OvertimeReward` (`RaceVolts`), `CratePayout`,
`CodeReward`, `SocialReward`, `AdminGrant` (`/give volts` and the panel), `GuideTopUp` (the
lobby guide's merchant-beat float).
Volts sinks: `ShopPurchase`, `KartPurchase`, `SkinPurchase`, `AbilityPurchase`, `AdminGrant` (a take).

`AnalyticsConfig.UncreditedTransactions` is the set the earn/spend **dailies** skip: a quest payout
(which would let an earn quest finish itself), an admin mint, the guide top-up. They are still full
ledger events — the exclusion is about quest progress, not about logging.
Robux sinks: `ProductPurchase` (priced off the receipt), `GamepassPurchase` (priced off a cached
`GetProductInfo`, since a gamepass callback carries no price — attributed to the **purchaser**, so a
gift bills the gifter).

Two rules the race payout has to keep:

- **One increment, two events.** The finish bonus is logged separately from the placement pay so the
  dashboard can tell participation inflow from podium inflow; the profile is still incremented once,
  and both events report the same ending balance.
- **The two payout paths must log identically** — same transaction types, no sku, and the same two
  custom fields (map name, then `vip`/`std` for the `Rewards.VipPayoutMultiplier` tier). A sku on one
  side and not the other splits one source across two dashboard buckets.

This is deliberately **not** a generic hook on `DataService:Increment`. A generic hook can't name
the reason for the transaction, and the reason is the entire value of the event.

## The five resources

The Economy dashboard holds **five currencies-or-resources and no more**, and all five are spoken
for. `AnalyticsConfig.RESOURCE_BUDGET` records that; a sixth does not error, it simply never charts.

| Resource | Logged by | A Source is | A Sink is |
|---|---|---|---|
| `Volts` | `Analytics.spentVolts` / `.earnedVolts` | a payout, a crate, a code | a shop purchase |
| `Robux` | `MonetizationService` | — | a product or gamepass |
| `Karts` | `Analytics.reward` | a kart, paint or model skin granted | an admin revoke |
| `Abilities` | `Analytics.reward` | an ability or ability skin granted | an admin revoke |
| `Trophies` | `RankService.trophyFlow` | a ranked win | a ranked loss, the season reset |

`CatalogKinds.Resource` maps a `RewardKind` onto one of the last three. **A kart and its two skin
economies are one resource**, and an ability and its skins another, because that is how a player
shops — and because five slots do not stretch to one per kind. Nothing is lost by the fold: the
dashboard breaks its sources-and-sinks table down by `itemSku`, which stays the bare item id, so
`Kart3` and `Rocket` are still their own rows and still rank against each other.

`endingBalance` is what makes this worth doing. It drives the *average balance* chart, split payers
vs non-payers — the honest answer to "how many karts does a player actually own", and the one thing
a grant COUNT can never tell you. `Analytics.reward` reads it straight off the profile, so **every
grant path must log after its ownership write**, not before. The three Volts buy paths in
`KartShopService` used to log first and were moved for exactly this.

`Trophies` is a currency in everything but name: it goes up and down, it has a balance, and the
question asked of it ("what does a win actually pay, and at which tier") is an economy question. The
tier is the `itemSku`, and it is the tier the player **raced at**, not the one they landed in — a
promotion would otherwise credit the gain to the tier above it.

## Rewards and progression

`LogEconomyEvent` also speaks **resources**, not only currency, so an item grant is logged twice: as
the economy event above (the holdings it moved) and as the custom event below (the grant itself).
Both take their dimensions from closed sets in `AnalyticsConfig`.

| Call | Event | Fires on |
|---|---|---|
| `Analytics.reward(p, kind, id, source)` | `Reward` | any grant: kart, kart paint, model skin, ability, ability skin, item |
| `Analytics.levelUp(p, scope, level, id?)` | `LevelUp` / `KartLevelUp` | an account level (`LevelUp`) or a kart level (`KartLevelUp`); the event's *value* is the new level |
| *(internal)* | `SessionEnd` | `PlayerRemoving` — one per real departure |

`SessionEnd`'s **value is whole minutes connected**, so the dashboard's average is the average session
length. Its three dimensions are `stage`, `matches` (races finished **this session**, bucketed
`0/1/2/3-5/6-10/11+` by `AnalyticsConfig.countBucket`), and `device`. Together they answer the two
questions a raw leave count can't: *where did they quit*, and *how many races is one sitting worth*.

**`stage` is two halves of one axis** (`AnalyticsConfig.leavePlace`). Until the boot finishes it is the
furthest `Session` step reached — `Connecting` for someone gone before step 1, then `Joined`,
`ProfileLoaded`, `CharacterSpawned`. That half is unchanged and still measures *did they wait out the
load*.

Once `ScreenLifted` lands, every player reports that same furthest step for the rest of the session, so
past it the value becomes **where they were standing** instead: the zone attribute (`Lobby`, `Queue`,
`Garage`, `Training`, `Spectate`), or in a match that match's live phase, prefixed — `Race:Selection`,
`Race:Loading`, `Race:Countdown`, `Race:Racing`, **`Race:PostRace`** (the win screen). `Unknown` is a
player with no zone at all.

Both halves are read at `PlayerRemoving` off state other services already own, so there is no call site
to keep in sync and nothing to add when a new screen ships. The prefix is not decoration: a match's
`Loading` phase is a map load and means nothing like the boot's, and two values of one dimension may
not share a name.

**It says where, never why.** `PlayerRemoving` fires identically for a quit, a crash, an app switch and
a dropped connection, and Roblox exposes nothing that tells them apart — so a spike at one stage is a
place to go and look, not a verdict.

The match count is bumped by `Analytics.matchPlayed(p)`, called next to the `Races` increment in
`Match.payout` — per session, since the profile already holds the lifetime total.

**A teleport is not a departure.** `Analytics.markTeleport(p)` is called immediately before every
server-issued `TeleportAsync` (`MatchLaunch` out to a match or the tutorial hub, `MatchHost` back
home), and a marked player logs no `SessionEnd`. Without it the queue reads as the biggest exit in the
game. Mark **before** the call, never after: `TeleportAsync` can fire `PlayerRemoving` here before it
returns. Buckets are a hard rule, not a style choice — the 8,000-unique-combination cap is
experience-wide, and one unbucketed integer crossed with two other fields eats the whole budget.

`RewardKind` names what arrived, `RewardSource` names where it came from — `purchase`, `crate`,
`quest`, `admin`, `gift`, `duel`, `innate`, `code`, `social`. A purchased item logs **both**: the
economy event for the Volts leaving and the reward event for the item arriving, so item inflow and
currency outflow can be reconciled.

`Grants.apply` runs one grant table for a product, a wheel, a code, a quest and the TV reward alike,
so it does not take a source — it derives one from the `transaction` the caller already names, via
`AnalyticsConfig.SourceOfTransaction`. **A new payout path adds a `Transaction` row and, unless it
really is a purchase, a row in that map.** Miss the second and the path defaults to `purchase`, which
is how a wheel drop becomes indistinguishable from a shop sale.

The grant functions (`KartShopService.GrantSkin` / `GrantModelSkin`,
`AbilitySkinService.GrantAbilitySkin`, `InventoryService:AddItem`) take `source` as their last
argument and log it themselves. **Add the argument at the call site rather than logging next to the
call** — a grant path that forgets defaults to `crate` and quietly misattributes itself.

`LevelUp` fires on the level, not on the payout — logging it separately is what makes a level-up
visible even when no Volts moved with it. The account and kart scopes are **separate events**, and
feed separate quest stats (`playerlevels` / `levels`): one number summing both reads as neither.

Deliberately not logged: the `KartDevMode` / `AbilityDevMode` bulk top-ups. They grant the entire
catalog on join, which would be ~70 events per player per join and would swamp the rate limit for
data that describes a testing flag, not a player.

Crate opens stay on the `Crate` funnel; what the crate *paid out* is a `Reward` with
`source = crate`.

## Profile counters that back the ledger

`RobuxSpent` (lifetime Robux, both purchase paths) and `Laps` (lifetime laps, feeds the "Most Laps"
leaderboard) are incremented alongside the events above. Both were declared in `DataTemplate` and
never written before — if you add a stat there, wire the increment in the same change.

## A step must be a gate, not an achievement

Roblox **auto-completes earlier steps when a later one lands**. So a step that a player can skip while
still reaching the end is marked done for all of them, and reports ~100% forever. `Tutorial` shipped
with `AbilityUsed` and `Shielded` sitting before `Finished` and both read as universal — nobody had
done anything wrong, the steps just could not mean what they looked like.

The test before adding one: **can a player reach the LAST step of this funnel without doing this?**
If yes it is an `Analytics.custom` event, not a step. Ordering follows from the same rule — steps go
in the order they must happen, so a late one backfilling the early ones is always telling the truth.

Winning the first race is the worked example: every tutorial racer reaches `Finished` whether they
won or came last, so the outcome is a custom event — `TutorialResult`, value 1/0, with `won`/`lost`
and the finishing position as fields. `Match.payout` raises it through `TutorialService.recordResult`,
which also parks it on the profile (`Tutorial.Result`, `Tutorial.Wins`) so a later session can read
how a player's first race actually went — `Tutorial.Completed` only says they were there.

The outcome also rides `Finished` as a `result` **field**, which is the way to read a result off a
funnel without inventing a step for it: a field splits the step's population, where a step would have
claimed a gate that isn't one. Since 2026-09-08 that field reads `won` for every first race that
reaches payout — `Match.payout` pins the winning side to the tutorial player's team (see
`docs/tutorial-design.md`), so `lost` now means only that the race never paid out.

## Adding a step

1. Add the step name to the funnel's `steps` array in `AnalyticsConfig`, **in position**. Inserting
   in the middle renumbers later steps — that is fine going forward, but the dashboard will show
   the new numbering against old data, so prefer appending.
2. Call `Analytics.funnel(player, "<Funnel>", "<StepName>", fields?)` at the authoritative server
   chokepoint.
3. If the moment is client-only, add it to `AnalyticsConfig.ClientSteps` and call
   `Telemetry.step` from the controller. **Never** allowlist a step that implies a purchase, a
   reward, or a race result — a client that can report those can inflate them.
4. If the step needs a new breakdown dimension, add it to `AnalyticsConfig.Fields` for that funnel
   (max three) and make sure it is attached at **step 1**, or it won't chart.

A typo in a funnel or step name **errors at the call site** rather than silently vanishing. That is
deliberate: a funnel that quietly stops recording is worse than a stack trace.

## Verifying

In Studio, everything prints instead of sending:

```
[Analytics] Match 1/8 Queued (Player1)
[Analytics] Match 2/8 QueueFull (Player1)
[Analytics] economy Sink 300 Volts KartPurchase (Player1)
```

Drive the loop and check the sequence is in order with no duplicates. Live, the funnels appear on
the Creator Hub Analytics page; step-1 counts show up within roughly a day. There is no way to see
them sooner, and no way to see them from Studio at all.
