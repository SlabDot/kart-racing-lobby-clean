# Event prompts (RSVP)

The card that asks a player to RSVP to an upcoming event is **Roblox's own**, raised with
`SocialService:PromptRsvpToEventAsync`. There is no authored UI in this feature, and nothing is drawn
when they answer — no toast, no card, no badge.

The events are not in the repo either: they are created on the **Creator Hub** the same way the live
code set is edited, and the client reads them at runtime — a new event needs no place update.

---

## How to add an event

Creator Dashboard → your experience → **Engagement** → **Events & Updates** → *Create Event or Update*.
Title, subtitle, category and start/end are required; description and thumbnail are what the card
actually shows. Max 10 ongoing or upcoming events.

Running servers pick it up within `CacheSeconds` (10 min) per client. Nothing goes into
`File > Open Configs` — that key (`codes`) is redeem codes only.

`GetUpcomingExperienceEventsAsync()` returns, per event: `Id`, `Title`, `Description`, `StartTime`,
`EndTime`, `HasStarted`, `HasEnded`, `Status`, and `UserRsvpStatus` (`None` / `Going` / `NotGoing`)
for THIS player. All three event calls are **client-only** — they do not exist on the server, so the
server learns about an ask only from the `EventPromptAsked` remote.

---

## When it shows

The pace is counted in **races**, not in hours, so a player who rejoins is treated the same as one who
stayed. Never on arrival, never mid-race, never over the win screen, lobby only.

| Door | Trigger | Race gap |
|---|---|---|
| **First ask** | `Tutorial.Guide` becomes `done` — the tutorial is itself a race | — |
| **Every other ask** | `Races` goes up, spent once they are back in the lobby | `RacesBetween` (2) |
| **Training stint** | left the training area after ≥ `TrainingSeconds` (5 min) | skipped |
| **Idle** | `Player.Idled` reports ≥ `IdleSeconds` (4 min) | skipped |

A race ends on the win screen and the training stint ends in a loading screen, so both **arm** the ask
rather than taking it; the pending ask waits for a lobby moment that accepts it. The two doors that
are not a race skip the gap — there is nothing to count — so only the ceilings below hold them.

Refuse it `MaxAsksPerEvent` times (4) and that event is never raised again. Answer it — `Going` or
`NotGoing` — and it is never raised again either, whatever the count says: `UserRsvpStatus` is the
strongest stop there is and needs no bookkeeping of ours.

## When it does NOT show

The gates in `EventPromptController.blocked()`, in order, and the name each one logs:

`booting` · `too-early` (first 120 s of the session) · `session-cap` (`MaxPerSession`, 2) ·
`not-lobby` · `garage` · `menu-open` · `onboarding` (`InTutorial` or a live `LobbyGuide` beat)

`Player.Idled` re-fires every ~30 s, which is also the retry for an ask a gate refused. There is no
polling loop anywhere in this feature.

---

## Where the state lives

- `Config/EventPromptConfig` — every number above, plus `Enabled` and `PromptOnTouch` as off switches.
- Profile `EventPrompts` = `{ [eventId] = { n = asks, races = the race count it was asked at, at = unix } }`,
  written by `EventPromptService` off the `EventPromptAsked` remote. The race stamp is read on the
  SERVER, not sent up. The row is written **before** the prompt goes up: a card left open forever
  still spends an ask.
- `asksThisSession` is memory only, so the session cap resets on rejoin by design.

The record can only ever cost the player prompts, so the remote is trusted past a rate limit and a
length check.

## Watching it work

Everything below prints through `Log`, so it is on in Studio and off in production until
`workspace:SetAttribute("LogVerbose", true)`.

```
[EventPrompt] up | first ask after the tutorial, then every 2 races | 4 per event, 2 a session
[EventPrompt] armed by race, spending in 5s
[EventPrompt] race ask still waiting: not-lobby
[EventPrompt] fetched 1 event(s)
[EventPrompt]   5784542457698058860 | Summer Cup | starts 2026-08-29 17:00 | started=false ended=false | rsvp=Enum.RsvpStatus.None
[EventPrompt] skipping 5784542457698058860: 1 race(s) since the last ask, needs 2
[EventPrompt] ASKING after race | Summer Cup (5784542457698058860) | ask 1/2 this session
[EventPrompt] answered: Enum.RsvpStatus.Going
```

`EventPromptController.report()` prints one line with the whole state — enabled, touch, asks spent,
what is armed, seconds since join, and the gate refusing right now.
