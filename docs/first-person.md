# First person

The cockpit lens: where it sits, what it must not look at, and which karts refuse to let it breathe.

Three things are authored per kart, none of them in code:

| What | Where it lives | Who reads it |
|---|---|---|
| Eye position | `FirstPersonEye` Attachment on the template's `Body` | `KartCamera.start` |
| Parts to blank | `FPHide` CollectionService tag | `FirstPersonKart` |
| Pinned FOV | `FirstPersonFov` in the kart's `KartConfigs` file | `KartCamera` render step |

The first two are place data on `ReplicatedStorage.KartTemplates` (like `BackMount` and
`NpcMountSit` — see `docs/kart-mount-audit.md`); the third is a gameplay dial and lives in `src`.

## The eye

Where a lens belongs inside a kart is a modelling decision. It was derived — driver seat, plus
0.8 studs forward, plus 3.2 up — and the derivation is wrong on most of the roster: it puts the
Tank's eye 1.3 studs **above its own roof** and pushes the Apex GT's 5.9 studs out past the nose.
So each template carries a `FirstPersonEye` Attachment instead, and the seat maths survives only as
the fallback for a model that has none.

`KartCamera.start` reads it in the model's **pivot** space and splits it into the three channels the
render step applies yaw-only (so kart pitch and roll never throw the lens):

```
fwd  = -local.X    -- kart forward is body-local -X
up   =  local.Y
side = -local.Z    -- + is the kart's right; this is what an offset cab seat needs
```

**Author it Body-relative, never pivot-relative.** Over half the templates take their pivot from the
bounding box, so *any* part added to a copy of the model moves it — the audit lineup adds a marker
and a label to every kart, which silently shifted two of them by up to 1.7 studs when the transfer
went through the pivot. Body is the PrimaryPart on all 21 models and is the only exact channel.

## Placing one — the Studio plugin

`src/ServerStorage/FirstPersonPreviewPlugin` — sits in ServerStorage next to KartValidatorPlugin.
Right-click it in the Explorer -> Save as Local Plugin and restart Studio (a built copy is already in
the local Plugins folder). Two buttons:

- **Preview** — select a kart, toggle on: the camera is pinned to that kart's `FirstPersonEye`
  for one second, level down the kart's forward axis and at the kart's real FOV, then the viewport
  is handed back to you completely. An arms-only driver rig is seated and animating on the kart's
  own `Idle` clip and the `FPHide` parts are blanked for as long as Preview is on. Toggle again to
  be put back in the seat; toggle off to restore the FOV and clear the rig.
- **Set Eye** — commits the eye. If the kart has a dragged `EyeMarker` (everything in the audit
  lineup does) that wins; otherwise it takes wherever the Studio camera is. Selecting a Workspace
  *copy* writes the `KartTemplates` model of the same name, so it works straight off the lineup, and
  the console line says which source it read.

**A committed eye is `Visible = false`.** Studio draws a visible Attachment as a green orb in the
viewport, Play Solo included, and this one sits exactly where the lens does -- so a visible eye is a
ball parked in the middle of the first-person frame. Set Eye writes it hidden. The lineup's markers
are what you aim with, and the lineup's own attachments stay visible on purpose: that copy is scratch.

So the loop is: drag the marker, hit Preview to sit at it, drag again, Set Eye when it is right. The
marker OUTRANKS the attachment everywhere in the plugin — in the lineup the marker is what you are
positioning and the attachment is only the committed result, and a copy's own attachment is a stale
clone the moment you drag.

Edit-mode traps the plugin already works around, if you touch it: `Motor6D.Transform` writes move
nothing (no joint solver), so every part is placed as `Part0.CFrame * C0 * Transform * C1⁻¹` walking
parent-to-child from the HumanoidRootPart; every rig part must be anchored, or a `CFrame` write
drags the assembly and pulls the seated HRP off the seat; and a freshly loaded clip needs a second
or so of `StepAnimations` before its `Transform`s stop being identity.

And the one that decides whether the preview works at all: **Studio's Edit camera controller rewrites
`CurrentCamera` every render frame, position and rotation both.** A one-shot write is undone before
it is ever drawn. Measured: write the camera to an eye point, wait, read back — 84 studs away, back
at the controller's own position, stable there.

**Do not trust a read-back to prove this.** Sampling `cam.CFrame` straight after your own write (or
from inside the loop doing the writing) returns YOUR value every time, drift 0.000, while the viewport
never moves — which is how this went misdiagnosed twice. `screen_capture` with no camera arguments
is no better: it returned byte-identical frames across a camera move. The only reliable check is a
human looking at the viewport, or a capture with explicit camera arguments (a different code path).

So Preview HOLDS the pose from a Heartbeat connection for `HOLD_SECONDS` (1s) — long enough to
actually land — and then disconnects and never touches the camera again. Held indefinitely it wins,
but it then fights every attempt to look around: the controller keeps its own idea of where the
camera is, rotates about that, and the view arcs and judders as the two writes trade places.

## The audit lineup

`Workspace.KartFirstPerson` — all 21 templates (9 base + 12 skins) cloned, dropped on a shared
floor slab, labelled, each with a yellow `EyeMarker` ball at its current eye. Scratch: Rojo does not
sync Workspace, so delete it freely and rebuild it from the command bar in Edit mode.

If you rebuild it, leave the markers `CanQuery = true` and `Locked = false`. Studio's viewport
picking honours `CanQuery`, so a marker built with it off cannot be clicked at all — you grab the
bodywork behind it instead, and the ball looks like it simply refuses to move. Drag the
markers, then write them back Body-relative (`lineupBody.CFrame:ToObjectSpace(marker.Position)` onto
the template's attachment `CFrame`) — or skip the markers entirely and use the plugin's Set Eye.

Authored eyes, in pivot space, studs. `fwd` is ahead of the pivot, `up` above it, `side` to the
kart's right. Committed 2026-08-26 from the lineup markers, round-trip verified at 0.0000 drift. The two trucks
(Kart7, Kart7_RoadHog) were recommitted the same day, seated further back and higher in the cab:

| Model | fwd | up | Model | fwd | up |
|---|---|---|---|---|---|
| Kart1 | −0.87 | +1.15 | Kart5_VIP | −1.18 | +2.59 |
| Kart1_HoverKart | −0.66 | +4.54 | Kart6 | +0.75 | +2.95 |
| Kart2 | −1.57 | +4.09 | Kart6_ArminSupercar | −0.13 | +4.06 |
| Kart2_Voltquad | −1.51 | +4.70 | Kart6_Hypercar | −1.39 | +2.43 |
| Kart3 | −1.54 | +1.10 | Kart6_ShadowDrifter | −1.21 | +1.50 |
| Kart3_Ambulance | +0.51 | +5.76 | Kart7 | +0.98 | +1.93 |
| Kart4 | −2.01 | +1.64 | Kart7_RoadHog | +1.22 | +1.37 |
| Kart4_ApexGT | **+5.32** | +2.29 | Skate | +0.76 | +3.44 |
| Kart4_BananaDenis | +0.08 | +5.19 | Tank | −0.30 | **+10.16** |
| Kart5 | −1.48 | +2.45 | | | |
| Kart5_HotShot | +0.56 | +2.74 | | | |

`side` is 0 everywhere except Kart4_ApexGT (−0.33). The two bolded are deliberate outliers, not
mistakes: the ApexGT runs a nose cam 5.3 studs ahead of its pivot, and the Tank's driver sits high
out of the hull.

`Kart6_ShadowDrifter` is measured from the lineup only: there is no model of that name under
`KartTemplates`, so its eye has nowhere to be committed and the row is a reading, not a shipped value.

An eye ABOVE the model's bounding box is normal, not a bug: the box is the BODYWORK, and a seated
rider's eyes clear it on anything open-topped. Kart2 sits 1.4 studs over its quad, the Skate 3.2 over
its deck, because that is where a head goes.

## Getting into it

Two ways in, both writing the same saved preference (`Setting_CameraView`): the Settings > Camera
view dropdown, and the `cameraView` keybind -- **V** on the keyboard, **middle mouse** on the mouse,
rebindable in Settings > Controls like any other action. V is the key unstuck used to hold: the
view you drive in gets reached for mid-race, unstuck does not, so unstuck took C and ability slot 5
(admin-widen only) took I. `KartCamera.toggleView` flips the attribute
and `InputGather` binds the edge next to `unstuck`; the dropdown repaints itself the next time the
panel opens, so the two never disagree. Not admin-gated in any way.

There is no pad bind: the D-pad belongs to the panel shortcuts and the face cluster to the abilities.
The bind is ignored while a `panel` menu is up, or MMB aimed at a menu button would silently flip a
saved setting.

The in-race legend (`InGameHud.KeybindHints`) carries it as a fourth row next to Drift / Brake /
Look Behind, filled from the live bind like the rest. It is marked `kbd` -- keyboard-only, the mirror
of the `pad` console rows -- so a controller, which has no bind for it, does not get a row reading
as unbound.

## FPHide

Tag a `BasePart` to blank that part; tag a Model or Folder to blank everything under it. Only the
local driver sees it and only while first person is live — the chase rig frames the whole kart and
must see the roof it just removed, and other players must always see yours.

`FirstPersonKart` applies it with `LocalTransparencyModifier`, which never replicates, and blanks
Decals/Textures on a hidden part separately (they carry their own `Transparency`, so a livery on a
removed roof panel hangs in mid-air on its own). It re-applies on `GetInstanceAddedSignal`, which
covers both bodywork grafted on after the mount (`Kart_ThinKarts`) and a panel you tag live while
tuning. `LayerVisibilityController` cannot fight it: its rule is to leave the local player's own
kart alone.

Nothing is tagged yet. What wants it is a roof, an A-pillar or a cab wall the eye ends up *inside*
rather than *behind* — turn Preview on and tag whatever is filling the frame.

## Pinned FOV

`cfg.FirstPersonFov = 74` on `Kart7` (the Truck). An enclosed kart frames the world through its own
windscreen, and the reactive stack — speed opening the lens 66 → 104, boost, accel punch — then
reads as the cabin breathing in and out of frame rather than as speed. Pinned, it holds still.

The player's own FOV offset still applies on top: that is a comfort setting, not part of the speed
feel. A skin can set `FirstPersonFov` too (`KartSkinConfig`), and a skin's value wins over its base
kart's — a van body over an open kart wants it where the kart itself does not.

Leave it `nil` on anything open-topped. The reactive stack is the main "feels fast" lever and an
open kart has nothing in frame for it to pump.
