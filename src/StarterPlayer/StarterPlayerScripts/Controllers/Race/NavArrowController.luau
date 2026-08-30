--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: NavArrowController
--[[@description:
	The way home for a lost driver: a lane of flat arrows laid on the road ahead, pointing down-track.
	Clones Assets.Templates.NavigationArrow. Racing phase only, local to the driver, purely advisory.

	LOST, NOT LOSING. Four conditions raise it (see REASONS below) and every one of them is "you are
	not getting round the track", never "you are behind". Arrows for last place would put a permanent
	overlay on the road of whoever is already having the worst race.

	Direction comes from the map's RoadNodes chain (Import("Scripts/RoadPath")), not its four
	Checkpoints. The nodes are scrubbed invisible but still replicate, and a chord between two of four
	checkpoints can point tens of degrees off the actual road at the point you are standing on -- which
	is how the old checkpoint-based wrong-way test read a normal corner as going backwards.

	It also finds the map the way a multi-match server actually stores it: races run on arena CLONES
	under Workspace.Arenas (MatchLayer.arenaFor), and only the legacy single-map path uses
	Workspace.CurrentMap. Both of the guides this replaces looked at CurrentMap alone, so neither had
	ever fired in a real match -- or in the tutorial, which is an in-lobby arena whenever
	MatchmakingConfig.MatchPlaceId is 0 (i.e. always, in Studio).

	Absorbs the two guides that came before it: the screen-space CheckpointArrow GUI (its AFK case is
	the `stopped` reason here) and WrongWayController, whose flashing banner is now the authored
	StarterGui.MatchUI.LostWarning -- raised off THIS detector, so the word and the arrows can never
	disagree. Its look (size, font, colour, stroke, the string) is entirely Studio's; see
	docs/navigation-arrows.md.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Network = Import("Scripts/Network")
local Loop = Import("Loop")
local Enums = Import("Scripts/Enums")
local MatchScene = Import("Scripts/MatchScene")
local MatchLayer = Import("Scripts/MatchLayer")
local RoadPath = Import("Scripts/RoadPath")
local SafeWait = Import("SafeWait")
local UI = Import("UI")
local HudScale = Import("HudScale")
local HitVignette = Import("HitVignette")
local MobileAssist = Import("MobileAssist")
local SurfaceState = Import("SurfaceState")
local Log = Import("Scripts/Log")

-- Its OWN switch, not Log's LogVerbose. The per-frame trace below fires for every frame the driver is
-- lost OR merely stopped -- which is the whole grid before GO, and every pause after -- so riding the
-- global verbose flag meant turning on ANY trace buried the output in this one. Cached off the changed
-- signal: this is read per frame, per driver.
local NAV_LOG_ATTR = "Kart_NavArrowLog"
local navLogOn = workspace:GetAttribute(NAV_LOG_ATTR) == true
workspace:GetAttributeChangedSignal(NAV_LOG_ATTR):Connect(function()
	navLogOn = workspace:GetAttribute(NAV_LOG_ATTR) == true
end)

local function navLog(fmt: string, ...: any)
	if navLogOn then
		print(string.format(fmt, ...))
	end
end

local NavArrowController = {}

local SAMPLE_INTERVAL = 0.15

-- Below this (studs/s of horizontal travel) there is no direction to judge.
local MIN_SPEED = 8
-- A sample that moved further than any kart could have is a rescue / respawn / unstuck, so the
-- direction it implies is meaningless: re-anchor rather than read it.
--
-- 300, not 150. This is a REPOSITION test and it must sit clear of the fastest honest lap: BaseTopSpeed
-- is 138 (Default) and NitroBoost adds 52, so ~190 studs/s is ordinary, and the server's own anticheat
-- calls anything under BaseTopSpeed x 2 plausible. At 150 the guard fired on plain fast driving and
-- bailed out of sample() entirely — which is why the warning vanished at speed and only ever showed
-- when the player crawled. Paired with a distance floor so one long frame can't trip it either.
local TELEPORT_SPEED = 300
local TELEPORT_STUDS = 40

-- REASONS. Each is a sustained condition, and each clears on its own terms.
local WRONG_DOT = -0.3 -- travel·roadDirection below this is "against the track"
local FORWARD_DOT = 0.1 -- ...and above this stops it building

-- HOW FAR WRONG IS WRONG. Two thresholds that must BOTH be met — time against the track AND distance
-- actually covered back up it. Time alone cannot tell a driver who has turned round from one nudging
-- backwards for a moment, and there are real reasons to do the latter: dropping back to a team-mate,
-- backing off a wall, lining up a shortcut. A red screen for any of those is the feature being wrong.
--
-- Distance is the honest half: it is measured as travel projected BACK along the road, so a wide line
-- or a sideways slide barely counts, while genuinely driving up the track the wrong way racks it up fast.
--
-- The tutorial keeps the old prompt numbers. A first-timer facing the wrong way is lost, not tactical,
-- and every second they spend confused is the one thing onboarding cannot afford (docs/tutorial-design).
local WRONG_PROFILE = {
	race = { time = 2.2, studs = 120 },
	tutorial = { time = 0.9, studs = 20 },
}
-- GETTING BACK. Once wrong-way latches, only sustained forward progress along the chain retires it —
-- see the latch in sample() for why the absence of the wrong signal is not good enough.
local RECOVER_STUDS_PER_SEC = 6
local RECOVER_TIME = 0.75
-- ...or being genuinely stationary this long, so a kart parked backwards isn't held under a red screen
-- for the rest of the race. Well above a normal turnaround, which dips below AFK_SPEED for a moment.
local WRONG_STILL_CLEAR = 3
-- Distance from the racing line that means off-piste rather than a wide line. Tracks here are wide
-- and nodes sit ~20-50 studs apart, so mid-road is already tens of studs off the chain.
local OFF_LINE_STUDS = 100
local OFF_LINE_TIME = 2.5
-- ...and the OTHER way to be off the road, which is the one the driver can actually feel: a surface
-- that is taking speed away (grass, sand, a slow material) whatever the racing line says. Distance
-- from the chain misses it entirely — a wide track's verge is well inside OFF_LINE_STUDS — so a kart
-- could sit in the grass losing 45% of its top speed with nothing on screen saying why.
--
-- Faster than the distance test because it needs no benefit of the doubt: being on grass is a fact the
-- sim already resolved, not an inference from position, and the player wants to know now.
local OFF_SURFACE_TIME = 1.6
-- Clears faster than it builds instead of snapping to zero. Straddling a verge flips the sim's answer
-- several times a second, and an instant clear turns that into a strobing panel.
local OFF_SURFACE_CLEAR_RATE = 2
-- Moving, but not moving ALONG the track: driving into a wall, or circling. Measured as forward
-- progress in studs/s along the chain, which is why it needs no separate "am I facing a wall" test.
local STALL_STUDS_PER_SEC = 4
local STALL_TIME = 5
local AFK_SPEED = 8
local AFK_TIME = 4

-- THE POINTER. One arrow pinned in front of the driver's own view, lying ON THE ROAD and rotated to
-- the road direction. This is the cue that actually gets seen: the lane below runs DOWN-TRACK from
-- where the player is on the road, which when they are facing the wrong way is squarely behind them.
-- Placed off the CAMERA rather than the kart's nose on purpose — "in front of me" means in front of
-- where I am looking, and it dodges the kart-forward convention (forward is -Body.RightVector here).
-- It is dropped onto the ground by the same raycast the lane uses, never floated at the kart's own
-- height: an arrow hanging in the air over the player reads as a HUD marker pointing at them rather
-- than as a direction painted on the road.
-- 40, not 24: pinned close the 23-stud arrow started right at the kart's nose and lay across whatever
-- the player was tangled up with — the thing it points past must not be under it.
local PIN_AHEAD = 40
-- Smoothing rate for the pointer's frame-to-frame motion (per second; higher = snappier). The raw
-- raycast height jumps on every kerb and camera swing, and an unsmoothed PivotTo turns that into
-- visible jitter.
local POINTER_SMOOTH = 10
-- THE LANE. Three more arrows down the road, spaced wider than the arrow is long so it reads as a
-- dashed lane rather than a solid stripe.
local ARROW_COUNT = 4
-- Starts past where the pointer sits (PIN_AHEAD + half its length), so the lane reads as the road
-- continuing beyond it rather than stacking on top of it.
local ARROW_START = 70
local ARROW_SPACING = 36

-- The template is ~10 studs long, which is nothing at 130 studs/s — the first build simply went
-- unnoticed in play. The pointer is deliberately the bigger of the two: it is the one that has to be
-- read, and the lane behind it is context.
--
-- Model:ScaleTo is safe HERE specifically, unlike on a kart: this is a client-only clone of a template
-- the server never scales, so there is no replicated Model.Scale baseline for it to resolve against.
local POINTER_SCALE = 2.4
local LANE_SCALE = 1.7
-- A step this long between two nodes is a hole in the chain, not road: on a client the far side of
-- the track may simply not have streamed in. Stop laying arrows there instead of drawing a lane
-- across the scenery.
local MAX_SEGMENT_STUDS = 200
-- ...and the chain must be RE-READ as they drive, which is the whole reason the lane used to draw
-- nothing. Laps here are 3300-6600 studs against a streaming radius of about 1000, so a client never
-- holds more than a fraction of the nodes: read once at the grid, the snapshot is the nodes around the
-- START, and it goes stale the moment they pull away. The banner survived that (the tangent lookup
-- returns on its first step) while the forward walk fell straight into the gap.
local PATH_REFRESH = 1

local RAY_UP = 40
local RAY_DOWN = 160
local LIFT = 0.35 -- clear of the road surface, under the kart's ride height

-- Re-lay the lane once the kart has moved one full arrow slot. At 12 this re-laid ten times a second
-- at speed, sliding every arrow a few studs each time — the whole lane visibly crawled. One spacing
-- means arrow i lands where arrow i+1 stood, so the lane reads as paint on the road with a new dash
-- appearing at the far end. The pointer's direction is refreshed per tick instead (see tick), so it
-- no longer waits on this.
local REBUILD_MOVE = ARROW_SPACING

-- HOW LONG THE LANE OUTLIVES THE DIAGNOSIS. The arrows used to vanish on the frame the driver stopped
-- being lost, which is the frame they started following them: the guidance disappeared as the answer
-- to it began, and a lane that blinks out the instant you turn toward it reads as a glitch rather
-- than as help. It also punished the correction — swing back, lose the thing you were swinging back
-- at, and there is nothing left to confirm you got it right.
-- Held from the LAST tick the driver was lost, so an on/off/on wobble is one continuous lane.
-- Only the arrows linger. The banner and the red wash are a DIAGNOSIS ("you are going the wrong
-- way"), which stops being true the moment it stops being true — see tick.
local ARROW_HOLD = 2

local PULSE_TIME = 0.55
local BRIGHT_FACTOR = 0.2 -- of the template's authored transparency, i.e. the opaque end of the pulse

-- THE OUTLINE. The template is neon red at 0.3 transparency, which separates cleanly from asphalt and
-- disappears into a red rock map or a sunlit surface — a guide that only works on some tracks. A
-- Highlight rim gives it an edge against whatever it happens to be lying on.
-- Occluded, not AlwaysOnTop: an arrow drawn through the scenery is no longer showing where the road is.
-- Six of them at most (the lane plus the pointer), well inside Roblox's per-client Highlight budget.
local OUTLINE_COLOR = Color3.fromRGB(255, 255, 255)
local OUTLINE_REST = 0.45

-- THE PANEL. Authored art: StarterGui.MatchUI.LostWarning, a full-screen Frame holding `Root` (the box
-- a designer moves) and the Title + Message labels. Size, font, colour, stroke and BOTH sets of words
-- live in Studio — this file only decides WHICH reason is up and flashes it, so restyling or
-- rewording never means touching code. It was a TextLabel owned by Notice.setWarning before, which put
-- one feature's look behind another module's API.
-- THE FLASH, shared by both panels. NOTHING here touches transparency: a warning that fades spends
-- half of its own cycle being hard to read, which is the opposite of what it is for. Two things move
-- instead, and both are fully opaque at every frame:
--
--   * the text swings from its authored colour to WHITE and back;
--   * a small scale punch on the label, so it reads at the edge of vision where a colour change alone
--     might not.
--
-- The UIStroke is left exactly as authored. It was swung too at first, and the black outline is what
-- holds the word legible against a bright road at both ends of the cycle -- animating it took away the
-- one part that was not moving.
--
-- Smoothstepped rather than raw sine: it HOLDS at red and at white and snaps between them, which is a
-- warning light. A plain sine spends most of its time in the pink middle, which is a fade.
local FLASH_TO = Color3.new(1, 1, 1)
-- Wrong way is the emergency and off-road is the advisory, so they are deliberately not the same beat.
-- Both are slow on purpose. A fast strobe is what an arcade warning WANTS to be and it is wrong here:
-- this sits on screen for seconds at a time while the player is trying to read the road through it.
local WRONG_FLASH = { hz = 1.35, punch = 0.06 }
local OFFROAD_FLASH = { hz = 0.85, punch = 0.03 }

-- THE RED SCREEN, through HitVignette (the same edge wash every hostile effect paints). Wrong way
-- only: it is the one reason with a thing to DO about it, and framing the screen for merely being off
-- the racing line would tint half of every race.
--
-- Re-armed every tick rather than pulsed once, because HitVignette.pulse holds for `holdSec` and then
-- ebbs — a hold of two ticks keeps it steady for exactly as long as the latch is up and lets it fall
-- away on its own the moment we stop asking.
local WRONG_TINT = Color3.fromRGB(255, 45, 45)
local WRONG_HOLD = SAMPLE_INTERVAL * 2
-- Escalates the longer it is ignored: enough to read at once, hard to keep driving through.
local WRONG_STRENGTH_MIN = 0.45
local WRONG_STRENGTH_MAX = 0.85
local WRONG_RAMP = 3

local player = Players.LocalPlayer

local template: Model? = nil
local racing = false

local path: RoadPath.Path? = nil
local pathFrom: Instance? = nil -- the GameLogic the current path was read from
local pathAt = 0
local nodeIdx = 0

local lastPos: Vector3? = nil
local prevS: number? = nil
local wrongFor, offLineFor, stallFor, stillFor = 0, 0, 0, 0
local offSurfaceFor = 0
local wrongStuds = 0
local wrongLatched = false
local recoveredFor = 0
local wrongHeldFor = 0

-- Read live, not cached: InTutorial is stamped by TutorialService on the SERVER, so it can arrive after
-- this controller has started (SelectionController hits the same race).
local function wrongLimit()
	local inTutorial = player and player:GetAttribute("InTutorial") == true
	return if inTutorial then WRONG_PROFILE.tutorial else WRONG_PROFILE.race
end

-- What the last sample() saw, so tick() can trace it. Log is silent unless LogVerbose (which defaults
-- ON in Studio, OFF in a live server), and the per-tick line only prints while a reason is actually
-- live — so this cannot turn into background noise on a normal lap.
local probe = { speed = 0, dot = 0, along = 0, heading = false, offBy = 0, nodes = 0, idx = 0, s = 0, surf = 1 }
local laneShown = 0

type FlashPart = {
	label: TextLabel,
	color: Color3,
	scale: UIScale,
	rest: number,
}
type Flash = { parts: { FlashPart }, hz: number, punch: number }

-- Everything the flash moves is captured ONCE from the authored art, so it swings from whatever the
-- designer set rather than from colours this file invented — and restoring it can never leave a panel
-- the wrong red or the wrong size.
--
-- The UIScale goes on the LABEL, never on `Root`: Roblox honours one UIScale per object and HudScale
-- already owns Root's. `rest` is whatever the label was authored at, so the punch multiplies a design
-- decision instead of overwriting it.
local function captureFlash(frame: Frame, beat: { hz: number, punch: number }): Flash
	local parts: { FlashPart } = {}
	for _, d in frame:GetDescendants() do
		if d:IsA("TextLabel") then
			local base = d.TextColor3
			-- A label authored white has nowhere to swing to, so it is left alone: that keeps the
			-- Message still under a flashing Title, which is where you want it. The line you read once
			-- moves; the line you read through does not.
			if (base.R + base.G + base.B) / 3 < 0.9 then
				local scale = d:FindFirstChildOfClass("UIScale") or Instance.new("UIScale")
				scale.Parent = d
				table.insert(parts, { label = d, color = base, scale = scale, rest = scale.Scale })
			end
		end
	end
	return { parts = parts, hz = beat.hz, punch = beat.punch }
end

local function drawFlash(f: Flash?, now: number)
	if not f then
		return
	end
	local t = (math.sin(now * f.hz * math.pi * 2) + 1) * 0.5
	local eased = t * t * (3 - 2 * t)
	for _, p in f.parts do
		p.label.TextColor3 = p.color:Lerp(FLASH_TO, eased)
		p.scale.Scale = p.rest * (1 + f.punch * eased)
	end
end

local function restFlash(f: Flash?)
	if not f then
		return
	end
	for _, p in f.parts do
		p.label.TextColor3 = p.color
		p.scale.Scale = p.rest
	end
end

-- ONE panel for both spoken reasons: StarterGui.MatchUI.LostWarning (Root > Title + Message). Wrong
-- way and off the road were two identical Frames at the same position saying different words, which is
-- two things to restyle, two to keep in sync, and nothing gained.
--
-- The COPY still lives in Studio, as attributes on the frame: Title_<reason> / Message_<reason>. A
-- designer edits the words and writes no wiring; a reason with no attributes keeps whatever the labels
-- were authored with rather than going blank.
local PANEL_BEAT = { wrongWay = WRONG_FLASH, offLine = OFFROAD_FLASH }

local panel: Frame? = nil
local panelFlash: Flash? = nil
local panelTitle: TextLabel? = nil
local panelMessage: TextLabel? = nil

local function setPanel(which: string?)
	local frame = panel
	if not frame then
		return
	end
	local beat = if which then PANEL_BEAT[which] else nil
	if not (which and beat) then
		frame.Visible = false
		restFlash(panelFlash)
		return
	end
	local title = frame:GetAttribute("Title_" .. which)
	local message = frame:GetAttribute("Message_" .. which)
	if panelTitle and type(title) == "string" then
		panelTitle.Text = title
	end
	if panelMessage and type(message) == "string" then
		panelMessage.Text = message
	end
	if panelFlash then
		panelFlash.hz, panelFlash.punch = beat.hz, beat.punch
	end
	frame.Visible = true
end
local reason: string? = nil
-- A reason held down by /navarrow, so every surface (arrows, banner, panel, wash) can be looked at
-- without driving backwards into a wall to earn it. nil = the detector decides, as normal.
local forced: string? = nil
-- os.clock() the lane may stay up until, refreshed on every lost tick. 0 = nothing to show.
local arrowsUntil = 0

local container: Folder? = nil
local arrows: { Model } = {}
local pointer: Model? = nil
local pointerDir: Vector3? = nil
local pointerCF: CFrame? = nil
local laidAt: Vector3? = nil
-- Refreshed once per tick for the per-frame pointer update: findByOwner walks the kart folders and
-- rayIgnore allocates a fresh list, and neither answer changes inside a sample interval.
local cachedKart: Model? = nil
local cachedIgnore: { Instance }? = nil

-- The GameLogic of the map the local player is actually in: their arena, else the legacy single map.
local function myGameLogic(): Instance?
	local arena = MatchLayer.arenaFor(MatchLayer.viewLayer(player))
	local gl = arena and arena:FindFirstChild("GameLogic")
	if gl then
		return gl
	end
	local current = Workspace:FindFirstChild("CurrentMap")
	return current and current:FindFirstChild("GameLogic", true)
end

local function localKart(): Model?
	return MatchScene.findByOwner(player.UserId)
end

local function clearArrows()
	if container then
		container:Destroy()
		container = nil
	end
	table.clear(arrows)
	pointer, pointerDir, pointerCF = nil, nil, nil
	laidAt = nil
end

-- Ground under `p`, and the surface normal to lie flat against. Karts are excluded so one parked on
-- the road can't catch the ray; the arrows themselves are CanQuery=false and never can.
local function groundAt(p: Vector3, ignore: { Instance }): (Vector3, Vector3)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	params.IgnoreWater = true
	local hit = Workspace:Raycast(p + Vector3.yAxis * RAY_UP, Vector3.yAxis * -(RAY_UP + RAY_DOWN), params)
	if hit then
		return hit.Position + hit.Normal * LIFT, hit.Normal
	end
	return p + Vector3.yAxis * LIFT, Vector3.yAxis
end

local function rayIgnore(): { Instance }
	local ignore: { Instance } = {}
	if container then
		table.insert(ignore, container)
	end
	for _, kf in MatchScene.allKartFolders() do
		table.insert(ignore, kf)
	end
	if player.Character then
		table.insert(ignore, player.Character)
	end
	return ignore
end

-- The template lies flat with its tip toward local +Z, so +Z is the direction it points. Built from
-- explicit axes rather than CFrame.lookAt, whose LookVector is -Z and would face every arrow back
-- down the track.
local function arrowCFrame(pos: Vector3, forward: Vector3, up: Vector3): CFrame
	local right = up:Cross(forward)
	if right.Magnitude < 1e-3 then
		return CFrame.new(pos)
	end
	right = right.Unit
	return CFrame.fromMatrix(pos, right, up, right:Cross(up).Unit)
end

local function pulse(model: Model, index: number)
	local info = TweenInfo.new(PULSE_TIME, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true,
		index * PULSE_TIME / ARROW_COUNT)
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			TweenService:Create(part, info, { Transparency = part.Transparency * BRIGHT_FACTOR }):Play()
		end
	end
	-- The rim breathes on the same tween, or it sits at full strength around a body that is fading and
	-- the arrow reads as an empty outline at the bottom of every pulse.
	local outline = model:FindFirstChildOfClass("Highlight")
	if outline then
		TweenService:Create(outline, info, { OutlineTransparency = OUTLINE_REST * BRIGHT_FACTOR }):Play()
	end
end

-- Walk `studs` forward along the chain from a progress coordinate, returning the point reached and
-- the tangent there, or nil once a hole/end makes the next step meaningless.
local function pointAhead(p: RoadPath.Path, fromS: number, studs: number): (Vector3?, Vector3?)
	local positions = p.positions
	local n = #positions
	local idx = math.clamp(math.floor(fromS), 1, n)
	local frac = fromS - idx
	local acc = 0
	while true do
		local nextIdx = idx + 1
		if nextIdx > n then
			if not p.loop then
				return nil, nil
			end
			nextIdx = 1
		end
		local a, b = positions[idx], positions[nextIdx]
		local seg = b - a
		local segLen = seg.Magnitude
		if segLen > MAX_SEGMENT_STUDS or segLen < 1e-3 then
			return nil, nil
		end
		local remaining = segLen * (1 - frac)
		if acc + remaining >= studs then
			local along = frac + (studs - acc) / segLen
			local dir = Vector3.new(seg.X, 0, seg.Z)
			if dir.Magnitude < 1e-3 then
				return nil, nil
			end
			return a + seg * along, dir.Unit
		end
		acc += remaining
		frac = 0
		idx = nextIdx
	end
end

-- Clone + scrub one arrow. The template ships CanCollide on and casts a shadow; neither belongs on a
-- guide that has to sit inside the kart sim's own raycasts without existing to them.
local function newArrow(tpl: Model, index: number, scale: number): Model
	local arrow = tpl:Clone()
	for _, part in arrow:GetDescendants() do
		if part:IsA("BasePart") then
			part.Anchored = true
			part.CanCollide, part.CanQuery, part.CanTouch = false, false, false
			part.CastShadow = false
		end
	end
	arrow:ScaleTo(scale)
	local outline = Instance.new("Highlight")
	outline.Name = "Outline"
	outline.FillTransparency = 1 -- rim only; the mesh already draws its own body
	outline.OutlineColor = OUTLINE_COLOR
	outline.OutlineTransparency = OUTLINE_REST
	outline.DepthMode = Enum.HighlightDepthMode.Occluded
	outline.Adornee = arrow
	outline.Parent = arrow
	pulse(arrow, index)
	return arrow
end

-- THE POINTER, driven per frame. It hangs off the live camera, so anything slower than RenderStepped
-- visibly steps as the player looks around. The ground ray runs per frame with it: the point it is
-- pinned to sweeps across the scenery as the player turns, so a height sampled any less often leaves
-- the arrow buried in a kerb or floating over a dip.
local function updatePointer(dt: number?)
	local arrow = pointer
	if not arrow then
		return
	end
	local kart = cachedKart
	if not (kart and kart.Parent) then
		kart = localKart()
		cachedKart = kart
	end
	local camera = Workspace.CurrentCamera
	local dir = pointerDir
	if not (kart and camera and dir) then
		arrow.Parent = nil
		return
	end
	local look = camera.CFrame.LookVector
	look = Vector3.new(look.X, 0, look.Z)
	local nose = if look.Magnitude > 1e-3 then look.Unit else dir
	local base = kart:GetPivot().Position
	local ground, up = groundAt(base + nose * PIN_AHEAD, cachedIgnore or rayIgnore())
	local target = arrowCFrame(ground, dir, up)
	-- Lerped toward the target, never snapped: the raw ray height changes on every kerb and camera
	-- swing, and a hard PivotTo per frame turns that into jitter. No dt (the first placement) snaps.
	local prev = pointerCF
	local cf = if prev and dt then prev:Lerp(target, 1 - math.exp(-dt * POINTER_SMOOTH)) else target
	pointerCF = cf
	arrow:PivotTo(cf)
	if arrow.Parent ~= container and container then
		arrow.Parent = container -- self-heal a frame that ran while the kart or camera was missing
	end
end

local function refreshPointerDir(p: RoadPath.Path, fromS: number, kart: Model?)
	local _, hereDir = pointAhead(p, fromS, 0)
	if not hereDir and kart then
		-- Standing on the segment that closes a streaming gap, so the tangent there is meaningless.
		-- Fall back to the whole-chain nearest node: less hairpin-safe, but the pointer is the one
		-- thing the driver is going to see, and showing nothing is the failure this replaced.
		hereDir = RoadPath.headingAt(p, kart:GetPivot().Position)
	end
	pointerDir = hereDir
end

local function layArrows(p: RoadPath.Path, fromS: number, kart: Model?)
	local tpl = template
	if not tpl then
		return
	end
	local folder = container
	if not (folder and folder.Parent) then
		table.clear(arrows)
		folder = Instance.new("Folder")
		folder.Name = "NavArrows"
		folder.Parent = MatchScene.localPropsParent()
		container = folder
	end
	local ignore = rayIgnore()

	laneShown = 0
	for i = 1, ARROW_COUNT - 1 do
		local pos, forward = pointAhead(p, fromS, ARROW_START + (i - 1) * ARROW_SPACING)
		local arrow = arrows[i]
		if not (pos and forward) then
			if arrow then
				arrow.Parent = nil
			end
			continue
		end
		laneShown += 1
		if not arrow then
			arrow = newArrow(tpl, i, LANE_SCALE)
			arrows[i] = arrow
		end
		arrow.Parent = folder
		local ground, up = groundAt(pos, ignore)
		arrow:PivotTo(arrowCFrame(ground, forward, up))
	end

	-- The pointer's DIRECTION comes from the road at the driver's own chain coordinate; its POSITION
	-- rides the camera every frame in updatePointer. Called per tick as well as here, so a corner is
	-- never held back by the lane's coarser rebuild step.
	refreshPointerDir(p, fromS, kart)
	if pointerDir then
		local fresh = pointer == nil
		local arrow: Model = pointer or newArrow(tpl, 0, POINTER_SCALE)
		pointer = arrow
		arrow.Parent = folder
		if fresh then
			updatePointer() -- first placement snaps; from then on RenderStepped owns the motion
		end
	end
	laidAt = if kart then kart:GetPivot().Position else nil
end

-- Why the local driver is lost, or nil if they are fine. Also advances the tracked chain position,
-- so it must run every tick whatever the answer.
local function sample(dt: number)
	local kart = localKart()
	local pivot = kart and kart:GetPivot()
	local p = path
	if not (pivot and p) then
		lastPos, prevS = nil, nil
		return nil
	end
	local pos = pivot.Position
	local prev = lastPos
	lastPos = pos

	nodeIdx = RoadPath.track(p, pos, nodeIdx, 12)
	local curS = RoadPath.progress(p, pos, nodeIdx)

	prevS = curS

	if not prev then
		return nil
	end
	local move = Vector3.new(pos.X - prev.X, 0, pos.Z - prev.Z)
	-- REAL elapsed time, never the nominal SAMPLE_INTERVAL. task.wait(0.15) returns AT LEAST 0.15s, so
	-- dividing by the constant inflates every speed whenever the client is under load — which is
	-- exactly when a kart is also going fast, and is half of why the teleport guard below used to fire
	-- on honest driving.
	local speed = move.Magnitude / dt
	-- A REPOSITION, not driving: a rescue, respawn, unstuck or PoseGuard snap-back. Two conditions,
	-- because either alone is wrong. A speed bound alone catches ordinary fast driving (BaseTopSpeed is
	-- 138 and NitroBoost adds 52, so ~190 studs/s is NORMAL — the old 150 ceiling meant the warning
	-- switched off exactly when the player was quickest); a distance bound alone catches a long frame.
	if speed > TELEPORT_SPEED and move.Magnitude > TELEPORT_STUDS then
		navLog("[NavArrow] reposition ignored: %.0f studs in %.3fs (%.0f studs/s)", move.Magnitude, dt, speed)
		wrongFor, wrongStuds, offLineFor, offSurfaceFor, stallFor, stillFor = 0, 0, 0, 0, 0, 0
		-- Judge nothing off an invalid sample, but do NOT retire a latch on it either: a rescue is not
		-- the player driving back onto the racing line.
		return if wrongLatched then "wrongWay" else nil
	end

	local node = p.positions[nodeIdx]
	local offBy = (Vector3.new(pos.X, 0, pos.Z) - Vector3.new(node.X, 0, node.Z)).Magnitude
	offLineFor = if offBy > OFF_LINE_STUDS then offLineFor + dt else 0

	-- Read off the sim's own smoothed multiplier (SurfaceState), never a raycast of our own: the
	-- precedence that decides what a surface is worth lives in SurfaceFollow, and a second copy here
	-- would disagree with the speed the player is actually losing the first time either one changes.
	if SurfaceState.slow(kart) then
		offSurfaceFor += dt
	else
		offSurfaceFor = math.max(0, offSurfaceFor - dt * OFF_SURFACE_CLEAR_RATE)
	end

	if speed < AFK_SPEED then
		stillFor += dt
	else
		stillFor = 0
	end

	-- Tangent at our own TRACKED coordinate, not RoadPath.headingAt: that re-scans for the spatially
	-- nearest node, which on a hairpin is the one on the other leg, pointing the opposite way — a
	-- false wrong-way call at exactly the corner that needs the arrows most.
	local _, heading = pointAhead(p, curS, 0)

	-- Forward progress along the road, studs/s, as the driver's own travel projected on that tangent.
	-- NOT the node-index delta it used to be: on a client the chain is a partial, streamed subset, so
	-- its mean spacing (the units-to-studs factor) is inflated by the long segment that closes the
	-- gap, and every threshold measured through it drifted. Projection needs no such factor.
	--
	-- Computed at any speed, because it answers "have they got back yet?" and that answer must not
	-- depend on them being quick about it.
	local along = if heading then move:Dot(heading) / dt else 0
	local dot = if heading and move.Magnitude > 1e-4 then (move / move.Magnitude):Dot(heading) else 0

	if speed < MIN_SPEED then
		stallFor = 0
	else
		if heading and not wrongLatched then
			if dot < WRONG_DOT then
				wrongFor += dt
				-- `along` is negative here by definition, so this accumulates studs covered back UP
				-- the track — the half of the test that a brief nudge backwards can never satisfy.
				wrongStuds -= math.min(along, 0) * dt
			elseif dot > FORWARD_DOT then
				wrongFor, wrongStuds = 0, 0
			end
		end
		stallFor = if along < STALL_STUDS_PER_SEC then stallFor + dt else 0
	end

	probe.speed, probe.dot, probe.along = speed, dot, along
	probe.heading, probe.offBy = heading ~= nil, offBy
	probe.surf = SurfaceState.multiplier(kart) or 1
	probe.nodes, probe.idx, probe.s = #p.positions, nodeIdx, curS

	-- WRONG WAY LATCHES, and only DRIVING BACK clears it.
	--
	-- It used to clear on the mere absence of the wrong signal, which made it useless: `wrongFor`
	-- reset below MIN_SPEED, and slowing down is the first thing anybody does to turn around — so the
	-- warning vanished two seconds in, while the player was still pointing backwards and had not moved
	-- an inch back up the track. Recovery therefore has to be a POSITIVE fact (sustained forward
	-- progress along the chain), not the disappearance of a negative one.
	if wrongLatched then
		wrongFor, wrongStuds = 0, 0
		if along >= RECOVER_STUDS_PER_SEC then
			recoveredFor += dt
		end
		-- Deliberately not reset when they dip below the rate: a driver creeping back round deserves
		-- to keep the credit, or a three-point turn re-arms the banner it just earned its way out of.
		if recoveredFor >= RECOVER_TIME or stillFor >= WRONG_STILL_CLEAR then
			-- ...and the stillness door, so a kart parked facing backwards is not held under a red
			-- screen forever. Past that they are STOPPED, not going the wrong way, and the arrows say
			-- the rest without words. Sized well above a normal turnaround.
			wrongLatched, wrongFor, recoveredFor, wrongHeldFor = false, 0, 0, 0
		else
			wrongHeldFor += dt
			return "wrongWay"
		end
	else
		local limit = wrongLimit()
		if wrongFor >= limit.time and wrongStuds >= limit.studs then
			wrongLatched, recoveredFor, wrongHeldFor = true, 0, 0
			return "wrongWay"
		end
	end

	-- Both say OFF THE ROAD, because to the driver they are the same complaint: one is measured from
	-- the racing line, the other from what is under the wheels.
	if offLineFor >= OFF_LINE_TIME or offSurfaceFor >= OFF_SURFACE_TIME then
		return "offLine"
	elseif stillFor >= AFK_TIME then
		return "stopped"
	elseif stallFor >= STALL_TIME then
		return "stalled"
	end
	return nil
end

local function tick(dt: number)
	local found = sample(dt)
	-- /navarrow. sample() still RUNS under a preview -- it owns the tracked chain position, so skipping
	-- it would leave the real detector reading a stale one the moment the preview is switched off.
	if forced then
		found = forced
		wrongHeldFor += dt -- so the wash ramps as it does in a real one instead of sitting at its floor
	end
	if found then
		arrowsUntil = os.clock() + ARROW_HOLD
	end
	if found ~= reason then
		navLog("[NavArrow] %s -> %s | speed=%.0f dot=%+.2f along=%+.0f latched=%s recovered=%.2f",
			tostring(reason), tostring(found), probe.speed, probe.dot, probe.along,
			tostring(wrongLatched), recoveredFor)
		reason = found
		-- The steer assist turns them around while the latch is up (near-full authority in the
		-- tutorial); the wash and banner say why the wheel is fighting them.
		MobileAssist.setRecovery(found == "wrongWay")
		-- The panel wears the words of the reason that raised it, and shows for no other: `stopped` and
		-- `stalled` stay wordless, because both WRONG WAY and OFF THE ROAD would misdescribe them. It
		-- goes the instant its diagnosis does — it is a statement about the driver, and holding it
		-- after they have turned round makes it a false one. The arrows are not a statement, they are directions, and
		-- those stay useful for exactly as long as it takes to follow them (ARROW_HOLD).
		setPanel(found)
	end
	local limit = wrongLimit()
	if reason or wrongLatched or wrongFor > 0 then
		navLog("[NavArrow]   %-8s spd=%6.1f dot=%+.2f along=%+7.1f wrong=%.2f/%.2fs %5.0f/%.0fst head=%s off=%5.0f surf=%.2f/%.2fs node=%d/%d lane=%d/%d ptr=%s latch=%s rec=%.2f still=%.2f",
			tostring(reason), probe.speed, probe.dot, probe.along, wrongFor, limit.time, wrongStuds, limit.studs,
			tostring(probe.heading), probe.offBy, probe.surf, offSurfaceFor, probe.idx, probe.nodes, laneShown, ARROW_COUNT - 1,
			tostring(pointer ~= nil and pointer.Parent ~= nil), tostring(wrongLatched), recoveredFor, stillFor)
	end
	-- The lane keeps being laid through the hold, so it tracks the road the driver is now taking
	-- instead of freezing where they were when they were lost.
	if not reason and os.clock() >= arrowsUntil then
		clearArrows()
		return
	end
	if reason == "wrongWay" then
		local ramp = math.clamp(wrongHeldFor / WRONG_RAMP, 0, 1)
		HitVignette.pulse(WRONG_TINT, WRONG_STRENGTH_MIN + (WRONG_STRENGTH_MAX - WRONG_STRENGTH_MIN) * ramp, WRONG_HOLD)
	end
	local kart = localKart()
	local p, s = path, prevS
	if not (p and s and kart) then
		clearArrows()
		return
	end
	cachedKart = kart
	cachedIgnore = rayIgnore()
	local moved = laidAt == nil or (kart:GetPivot().Position - laidAt).Magnitude > REBUILD_MOVE
	if moved or not (container and container.Parent) then
		layArrows(p, s, kart)
	elseif pointer then
		-- The lane only re-lays per slot now, which is too coarse for the pointer's heading on a corner.
		refreshPointerDir(p, s, kart)
	end
end

-- Re-read the chain from the map. Cheap (one pass over the RoadNodes children) and it MUST be
-- repeated: the set of streamed-in nodes changes continuously as the player drives, so a single read
-- at the grid goes stale within a few hundred studs.
--
-- The tracked index is dropped every time, NOT carried over. Indices are positions in the ordered
-- array, not the authored Index, so when the streamed set shifts, entry 5 becomes a different node
-- entirely — carrying it over silently teleports the driver's tracked position. Zero makes
-- RoadPath.track re-scan, which is O(nodes) once a second and buys correctness with nothing.
local function loadPath()
	local gl = myGameLogic()
	if gl ~= pathFrom then
		Log.printf("[NavArrow] map -> %s", if gl then gl:GetFullName() else "nil")
		pathFrom = gl
		lastPos = nil
	end
	local before = if path then #path.positions else 0
	path = RoadPath.read(gl)
	local after = if path then #path.positions else 0
	-- Only when it CHANGES: this runs every PATH_REFRESH, and the node count is the one number that
	-- tells us how much of the chain has actually streamed in to this client.
	if after ~= before then
		Log.printf("[NavArrow] chain %d -> %d nodes streamed", before, after)
	end
	nodeIdx = 0
	prevS = nil
	pathAt = os.clock()
end

local function disarm()
	racing = false
	reason = nil
	forced = nil -- a preview never survives the race it was typed in
	wrongFor, wrongStuds, offLineFor, offSurfaceFor, stallFor, stillFor = 0, 0, 0, 0, 0, 0
	wrongLatched, recoveredFor, wrongHeldFor = false, 0, 0
	arrowsUntil = 0 -- or a lane held at the buzzer re-lays itself over the next race's opening seconds
	lastPos, prevS = nil, nil
	path, pathFrom = nil, nil
	cachedKart, cachedIgnore = nil, nil
	MobileAssist.setRecovery(false)
	setPanel(nil)
	clearArrows()
end

function NavArrowController:Init()
	local templates = SafeWait.path(ReplicatedStorage, { "Assets", "Templates" }, 20)
	local found = templates and templates:FindFirstChild("NavigationArrow")
	if found and found:IsA("Model") then
		template = found :: Model
	else
		warn("[NavArrow] Assets.Templates.NavigationArrow missing; road arrows disabled")
	end

	local frame = UI.wait("LostWarning", 20)
	if frame and frame:IsA("Frame") then
		panel = frame :: Frame
		frame.Visible = false
		panelFlash = captureFlash(frame :: Frame, WRONG_FLASH)
		local root = frame:FindFirstChild("Root")
		if root and root:IsA("GuiObject") then
			HudScale.attach(root, { min = 0.7, max = 1.0 })
			local title = root:FindFirstChild("Title")
			local message = root:FindFirstChild("Message")
			panelTitle = if title and title:IsA("TextLabel") then title else nil
			panelMessage = if message and message:IsA("TextLabel") then message else nil
		end
	else
		warn("[NavArrow] StarterGui.MatchUI.LostWarning missing; the wrong-way / off-road panel is disabled")
	end
end

function NavArrowController:Start()
	if not template then
		return
	end

	Network.onClient("RoundPhase", function(payload)
		local phase = type(payload) == "table" and payload.phase
		if phase ~= Enums.Phase.Racing then
			disarm()
			return
		end
		racing = true
		-- The arena's map is cloned in around the phase change; re-resolving every tick covers a
		-- late one without a guessed delay here.
		pathFrom = nil
		loadPath()
		Log.printf("[NavArrow] armed: template=%s path=%s", tostring(template ~= nil),
			if path then #path.positions .. " nodes" else "NONE (no RoadNodes reachable)")
	end)

	-- /navarrow <reason|off>, from AdminCommands. Holds one reason down so every surface can be looked
	-- at without earning it: it runs the SAME tick, so what you see is the real thing and not a mock.
	Network.onClient("NavArrowPreview", function(payload)
		local wanted = type(payload) == "table" and payload.reason
		forced = if type(wanted) == "string" and wanted ~= "" then wanted else nil
		if not forced then
			wrongHeldFor = 0
			if not racing then
				disarm()
			end
		end
		Log.printf("[NavArrow] preview -> %s", tostring(forced))
	end)

	-- The pointer rides the camera, so it updates per frame; everything else is fine on the poll.
	RunService.RenderStepped:Connect(function(dt)
		if not reason then
			return
		end
		if pointer then
			updatePointer(dt)
		end
		local now = os.clock()
		if panel and panel.Visible then
			drawFlash(panelFlash, now)
		end
	end)

	local lastAt = os.clock()
	-- `racing or forced` WAS the body's own first test, so it becomes the gate: outside a race this woke
	-- up ten times a second to ask that question and go back to sleep, for the whole session. A preview
	-- sets `forced`, which is how the panels stay checkable from the lobby.
	Loop.every(SAMPLE_INTERVAL, function()
		local now = os.clock()
		-- Clamped: a hitch, a resumed tab, or the loop unparking must not hand the rate math a huge dt,
		-- and the floor keeps a division safe.
		local dt = math.clamp(now - lastAt, 1 / 120, 0.5)
		lastAt = now
		-- The arrows still need a map: with no RoadNodes reachable tick() lays none and says so.
		if not path or now - pathAt >= PATH_REFRESH then
			loadPath()
		end
		if path or forced then
			tick(dt)
		end
	end, {
		active = function()
			return racing or forced
		end,
	})
end

return NavArrowController
