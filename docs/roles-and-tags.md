# Staff roles: name tags + chat tags

Five cosmetic ranks — **Tester → Manager → Developer → Lead Developer → Owner** — shown as an
overhead plate and a chat prefix. Nothing in gameplay reads a role.

Admin power still comes from `AdminAuth` alone, but it now *reads* one of the tables here: anyone
on the permanent `RoleConfig.Staff` list at **Manager or above** is an admin (it used to keep a
second copy of the same user ids, so adding someone meant two edits). A **runtime `/tag` grant
never confers admin** — it lives on the profile and is cosmetic, and `AdminAuth` deliberately does
not look at the `Role` attribute. A Tester on the staff list gets the tag and no panel; change
`ADMIN_MIN_ROLE` in `AdminAuth.luau` if that should differ.

## The one signal

Everything hangs off the replicated player attribute **`Role`** (a `RoleConfig.Roles` key, or nil —
also nil while the holder is hiding it, see below).
`RoleService` is the only writer. No remotes, no polling, no client trust.

```
RoleConfig.Staff[userId]  ─┐
                           ├─► RoleService (higher rank wins) ─► player.Role ─┬─► NameTagController
profile.Role (granted)    ─┘                                                  └─► ChatTagController
```

A runtime grant can promote someone above their staff row, never below it — clearing a Tester grant
from a Developer on the staff list leaves them a Developer.

## Files

| File | Job |
| --- | --- |
| `Config/RoleConfig.luau` | the registry: order, label, icon, colours, staff list, `resolve`/`canAssign`/`chatPrefix` |
| `Services/Admin/RoleService.luau` | resolves + stamps `Role`, owns `assign()` and its rank rules |
| `Controllers/Shared/RoleTag.luau` | the chip (gradient pill + rim + shine) — shared by the plate and the panel |
| `Controllers/Social/NameTagController.luau` | overhead plate; switches off Roblox's own name display for tagged players |
| `Controllers/Social/ChatTagController.luau` | `TextChatService.OnIncomingMessage` prefix |
| `Controllers/Admin/AdminRolesTab.luau` | the tag manager (admin panel → Roles) |

## Adding or restyling a role

One row in `RoleConfig.Roles` — `order` places it in the ladder, `color`/`color2` drive the chip
gradient, the plate's name tint and the chat brackets, `shine` animates the sweep. Nothing else
needs touching; the panel's role list and `/tags` are generated from `ordered()`.

## Who is who

The permanent roster is the `RoleConfig.Staff` block — one line per person,
`[UserId] = "RoleId", -- name`. That is the whole edit; the plate, the chat tag and the panel all
follow.

## Granting

* **Admin panel → Roles** — pick a player in the target column, click a role card (or *Clear tag*).
* **`/tag <player> <role>`**, `/untag <player>`, `/tags` — same path, console output. Role names are
  fuzzy: `lead`, `leaddev`, `dev`, `Lead Developer` all resolve.

## Hiding a tag

Clearing a tag only drops the *grant* — someone on the `RoleConfig.Staff` list keeps their rank and
their plate. To go incognito there is a separate switch, the profile flag `RoleHidden`:

* **Admin panel → Roles → `🙈 Hide tag`** (toggles to `👁 Show tag`), acting on the selected target.
* **`/hidetag`**, **`/showtag`** — no argument means yourself.

While hidden, `RoleService` publishes `Role = nil`, so the plate and the chat prefix disappear for
everyone with nothing else to change. The rank itself is untouched: `/tag` still works, and rank
checks read `RoleService.trueRoleOf` rather than the attribute. Anyone may hide their own tag;
hiding someone else's takes the same rank test as granting them their role. `/tags` marks hidden
holders.

Both grant paths go through `RoleService.assign`, which re-checks: caller passes `AdminAuth`, and the role is
strictly below the caller's own rank. Owner rank, the place creator, and any Studio session bypass
the rank rule — otherwise nobody could hand out the first Owner. Grants persist on the profile
(`DataTemplate.Role`).

## Not staff: the world-rank tag

An empty Rank slot is filled by the world leaderboard instead. `LeaderboardService` stamps
`BoardStat` + `BoardPlace` on every present player whose id sits in a cached top N (100 per board,
re-read each `RefreshSeconds`), picking their BEST standing — lowest place wins, a tie goes to the
earlier board — and it is spelled as that board's icon plus the place, "⭐ #22".

**Chat shows both tags, the plate shows one.** A rank earned on a board is not something a staff role
should cost you, so a chat line reads `[⚙ DEV] [🏆 #1] Name` — role first, then rank. The overhead
plate has ONE authored `Rank` label to spend, so there the role still wins the slot and the rank tag
only shows for players with no role. Giving the plate both means a second label in the template
(`Main` is a list layout, so a sibling would flow on its own).

Both surfaces spell it off one speller — `LeaderboardConfig.tagText` / `.chatPrefix` — so they can
never word it differently. In chat it wears the board's own `accent` in the same bracket shape a role
tag uses.

**Looking at one: `/boardtag <stat|off> [place] [player]`.** Nobody on a test server is top 100, so
the tag was unlookable-at without this. It pins a placement in `LeaderboardService` (the minute-ly
fetch re-stamps everyone and would otherwise wipe it); `off` gives the real standing back. The stat
is fuzzy — `wins`, `level`, `streak`, `time` all resolve. It shows up in chat next to your role; to
see it on the PLATE you have to drop the role, and on a staff-list rank that is `/hidetag`, not
`/untag` — `/untag` clears a runtime grant, and someone in `RoleConfig.Staff` never had one.

## Notes

* Chat tags need `TextChatService` (the modern chat). On the legacy chat the controller warns and
  does nothing.
* `OnIncomingMessage` is a client render hook: the tag is drawn from the *sender's* `Role`
  attribute, so a player can't type their way into one.
* The plate sits 2.4 studs over the head with `MaxDistance` 140; a chat bubble can briefly cover it
  (raise `BubbleChatConfiguration.VerticalStudsOffset` if that ever annoys).
