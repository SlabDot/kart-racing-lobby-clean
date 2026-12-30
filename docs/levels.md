# The level ladder: what every level pays

`Config/LevelRewardConfig` is the whole table; `Economy/LevelRewardService` pays it the first time a
level is reached (claim-before-grant, keyed per level, so a race crossing three levels pays all three
and a rejoin pays none). The same rows draw the win screen's "Next Reward" slot, so anything written
here is advertised a level ahead.

**Every level pays something.** The milestones below are the named rows; every level between them is
filled by the band table, alternating wheels on even levels and Volts on odd ones. A level that paid
nothing was a level-up the win screen had to apologise for.

## Milestones

**Bold** rows are abilities. The temporary ones arrive as **tokens** (`docs/trading.md`): the clock
only starts when the player spends one, and until then it can be traded away.

| Level | Reward |
| --- | --- |
| 2 | 1 Basic Wheel |
| 3 | 100 Volts |
| 4 | 1 Basic Wheel + the Hazard spray |
| 5 | 150 Volts |
| **6** | **Rare ability, 15 min** |
| 8 | 2 Basic Wheels |
| **9** | **Rare ability, 30 min** |
| 10 | 5 Basic Wheels |
| 12 | 150 Volts |
| **13** | **Rare ability, 60 min** + 100 Volts |
| **15** | **Epic ability, 15 min** |
| **20** | 2 Basic Wheels + **Epic ability, 30 min** |
| 25 | 8 Basic Wheels |
| **27** | **Epic ability, 60 min** + 125 Volts |
| **30** | **AN ABILITY YOU'RE MISSING — PERMANENT** + 1 Exclusive Wheel + 200 Volts |
| **35** | **Legendary ability, 15 min** |
| 40 | 1 Exclusive Wheel + 250 Volts |
| **45** | **Legendary ability, 30 min** + 5 Basic Wheels + 200 Volts |
| 50 | 2 Exclusive Wheels + 300 Volts |
| **55** | **Legendary ability, 60 min** + 200 Volts |
| **60** | **AN ABILITY YOU'RE MISSING — PERMANENT** + 300 Volts |
| **65** | **Mythic ability, 15 min** + 250 Volts |
| 70 | 300 Volts |
| 75 | 3 Exclusive Wheels |
| **78** | **Mythic ability, 30 min** + 2 Basic Wheels |
| 80 | 2 Exclusive Wheels + 350 Volts |
| **90** | **AN ABILITY YOU'RE MISSING — PERMANENT** + 10 Basic Wheels + 400 Volts |
| **95** | **Mythic ability, 60 min** + 250 Volts |
| 100 | A random kart skin or ability skin + 500 Volts |

### The rental ladder

Twelve rows, and both dials climb: the TIER with the level, and the CLOCK inside each tier.

| Tier | 15 min | 30 min | 60 min |
| --- | --- | --- | --- |
| Rare | level 6 | 9 | 13 |
| Epic | 15 | 20 | 27 |
| Legendary | 35 | 45 | 55 |
| Mythic | 65 | 78 | 95 |

Which ability each row pays is rolled per player from that tier, preferring one they don't own — so
the same row means something different to everybody, and never means nothing. Mythic is the top tier
and there are only two of them, so those last three rows are the only time most players drive one.

## The levels in between

| Levels | Even level | Odd level |
| --- | --- | --- |
| up to 20 | 1 Basic Wheel | 50 Volts |
| 21–50 | 2 Basic Wheels | 75 Volts |
| 51–75 | 2 Basic Wheels | 125 Volts |
| 76–100 | 3 Basic Wheels | 200 Volts |

## What 1 → 100 is worth

| | Now | Before the cut | Before that |
| --- | --- | --- | --- |
| Volts | **8,600** | 25,550 | 8,100 |
| Basic Wheels | 110 | 110 | 77 |
| Exclusive Wheels | 9 | 9 | 7 |
| Temporary abilities, named rows | **12** | 12 | 1 (a 5-minute loan) |
| Permanent abilities | **3** (levels 30, 60, 90) | 3 | 0 |

**Plus whatever the wheels hold.** 24.5% of the Basic Wheel is now a temporary ability
(`CrateConfig`), so opening the 110 the ladder pays out is worth **another ~27 rentals on average** —
an expectation over 110 spins, not a promise: one player lands 20, another 34. Counting those, a run
from 1 to 100 is around **forty** chances to drive an ability you do not own.

## What a level COSTS

`Progression.xpToNext(L) = 250 + 30×(L-1)`, against ~100 XP for a race (15/lap × 3 + 25 finish + 50
win = 120 on a win, 70 on a loss).

**The base is the early game and the slope is the late one**, and it was the base that was wrong. At
`100` a single race was a whole level, so a first hour (~15 races) climbed **nine** rungs of the reward
ladder — the ladder paying out faster than the game could hand a player anything to want. Raised to
`250` that first hour reaches level 5. The slope moved only `25 → 30`, so the long haul stretches
without doubling.

**Level 1 is scripted, not earned.** The first race lands half way up the bar whatever it scored
(`Rewards.FirstRaceXPFill`) and the second one finishes it (`Rewards.SecondRaceFinishesLevel1`), so
level 2 always arrives on race two — which is what the tutorial's half-full bar promises. Both are
top-ups applied in `Match.payout`; a race worth more keeps its own XP. Everything from level 2 on is
the curve below.

| | Was | Now |
| --- | ---: | ---: |
| Level 1 → 2 | 1.0 race | 2 races (scripted) |
| Level 10 → 11 | 3.2 races | 5.2 races |
| Level 50 → 51 | 13.2 races | 17.2 races |
| Level 99 → 100 | 25.5 races | 31.9 races |
| **1 → 25** | 93 races (~6h) | 143 races (~10h) |
| **1 → 50** | 343 races (~23h) | 475 races (~32h) |
| **1 → 100** | 1,312 races (~88h) | 1,703 races (~114h) |

Safe for live profiles: a profile stores its level and its XP *into* that level, so raising the curve
costs a mid-level player some progress on the bar in front of them and nothing else. `ClaimedLevels`
keys the ladder per level, so nobody is paid twice or loses a reward they already took.

## Volts are anchored to what the racing paid

**A level's Volts sit near a third of what the races that earned it were worth.** That ratio is the
rule; the numbers are downstream of it. `Rewards.MaxVoltsPerRace` caps a race at 30 (realistically
~20), and `Progression.xpToNext` says a level costs `(250 + 30×(L-1)) / ~100` races — so the racing
behind one level is worth about 98 Volts at level 10 and 578 at level 90.

Tuned free of that anchor the ladder had drifted to roughly **3× the racing**: level 70 paid 1,000
Volts for a level that took ~18 races and ~365 Volts of racing, and the whole 1→100 ladder paid 25,550
against ~26,200 earned racing it. **The ladder, not the race, was the game's main Volts faucet** — and
it alone over-bought the entire Volts catalogue (every kart + every ability = 18,223) by 40%. That is
the same inversion `Rewards.LevelUpVolts` was halved twice to fix ("the first hours paid more for
existing than racing"), at 200× the scale.

### ...and no single row pays over 400

Level 100 is the one exception, at 500. **The ratio alone was not enough**, because the number a player
reads is the row in front of them, not the ladder: the first pass still had level 90 handing over 750
and level 100 handing over 1,000 — fifty races' worth in one popup, against a cheapest kart of 200.

A big milestone is made big by the **item** on it. 90 is a permanent ability plus ten wheels; 100 is a
random skin. The Volts beside those are trim, and sized like trim.

Cut 66% on 2026-09-07:

| Band | Was | Now | Racing it (new curve) | Now as % of racing |
| --- | ---: | ---: | ---: | ---: |
| 2–20 | 1,700 | 700 | 1,976 | 35% |
| 21–50 | 5,250 | 1,900 | 7,530 | 25% |
| 51–75 | 6,400 | 2,300 | 10,400 | 22% |
| 76–100 | 12,200 | 3,700 | 14,150 | 26% |
| **Total** | **25,550** | **8,600** | **34,056** | **25%** |

The slower curve does part of the work: the same rows against more racing.

The early band stays the most generous on purpose — it is the hook, and 700 Volts is small in absolute
terms (it buys two cheap abilities).

**Wheels and rentals were deliberately not touched.** Neither mints currency: the Basic Wheel's table
(`CrateConfig`) pays paints, rentals and ability skins and **no Volts at all**, so 110 of them inflate
nothing. Only the `volts` rows are the faucet, so only they were closed.

## The rules behind the numbers

- **The Exclusive Wheel is the scarce thing.** Nine across 100 levels, none before level 30, in five
  rows. It rolls ability skins that otherwise cost Robux; handing out ten in one row makes the shelf
  it came from worthless.
- **Temporary abilities are the cheap generosity.** They cost the economy nothing permanent, and an
  ability someone got to *drive* for an hour is an advert the stock shelf could never buy. That is why
  there are twelve of them and only three permanent ones.
- **30, 60 and 90 are the ones that keep.** A permanent unlock of something they don't own, drawn at
  pay time. They escalate without needing a rarity filter: by 90 the cheap abilities have been bought,
  so what's left to draw from is what's left to want. Each sits beside an ordinary grant, so a player
  who somehow owns the whole roster is still paid.
- **Level 100 cannot miss.** A skin, not wheels that roll for one: five Exclusive Wheels could still
  hand a player nothing but duplicates, and the top of the ladder has to pay.

## Changing it

Retuning the Volts means re-reading the anchor above first — a row moved on its own feel, against
nothing, is how the ladder drifted to 3× the racing in the first place. Otherwise: one row per level in
`LevelRewardConfig.Rewards`, using the shared grant vocabulary
(`ShopConfig.Grant`) — `volts`, `items`, `paints`, `rentals`, `roll`. The win screen and the ladder
UI read the same rows through `LevelRewardConfig.tilesFor`, so a new row draws itself; only a prize
the vocabulary can't name (a roll, a rental with custom wording) needs a `label` and an `image`.
