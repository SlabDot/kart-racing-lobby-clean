# Designing the first race — what works on Roblox, and why

Reference for anyone changing `TutorialConfig`. `docs/tutorial.md` is the *implementation*; this is
the reasoning behind it, so a future change argues with the reasoning rather than rediscovering it.

## The one constraint everything follows from

**The player is driving at 130+ studs/s.** That single fact rules out most of what "tutorial" usually
means. They cannot read a sentence, cannot look away from the road, and cannot pause. Every decision
below is downstream of it.

A useful test for any proposed tutorial beat: *could the player act on this without slowing down?*
If not, it belongs on the grid, at the finish, or nowhere.

## What Roblox games actually do

| Pattern | Where it's strong | Where it fails |
| --- | --- | --- |
| **Key-glyph prompt** — a button and 1–3 words | Anything action-paced. Reads in peripheral vision. | Needs the *player's own* device glyph, or it teaches the wrong button. |
| **Objective checklist** that ticks off | Gives agency; says what the session is *for*. Glanceable. | Goes stale fast if entries can't be verified by the server. |
| **Follow-the-guide** (pace car, ghost, NPC) | Teaches racing lines and timing with **no words at all**. | Needs the guide to reliably be *in front* of the player. |
| **Point at the real thing** — pulse the actual button/card | No translation step. Nothing to author. | Only works if the element is already on screen. |
| **Forced modal + dimming** | Great in menus, tycoons, lobbies. | Catastrophic mid-race. Never use it while a kart is moving. |
| **Prose banner** | Stationary moments only. | **Unreadable at speed.** This is what we removed. |
| **Voiceover** | Hands-free, no screen space. | Localisation and asset cost; most Roblox titles skip it. |

The consistent thread in polished titles: **show the thing, don't describe it**, and **time it to the
moment it becomes true** rather than front-loading a lesson block.

## How that maps onto this game

**One channel**: a **Cue** — key glyph + 1–3 words, ~4s (`[Q] to move forward`). It is the only thing
allowed on screen while racing.

- Names a **keybind action**, never a key. The client resolves it per device and re-resolves live, so
  the same cue reads `⇧` / a controller glyph / the on-screen button itself. An action with no bind on
  this device (steering on a stick) draws nothing rather than a dash.
- **Each device gets a different KIND of prompt, not a different letter.** See below — this is the
  part that was wrong for a year.

The two channels that used to sit beside it are gone. **Objectives** was a standing checklist; it is a
second thing to read on a screen whose whole rule is one instruction at a time, and its ids
(`lap`/`drift`/`abilities`) survive as analytics only. **Speak** was one sentence at the grid and the
finish; nothing ever called it.

### Teach with the field, not with text

The AI **partner** is deliberately paced to run just ahead of the player
(`BotConfig.Profiles.beginners.allyGap`), so it is a **racing line to follow** without a word being
said. That is the pattern to reach for first when adding a lesson: **can the field demonstrate it?**

**But check that the field can actually do the thing.** This page used to claim the drift cue fired
when the partner started a drift — "do what they just did" — and that it cost nothing because
`BotDriver` already stamps `Drifting`. It stamps that attribute from `BotPilot`, which pins
`out.drift = false` under the header "**BOTS DO NOT DRIFT** — deliberate, not missing: a bot mid-slide
is sideways, scrubbing speed, and as a teammate it is a racing line nobody should copy."

So the trigger could never fire and the drift hint never once appeared. Bots still do not drift — that
decision is right. **The drift lesson is gone**; the `drift` objective still ticks when it happens,
because observing is free, but nothing teaches it. The lasting lesson is the check itself: before
timing a beat off the field, confirm the field can do the thing.

## One cue, three devices, three different objects

"Resolve the glyph per device" is not enough, because on two of the three devices **a key cap is the
wrong object entirely**. What the cue draws:

| Device | What it draws | Why |
| --- | --- | --- |
| Keyboard | A key cap that presses itself (`KeyHint`) | There is no on-screen button to point at, so the key has to be drawn. |
| Gamepad | The same cap wearing the pad's **own button artwork** (`PadHint.glyphFor`) | Text cannot do this job. `ButtonR2` prints "R2" on a DualSense and **RT** on an Xbox pad; `ButtonX` prints "X" on Xbox and names **Square** on a DualSense — so a letter is not merely ugly, it is the wrong button. The engine ships the image for the pad that is actually plugged in. |
| Touch | A `Pointer` click icon **on the real on-screen control**, plus the cue's words on their own (`KeyHint.words`) | The button is already on screen. Pointing at it needs no translation step at all. |

Only the CAP is wrong on a phone — the sentence beside it is not. A cue is a glyph *and* up to three
words, and refusing the whole thing on touch left a player with a pulsing pedal and nothing saying
what it was for. So touch keeps the words and drops the cap: the pointer is the "press this", the
line is the "to do this". The words read on from a cap (`"to move forward"`), so a fragment gets the
touch verb in front of it — `TAP to move forward` — while a line already written as a sentence
(`"Use your JUMP ability!"`) keeps its own opening. An ability has no pedal to point at, so there the
words are the whole prompt beside the pulsing card.

The touch row was the bug. `Keybinds.label` answers `⊙` for any action that has a touch control — a
marker meaning "a control exists somewhere", which is not `UNBOUND`, so `KeyHint` accepted it and a
phone was shown **a keyboard cap with a dot printed on it**, miming the press of a key that is not on
the device. `KeyHint.show` now refuses on touch outright, which is what makes the caller fall through
to the pointer (`TutorialController.pointAtTouchControl` → `TouchControls.controlFor`).

The general rule this is an instance of: **a device that cannot show a prompt must refuse it, not
approximate it.** An approximation is indistinguishable from a working prompt in a log and from a
bug on screen.

### Ask the DEVICE, not the mode

`InputMode.isTouch()` is *what the player last used*; `InputMode.isTouchDevice()` is *what they are
holding*. Anything that offers a KEY must ask the second one.

The mode follows `LastInputType`, so a single keypress on a phone — or Studio's emulator, where the
kart is still driven from the keyboard — flips it to `keyboard`, and the next prompt cheerfully draws
a cap. Observed in one tutorial run:

```
[KeyHint] ability1 REFUSED: touch has no keys to draw
[KeyHint] ability2 SHOWN as E for 5s        <-- leaked
[KeyHint] ability3 REFUSED: touch has no keys to draw
```

The hardware cannot change mid-race; what the player last touched can. `isTouchDevice()` is
`TouchEnabled and not MouseEnabled` (**not** `KeyboardEnabled` — phones and the emulator both report a
keyboard), so a touchscreen laptop still correctly gets its keys. `KeyHint`, `Keybinds.slotLabel` and
the in-race card badges all gate on it.

## The ability lesson draws the key AND pulses the card

These are not the same lesson competing for the eye (rule 6 below) — they answer different questions.
The pulse says **which** ability; the cap says **which button**. A first-timer meeting the ability bar
for the first time, at 130 studs/s, reads the card art and not the small print on the corner of it.

This reverses the earlier call that the badge on the card was enough, which assumed the player already
knows to look there. Set `TutorialConfig.ShowSlotKeyCue = false` to go back to the pulse alone.

On touch there is no cap: the card **is** the button, and `AbilitySlots` already sits a `Pointer`
click icon on it. What the flag still buys there is the lesson's WORDS ("Use your JUMP ability!"),
drawn cap-less beside the pulse.

## Stage the problem, then buy time to answer it

"Trigger on the moment it becomes true" runs into a wall on a track: for two of the three abilities
that moment does not reliably arrive inside a 90s race. So the tutorial **makes** it — the partner
drops a wall across the road (Jump), an opponent fires a rocket (Shield) — which is a different thing
from front-loading a lesson: the cue still fires on a threat that genuinely exists, it just isn't
waiting for one.

The cost of a staged threat is that it lands at racing speed, where a first-timer has under a second
to find a key they have never pressed. **The answer is a slow-mo window, not an easier threat.**
Slowing the beat teaches the real thing at a readable pace; softening the threat teaches a thing that
never happens again once the tutorial ends.

Three rules it follows, each one a trap it fell into first:

- **Slow the kart, never the clock.** The render clock slews inside a ±5% warp band against the
  server, so a real `dt` scale desyncs the pose stream. `Effects.speedCap` is a fact the sim already
  applies on both ends.
- **Sound is what makes it read as time.** A capped kart alone reads as being debuffed. The pitch
  drop on the SFX bus is the cheapest half of the effect and the half that does the work — the grade
  is dressing, and is dropped entirely under `PerfMode`.
- **It ends on the keystroke, not on its timer.** Time coming back the instant they press is the
  payoff. It is also load bearing: a jump taken under a cap lands short of the wall it was meant to
  clear.

## Rules for adding a beat

1. **Trigger on the moment it becomes true**, never on a timer. A cue about a thing that hasn't
   happened is noise the player learns to ignore.
2. **A few words**, in `Cue.text`, and they read ON from the key: "[Q] **to move forward**". They
   never name the key — the cap does that, per device. If it needs a sentence, it is the wrong cue.

   Ability lessons used to carry **no** words at all, on the reasoning that the card the cue pulses is
   already the noun. That assumed the player knows the card and the key are one instruction, which is
   exactly what a first-timer meeting an ability bar does not know yet, so each lesson now names its
   ability once ("[E] Use your JUMP ability!"). The words are in `Lessons[n].text`, one place, and the
   panel is a strip at the bottom of a screen being driven at — keep them short.
3. **Never name a key.** Name the action; the device decides the glyph — *and whether a glyph is even
   the right object.* See the three-device table above.
4. **Observe it server-side or don't claim it.** Nothing is drawn from a guess about the player.
5. **Point at the real element** where one exists (`GridSelector.highlight` pulses the actual card).
   `Shared/Pointer` may sit a **click icon** on top of that, and the icon belongs ON the thing — a
   cursor tapping the button's corner IS the instruction, where an arrow overhead has to be read and
   then followed. Two hard rules, both learned the expensive way:
   - **Driven from the target's own `AbsolutePosition`**, never placed at authored coordinates. The
     failure this guards against is a pointer aimed at nothing the moment the bar reflows on a phone
     or a slot unlocks.
   - **Positioned by the target, but SIZED BY THE SCREEN** (`Pointer.MIN_VIEW`/`MAX_VIEW`). Sizing
     off the target alone is the obvious rule and is wrong at both ends: measured at 1919×1080 it
     gave an ability card an 83px icon and a touch gas pedal a 120px one — 62% of the button,
     sitting on top of the art it was pointing at — because a thumb pedal is simply bigger than a
     card. An icon is read by an eye at a fixed distance from a screen, not by the button.
   - **`place = "center"` for touch controls**, unlike the corner used on menu cards. A card has a
     whole panel to lean the icon into; a driving pedal has screen *edge* on two sides, so any
     corner placement floats the icon off the button — worst on a phone, where the pad is a much
     larger share of a much smaller screen. Centred, it reads as "tap here" and cannot drift off the
     thing it names, and `Pointer` caps a centred icon to `INSIDE_MAX` of the button so it always
     fits the control it is sitting on (measured 38–62% across phone → desktop).
   - **`Shared/Spotlight` may dim the rest of the screen around it** — `Pointer.attention(node,
     { spotlight = true })` raises the tint, the ring and the click icon from one call and takes all
     three down from one `stop()`. **Menus and the lobby only** (row 5 of the table above): it is
     opt-in precisely so the in-race callers cannot inherit it. It lays four scrim rects *around*
     the target's live box rather than one tint under it, so the real button keeps its own depth,
     its own hover art and its own hit area — the taught button is still the button, not a picture
     of one. It does not eat input unless asked (`block`).
   - **A spotlit button does NOT pulse.** `attention` skips the scale pulse when it is lighting
     one, and the breathing ring does the whole job. Scaling a target inside a hole cut to its
     resting box swells it out through its own frame, and the click icon rides the wobble — but the
     real reason is plainer: a highlight that moves the thing it names is harder to read than one
     that holds it still. The pulse stays for the un-spotlit callers, where nothing frames the
     target and the motion is all there is.
   - **One writer.** The motion is computed in the same frame step as the tracking. A tween owns the
     property it animates and captures a home value when it starts, so a tweened bob plus per-frame
     tracking is two things writing one Position — that is what sent the first version of this
     flying up and down the screen.
6. **One thing at a time.** Two things competing for the eye is how a screen stops being read — this
   is why the ability card pulses but the countdown label is left alone; it already punches and ticks.
7. **Nothing may block driving.** No modals, no input capture, no "press E to continue" mid-race.

## Predictability is a design requirement, not a nicety

A tutorial you are *tuning* must be the same race twice, or every test changes two things at once.
Pinned: map, player kart, player cosmetics, selectable abilities, and every bot's kart/tier/ability.
Rolled: bot names and avatars — those change how the grid **reads**, never how it **races**.

See the table in `docs/tutorial.md` for where each of those lives.

## Where the difficulty actually comes from

Not from the bots being weak. From `BotGovernor` holding the whole field close to the player in both
directions, with a **tighter band and a lower floor** than any other mode. A beginner who is slow gets
company that is also slow; one who is quick gets a real race. See `docs/bots.md`.

The failure mode to watch for is the band becoming *visible* — a car matching your speed stride for
stride reads as fake far more than one that drifts a little and reels you back in. That is what the
deadzone is for, and it is the first number to loosen if the race starts to feel scripted.

## The first race cannot be lost

The race is scripted as a win (`TutorialConfig.RoundResults = { true }`), and `Match.payout` pins the
winning side to the tutorial player's team whenever `modeId` is `TutorialConfig.ModeId`, ahead of
`scoredWinnerTeam` and ahead of a forced winner. A walkover still outranks the script: somebody who quits
is not handed a scripted win. It always ends in sudden death, tied or not (`OvertimeEveryRound`), and
only the player's side can take that lap; the bots concede it.

This is honesty, not charity. The race is already scripted end to end — it silences the whole field for
round one, stations the opponents where the bomb beat can reach them, caps the player in slow motion, and
fires the opponents' abilities on their behalf through `forceActivate`. A finishing order produced by all that was never
the player's to earn, so scoring it and then telling a first-timer they came last reports on the
staging rather than on them. The one thing the first race owes the player is a win screen that reads
as a reward for turning up.

The whole SIDE takes it, not just the player: the win screen groups by team, so paying only the human
leaves the ally bot's podium frame disagreeing with the result beside it.

What this does **not** do is fake the race itself. Positions, lap credit and the finishing order are
untouched — `TutorialResult` still carries the real `position`, so "won but came P4" is readable and
is the number to watch if the field ever stops feeling beatable.

## Deliberately not done

- **No skip button.** Worth adding before a wide release; a returning player who reinstalls should not
  be held.
- **Nothing gates progress.** The lesson sequence runs on its own clock; nothing waits for the player
  to actually drift before moving on. Real gating needs the client to report the action back, which is
  a bigger system than a cue list.
- **No voiceover, no localisation.** Every string is English and inline in `TutorialConfig`.
