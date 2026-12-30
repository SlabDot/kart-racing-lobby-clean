# Series matches (best of three)

A series is one match made of several rounds on **one arena**: race, result, back to the ability
picker, race again, until a side has the majority. `MatchModes.bestOf` is the whole switch — a row
with `bestOf = 3` is a best-of-three, a row without one is a single race.

**Every public mode is ONE race to a lap goal, capped at 5 minutes.** The goal is the SIDE's combined
lap credit (`MatchModes` `lapGoal`): 5 solo, 12 a duo, 15 a trio; 4v4 and 5v5 have none and are pure
time races. At the cap, most laps wins, sudden death on a tie. The series machinery below is kept, but only `beginners` still uses it.

`beginners` (the tutorial) **is** a series, and it always plays all three rounds (`playAllRounds`): a
2-0 would skip round three's lesson and its `Round3` funnel step.

    { id = "beginners", ..., duration = 105, bestOf = 3, playAllRounds = true }

`duration` is the ROUND's clock, and with no `lapGoal` it is the whole round: a round runs its full
length and goes to whoever has the most laps at the buzzer (one point), with
`RoundConfig.SeriesOvertimeDuration` of sudden death on a level one.

**RACE POINT**: when a side is one round from the match, `SeriesTop` letters `RACE POINT!` in the clock
slot (and the rule line, if the art has one) outside the racing itself. There is no banner art for it.

A `lapGoal` ends a round early instead — tried at 3, a good driver banked it in about a minute, which
made a best-of-three SHORTER than the single race it was built out of. No SERIES sets one.

Karts carry `SideLapGoal` + `SideLaps` (what the big counter and the `SpeedBar` race toward) and
`LapGoal` as the racer's share, `ceil(goal / teamSize)` — what the bot/catch-up late fade and Tab read.

## What repeats and what doesn't

`Match.run` wraps Selection → Countdown → Racing → result in a loop. Everything a match does **once**
is gated on `roundNo() == 1`:

| Once per match | Once per round |
| --- | --- |
| map vote, arena load, `MapLoaded` gate | Selection (`SeriesReselect`, on its own shorter clock) |
| ban vote, duo seat pick | the 3-2-1 |
| stowing bodies, the first grid spawn | a fresh `LapTracker` |
| the death-respawn connections | the grid re-placed (`prepareRound`) |
| the flag marshal (a 4.5s ceremony) | |
| `RaceVolts.beginRace` (the track allowance is per MATCH) | |
| the funnel steps, the payout, the podium | |

Between rounds nobody is handed a body back and nothing is streamed again: `prepareRound` respawns
each player's kart on the pad they started the match on, re-parks the AI on theirs with
`BotDriver.parkAt`, sweeps ability effects and clears the seat badges. That is why a later round
costs a countdown instead of a loading screen.

**The re-grid runs after the Selection packet, never before it.** That packet is what swings the
camera off the kart and onto the grid, so the karts are put back while the view is already looking at
where they are going; moved first, the player watches their own kart teleport.

## The round break is not a phase

It used to be `PostRace`, and that packet tells every client the race is over — the whole in-game HUD
retracted, so the point landed on an empty screen. The break is the RACING phase with the karts
locked: the new score rides its own `SeriesScore` remote, nothing on screen moves, and the +1 has
something to land on. Only the last round ends in a real `PostRace`.

## Who won

`Series` (`Round/Match/Series.luau`) holds the count. A round goes to the side that would have won it
as a one-race match — the lap goal, sudden death, the walkover, else `scoredWinnerTeam` — and the
series to the first side with `winsNeeded` of them (2 of 3). The round is banked and the counter
advanced BEFORE asking whether the series is over, or a drawn third round starts a fourth.

Only the deciding round pays out, and it runs the ordinary result path (payout, banner, podium, the
rematch offer). Every round before it gets `showRoundResult`: the point on the plate, the score in
chat, and back to the picker. No banner — VICTORY belongs to the match, and borrowing it three times
read as the whole thing ending three times. No podium and no Leave either: `onWinScreen()` is false
mid-series, so walking out is still a forfeit.

## What the client is told

Three channels, because a racer and a watcher hear different things:

- `data.series` + `data.lapGoal` ride **every** phase packet, so a resync replays them with the phase.
- `SeriesScore` carries the new score and the `roundWinner` at the break, to racers and watchers both.
- the **scene folder** carries `SeriesRound` / `SeriesRounds` / `SeriesNeeded` / `SeriesOver` /
  `SeriesLapGoal` / `SeriesWins<side>`. Mid-match phase packets are participant-only, so this is the
  only channel a spectator has — `SeriesTop.syncFromScene` rebuilds the whole plate from it.

Every kart carries `LapGoal` (turns the lap counter into "1/3 Laps" via `LapDisplay.counter`) and
**`SideId`** — the numeric side. `TeamId` cannot do that job: it is collapsed to `"FFA"` for any
all-singleton roster, a 1v1 included, so the tag cannot tell side 1 from side 2 in exactly the mode
the plate is drawn for.

## The plate (`MatchTop.Inset.Top`)

Driven by `InGameHud/SeriesTop`, a pure helper mounted by `RaceInfo`, dealt as an InGameHud section
gated on `RaceInfo.seriesWanted`. While it is up, `RaceInfoHud`'s lap and timer stand down (it keeps
`Overtime` and the admin warning) and the mini leaderboard is off entirely — the plate is the board.

| Element | Shows |
| --- | --- |
Every element lives under `Top.Main`. Blue is always the VIEWER's side (`displaySide`).

| Element | Shows |
| --- | --- |
| `PointsBlue` / `PointsRed` | points (rounds) won |
| `LapsBlue` / `LapsRed` | the side's total laps this round (what the round is won on) |
| `Countdown` | 3-2-1, then the round clock; `RACE POINT!` outside the racing when a side is one round away |
| `PlayersBlue` / `PlayersRed` | authored `PlayerHolder` slots (`Avatar`, `Placement`, optional `Disconnected`), filled in standings order, spares hidden |
| `FirstWins` | optional rule line; the current art has none |

The old `Top.Players` row (`Team1/2/3` prefabs) is retired and forced hidden at mount. A point landing
punches its number, flashes it gold and floats a `+1` off the plate, on a RISE only.

## Two sides is the ceiling

There are two columns and two score labels, so `1v1v1` and `2v2v2` still run a series but the third
side is not drawn. It needs a `PointsYellow` / `LapsYellow` / `PlayersYellow` set in the art.

## Payouts have not been rescaled

A match still pays once, and it is now two or three rounds long. `Rewards.Modes` was written when a
match was one race, so every row currently buys roughly triple the racing for the same Volts. Doubling
the rates is a one-line-per-row change in that file and an economy decision, not a mechanical one.

## Adding a mode

A row in `MatchModes.List`, a row in `Rewards.Modes`, and an authored tile named after the id
(`1v1` → `1v1Button`) — or point the row's `tile` at a tile that already exists. With no tile the mode
is config-only and never shows in the Play menu; `/matchmaking <id>` runs it either way.

**Two rows must never name the same tile.** `bindModeTiles` connects `Activated` per row, so a shared
tile would queue both modes on one press.
