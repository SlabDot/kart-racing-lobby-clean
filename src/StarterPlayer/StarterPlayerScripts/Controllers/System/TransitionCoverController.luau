--!strict
--@title: TransitionCoverController
--[[@description:
	The cover shown whenever the player is moved between areas of the world -- lobby to training, the
	arena back to the lobby, and so on. Each of those is a pivot across the map into somewhere still
	streaming, so without this you watch the destination assemble around you.

	It covers a change of PLACE, not of zone: queue and garage are the lobby with a menu over them, so
	moving between those three teleports nobody and must not blink the screen.

	It holds until the ground under you exists rather than for a fixed beat.

	`show()` / `hide()` drive the same screen by hand, for a wait that isn't a teleport at all -- the
	matchmaking hold being the reason it exists. `cover()` is the same hold but yields until the screen
	is solid and hands back its release, for a cut the caller makes itself (the garage).

	Art is authored at StarterGui.ZoneCover.
]]

local Players = game:GetService("Players")
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Zones = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Zones"))
local Network = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Network"))
local DriverSeat = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Kart")
	:WaitForChild("Util"):WaitForChild("DriverSeat"))
local MatchScene = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("MatchScene"))
local MatchLayer = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("MatchLayer"))
local MapReady = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("MapReady"))
local KartPlacement = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Kart")
	:WaitForChild("Util"):WaitForChild("KartPlacement"))

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local PlayerState = require(SharedUI:WaitForChild("PlayerState"))
local ScreenFade = require(SharedUI:WaitForChild("ScreenFade"))

local TransitionCoverController = {}

local player = Players.LocalPlayer

-- Which physical part of the world each zone puts you in. Zones that share a place are the same room
-- with different UI over it; only a change of PLACE is a teleport worth covering.
local PLACE: { [string]: string } = {
	[Zones.Zone.Lobby] = "lobby",
	[Zones.Zone.Queue] = "lobby",
	-- NOT its own place, but it IS covered: KartShowcaseController drives this same screen by hand
	-- through cover(), which yields until solid so the camera jump across the map happens unseen.
	-- Keying it to the zone instead can only ever be LATE -- InGarage round-trips through the server,
	-- so the attribute lands after the camera has already moved.
	[Zones.Zone.Garage] = "lobby",
	[Zones.Zone.Training] = "training",
	[Zones.Zone.Match] = "arena",
	[Zones.Zone.Spectate] = "arena",
}

-- The cover is a WIPE, not a fade. The backdrop gradient ramps from opaque to clear over t 0->0.3 and
-- clamps outside that, so shifting its Offset drags a hard edge across the screen: at +1 every pixel
-- samples t<=0 and the screen is solid, at -0.5 every pixel samples t>=0.5 and it is gone.
local COVERED = 1
local CLEAR = -0.5

-- The wheel crosses the screen right to left over the WHOLE cover, so its position IS how far along
-- the load is. It is not pinned to the gradient's edge -- at COVERED that edge is off the right of
-- the screen, which is what made the wheel invisible for the entire wait.
local WHEEL_START = 0.92 -- just inside the right edge
local CREEP_TO = 0.22 -- the crawl decelerates toward here and never quite arrives
local WHEEL_END = -0.25 -- off the left edge, where it leaves
local CREEP_TAU = 1.4 -- seconds; bigger = slower crawl
-- The background is LOCKED to the wheel during the crawl: its edge sits this far ahead, and the two
-- then travel at exactly the same speed rather than one being a scaled fraction of the other. 0.08
-- puts the edge at 1.20 when the wheel starts at 0.92, which is fully covered.
local GRAD_LEAD = 0.08

-- The cover fades ON rather than cutting to black. A hard cut to a full-screen black is a jolt every
-- time you walk through a door, and the server holds its teleport for TrainingService.COVER_LEAD so
-- the fade is finished before the world changes underneath it.
local FADE_IN = 0.2
local WIPE_OUT = 0.45 -- the finish: gradient wipes away as the wheel completes its run off the left
local MIN_HOLD = 0.2 -- floor only; the real gate is grounded(), so a cold stream still waits longer
-- ...and a beat AFTER the gate opens, long enough that a gate flapping for a frame does not release.
-- Measured from when the gate FIRST reads ready; a gate that flaps restarts it.
local ARRIVAL_SETTLE = 0.15
-- The beat every release waits, whichever path it came in by (see lower). This is the one the player
-- actually feels on a warm lobby <-> garage <-> training trip, where nothing else is holding.
local BASE_HOLD = 0.15
local MAX_HOLD = 12 -- a cover that can trap the player is worse than one that lifts too early
-- The wheel ROLLS: its rotation comes from how far it has travelled, not from a clock, so it turns
-- slowly while creeping and fast during the wipe. Travelling left rolls it counter-clockwise, which
-- is negative Rotation -- the old fixed positive rate spun it forwards while it moved backwards.
-- IDLE_SPIN is on top of that, because the crawl decelerates toward an asymptote: with rolling alone
-- a long load ends with a wheel that has stopped turning, which reads as a hang rather than a wait.
local IDLE_SPIN = 70 -- deg/sec, floor
local SLOW_AFTER = 1.2 -- when a load stops being a transition and becomes a wait worth explaining
local SLOW_FADE = 0.3
local SOUND_FADE = 0.22 -- the cue outlasts a warm load; ramp it out instead of cutting it
-- A hand-driven hold is the caller's to release, but a caller that errors between show and hide must
-- not leave the player staring at a wheel. Was 45s, which is not a failsafe -- it is long enough that
-- the player has already quit. This is the HARD stop; the graces below are the polite ones.
local MANUAL_LIMIT = 15
-- How long we wait for the server's "settle" before releasing the screen ourselves. Longer than the
-- slowest legitimate move (a training entry can spend ~1s on the cover ack plus up to 3s waiting for a
-- character) and far shorter than a player's patience.
local SERVER_RELEASE_GRACE = 8

-- DIAGNOSTICS. Own switch (`Kart_CoverLog`), not DebugFlags/LogVerbose -- that arms every Kart_* flag
-- and buries this under the pose spam. Set Kart_CoverLog to trace a transition end to end.
local LOG_ATTR = "Kart_CoverLog"

local function clog(fmt: string, ...: any)
	if workspace:GetAttribute(LOG_ATTR) == true then
		print("[Cover] " .. string.format(fmt, ...))
	end
end

local gui: ScreenGui?
local gradient: UIGradient?
local fadeRoot: GuiObject?
local slowPanel: GuiObject?
local tipLabel: TextLabel?
local lastWheelX = 0
local marks: { { node: ImageLabel, restX: number, y: UDim } } = {}
local tips: { string } = {}

local spin: RBXScriptConnection?
local cue: Sound?
local sweeping: thread?
local currentProgress = 0
local creep: RBXScriptConnection?
local wheelX = WHEEL_START
-- Bumped by every raise and every release. A hold loop compares against it before touching the
-- screen, so a run that has been superseded retires quietly instead of fading out its successor.
local generation = 0
local up = false
local manual = false
-- A base hold already running. lower() yields now, so two callers (the manual closure and the hold
-- loop's own release) could otherwise stack two waits and two wipes on one cover.
local lowering = false
local solidAt = 0

local function loadTips()
	local loading = ReplicatedFirst:FindFirstChild("Loading")
	local holder = loading and loading:FindFirstChild("Background")
	local inner = holder and holder:FindFirstChild("LocalScript")
	local mod = inner and inner:FindFirstChild("Tips")
	if not (mod and mod:IsA("ModuleScript")) then
		return
	end
	local ok, pool = pcall(require, mod)
	if not (ok and type(pool) == "table") then
		return
	end
	local gotAll, bag = pcall((pool :: any).all)
	if gotAll and type(bag) == "table" then
		for _, line in bag do
			if type(line) == "string" then
				table.insert(tips, line)
			end
		end
	end
end

local function bind(): boolean
	if gui then
		return true
	end
	local found = UI.get("ZoneCover") or player:WaitForChild("PlayerGui"):FindFirstChild("ZoneCover")
	if not (found and found:IsA("ScreenGui")) then
		return false
	end
	local background = found:FindFirstChild("Background")
	local backdrop = background and background:FindFirstChild("Background")
	local grad = backdrop and backdrop:FindFirstChildOfClass("UIGradient")
	if not grad then
		warn("[TransitionCover] ZoneCover.Background.Background has no UIGradient; the wipe is disabled")
		return false
	end
	gui = found :: ScreenGui
	gradient = grad
	-- fadeTree needs a GuiObject, and a ScreenGui is not one -- the Background frame is the root of
	-- everything the cover draws, so it is what fades.
	fadeRoot = if background and background:IsA("GuiObject") then background else nil
	local panel = background and background:FindFirstChild("Slow")
	slowPanel = if panel and panel:IsA("GuiObject") then panel else nil
	local tip = panel and panel:FindFirstChild("Tip")
	tipLabel = if tip and tip:IsA("TextLabel") then tip else nil

	-- Rest positions are read from the art, not written into it: the wheel parks where the designer
	-- put it and only moves once the wipe's edge reaches it.
	local logo = background and background:FindFirstChild("Logo")
	if logo then
		for _, name in { "Wheel", "Flame" } do
			local node = logo:FindFirstChild(name)
			if node and node:IsA("ImageLabel") then
				table.insert(marks, { node = node, restX = node.Position.X.Scale, y = node.Position.Y })
			end
		end
	end
	return true
end

-- `gradP` 0 = covered, 1 = clear. `x` is where the wheel is, in screen widths. Two numbers rather
-- than one because they move on different clocks: the wheel crawls for as long as the load takes,
-- the gradient only runs once the load is done.
-- Half the wheel's width as a fraction of the screen, measured live so a resize or a restyle in
-- Studio is picked up without a matching constant here.
local function wheelRadius(): number
	local lead = marks[1]
	if not lead then
		return 0
	end
	local parent = lead.node.Parent
	local across = if parent and parent:IsA("GuiObject") then (parent :: GuiObject).AbsoluteSize.X else 0
	if across > 0 then
		return (lead.node.AbsoluteSize.X / across) / 2
	end
	return lead.node.Size.X.Scale / 2 -- before first layout
end

local function applyState(gradP: number, x: number)
	currentProgress = gradP
	local grad = gradient
	if grad then
		grad.Offset = Vector2.new(COVERED + (CLEAR - COVERED) * gradP, 0)
	end
	local lead = marks[1]
	for _, mark in marks do
		-- Marks keep their authored spacing: the flame sits a fixed distance from the wheel, and
		-- driving both to the same x would collapse the mark into itself.
		local at = x + (if lead then mark.restX - lead.restX else 0)
		mark.node.Position = UDim2.new(at, 0, mark.y.Scale, mark.y.Offset)
	end

	-- Roll the distance just travelled: arc = distance / radius. Only the wheel; the flame is a
	-- decal riding along, and spinning it would read as a pinwheel.
	if lead and not UIAnim.isReduced() then
		local r = wheelRadius()
		if r > 0 then
			lead.node.Rotation = (lead.node.Rotation + math.deg((x - lastWheelX) / r)) % 360
		end
	end
	lastWheelX = x
end

local function easeInOut(t: number): number
	return if t < 0.5 then 4 * t * t * t else 1 - (-2 * t + 2) ^ 3 / 2
end

-- Cancelable: a run in flight when the next one starts must not keep writing behind it.
local function run(duration: number, onFrame: (number) -> (), onDone: (() -> ())?)
	if sweeping then
		task.cancel(sweeping)
		sweeping = nil
	end
	sweeping = task.spawn(function()
		local started = os.clock()
		while true do
			local t = (os.clock() - started) / duration
			if t >= 1 then
				break
			end
			onFrame(easeInOut(t))
			RunService.RenderStepped:Wait()
		end
		onFrame(1)
		sweeping = nil
		if onDone then
			onDone()
		end
	end)
end

-- Only past SLOW_AFTER. A warm transition is under a second end to end, and a tip that appears for
-- 200ms is a flicker nobody can read -- so this is what a WAIT looks like, not what a move looks like.
local function showSlow()
	local panel = slowPanel
	if not panel or panel.Visible then
		return
	end
	if tipLabel and #tips > 0 then
		(tipLabel :: TextLabel).Text = tips[math.random(1, #tips)]
	end
	panel.Visible = true
	UIAnim.fadeTree(panel, 1, 0)
	UIAnim.fadeTree(panel, 0, SLOW_FADE)
end

local function hideSlow()
	if slowPanel then
		(slowPanel :: GuiObject).Visible = false
	end
end

local function stopCreep()
	if creep then
		creep:Disconnect()
		creep = nil
	end
end

-- The wheel never waits. While the destination loads it keeps crawling left, decelerating toward
-- CREEP_TO but never arriving -- the classic indeterminate-progress shape, because nothing here knows
-- how long streaming will take. The background is pinned to the wheel by GRAD_LEAD, so the two move
-- as one rigid object at one speed.
local function startCreep()
	stopCreep()
	local started = os.clock()
	creep = RunService.RenderStepped:Connect(function()
		local t = os.clock() - started
		wheelX = WHEEL_START + (CREEP_TO - WHEEL_START) * (1 - math.exp(-t / CREEP_TAU))
		-- Offset derived FROM the wheel, so a change to the crawl needs no matching change here.
		local offset = math.min(COVERED, wheelX + GRAD_LEAD)
		applyState((COVERED - offset) / (COVERED - CLEAR), wheelX)
	end)
end

local function stopSpin()
	if spin then
		spin:Disconnect()
		spin = nil
	end
end

-- Only the idle floor lives here; the real rotation comes from rolling in applyState.
local function startSpin()
	stopSpin()
	local wheel = marks[1] and marks[1].node
	if not wheel or UIAnim.isReduced() then
		return
	end
	spin = RunService.RenderStepped:Connect(function(dt)
		wheel.Rotation = (wheel.Rotation - dt * IDLE_SPIN) % 360
	end)
end

local function stopCue()
	local sound = cue
	cue = nil
	if not sound then
		return
	end
	task.spawn(function()
		local from = sound.Volume
		local started = os.clock()
		while sound.Parent do
			local t = (os.clock() - started) / SOUND_FADE
			if t >= 1 then
				break
			end
			sound.Volume = from * (1 - t)
			RunService.RenderStepped:Wait()
		end
		sound:Stop()
		sound:Destroy()
	end)
end

-- ASK THE ENGINE, don't re-derive it. This used to raycast 300 studs down and call any hit "ground",
-- which is true of somebody in mid-fall through a lobby that has not streamed -- so the cover lifted
-- while LobbySpawnService was still hauling them back onto the pad (it calls a landing held only within
-- 5 studs, and keeps correcting for 6s), and the yank happened in full view.
--
-- FloorMaterial is the character controller's OWN answer to "am I standing on something" (Air when it is
-- not), so it cannot disagree with the physics the player is watching. GameplayPaused is the streaming
-- half: with StreamingIntegrityMode PauseOutsideLoadedArea the engine freezes a player who is outside the
-- loaded area, and lifting the cover on a frozen player shows them the exact hole this screen exists to
-- hide. Neither has a magic distance in it.
-- Returns the reason as well as the answer: "the cover sat there for twelve seconds" is unactionable
-- without knowing WHICH gate was holding it, and that is the whole question when one overstays.
-- HAS THE WORLD UNDER THIS KART ARRIVED? Being mounted is the arrival for a rider welded into an
-- anchored seat, but it is not evidence of anything having streamed: the server seats you after a
-- prefetch that is bounded and logs "spawning anyway" / "entering anyway" when it expires, which on a
-- slow device is the exact arrival this screen must not lift on. So ask the world (MapReady) instead
-- of taking the mount as proof. SnapPosition, not the Body: a drawn rider's kart is parked server-side
-- until their own client draws it, and the parking lot has no floor.
-- Reused, not rebuilt: this runs on the hold's 0.05s poll. Only our OWN kart and body can be under a
-- ray dropped from our own position, so the other karts on the grid never need excluding.
local ignore: { Instance } = {}

local function kartArrived(kart: Model): (boolean, string)
	local at = KartPlacement.position(kart)
	if not at then
		return false, "the kart has no position yet"
	end
	ignore[1] = kart
	ignore[2] = player.Character
	if ignore[2] == nil then
		table.remove(ignore, 2)
	end
	local layer = MatchLayer.perceivedLayer(player)
	if not MatchLayer.isMatch(layer) then
		-- Training and the lobby have no GameLogic contract to test; their floor is the whole gate.
		if MapReady.ground(at, ignore) then
			return true, "the ground under the kart has streamed"
		end
		return false, "no ground under the kart yet"
	end
	local arena = MatchLayer.arenaFor(layer)
	return MapReady.check(arena and arena:FindFirstChild("GameLogic"), at, ignore)
end

local function grounded(): (boolean, string)
	if player.GameplayPaused then
		return false, "GameplayPaused (outside the loaded area)"
	end
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		-- A DRAWN RIDER HAS NO CHARACTER AT ALL, by design and for as long as they are in a kart
		-- (PlayerRider stows it). That is the same reasoning as the mount check below, one step
		-- earlier: their kart standing in the world IS the arrival, and there is no humanoid left to
		-- ask about floors. Without this the gate answered "no humanoid" forever and every trip INTO
		-- training or onto a grid held the cover to MAX_HOLD -- the exact symptom the mount check was
		-- added to fix, reappearing once the rider stopped being a character.
		local kart = MatchScene.findByOwner(player.UserId)
		if kart and kart.Parent then
			return kartArrived(kart)
		end
		return false, "no humanoid"
	end
	-- A KART ARRIVAL IS NOT STANDING ON ANYTHING. The rider is welded into an anchored seat, so
	-- FloorMaterial reads Air for as long as they are mounted -- which held this cover to MAX_HOLD on
	-- every trip into training and onto the grid. Being mounted IS the arrival, and it is a stronger
	-- answer than ground contact: the server only seats you after its own bounded prefetch has waited
	-- for your client to stream the place (TrainingService.awaitTrainingArea, Match's grid prefetch).
	-- Asked through DriverSeat because Humanoid.Sit alone is not it -- the weld and the zeroed
	-- WalkSpeed hold a rider the engine has already cleared Sit on (see DriverMount's header).
	if DriverSeat.mountHolds(humanoid :: Humanoid) then
		local kart = MatchScene.findByOwner(player.UserId)
		if kart and kart.Parent then
			return kartArrived(kart)
		end
		return true, "mounted on a kart"
	end
	local floor = (humanoid :: Humanoid).FloorMaterial
	if floor == Enum.Material.Air then
		return false, "no floor under the character"
	end
	return true, `standing on {floor.Name}`
end

local function raise(): number?
	if not bind() then
		return nil
	end
	generation += 1
	local token = generation
	clog("raise gen=%d (%s)", token, if up then "already up, reusing" else `fading in over {FADE_IN}s`)
	if up then
		return token
	end
	-- When the screen finishes going opaque. The server's ack waits on THIS rather than a flat FADE_IN,
	-- so a cover that is already up answers immediately instead of spending another fade's worth of the
	-- player's time holding a teleport behind a screen that was solid all along.
	solidAt = os.clock() + FADE_IN
	up = true
	-- A raise landing inside the previous lower()'s wipe must silence it: the sweep's per-frame
	-- writes (and its final full-CLEAR frame) would drag the fresh cover back off the screen it
	-- was just asked to hide.
	if sweeping then
		task.cancel(sweeping)
		sweeping = nil
	end
	local wasDown = not (gui :: ScreenGui).Enabled
	;(gui :: ScreenGui).Enabled = true
	wheelX = WHEEL_START
	lastWheelX = WHEEL_START -- or the first frame rolls the wheel by a whole screen width
	hideSlow()
	applyState(0, wheelX)
	-- Fade ON rather than cut. The teleport is held back by the server for roughly this long, so the
	-- screen is already covered by the time the world changes underneath it.
	if fadeRoot then
		-- Snap-to-invisible only from a genuinely down cover. On a mid-wipe re-raise the tree still
		-- partly covers the screen, and the snap would flash the world for a frame -- fade in from
		-- wherever it already is instead.
		if wasDown then
			UIAnim.fadeTree(fadeRoot :: GuiObject, 1, 0)
		end
		UIAnim.fadeTree(fadeRoot :: GuiObject, 0, FADE_IN)
	end
	startSpin()
	startCreep()
	stopCue()
	cue = UiSound.play("Wheel Spin", 0.6)
	return token
end

-- Forward-declared: lower() spawns the base hold and calls this once it expires.
local wipe: (token: number) -> ()

local function lower(token: number)
	if token ~= generation or not up then
		clog("lower gen=%d IGNORED (current gen=%d, up=%s)", token, generation, tostring(up))
		return
	end
	-- BASE HOLD, on EVERY release path -- and OFF-THREAD, because hide() is public and its callers do
	-- not expect to block. holdThenLower's settle only covers the grounded-gated route; hide() and the
	-- manual closure call straight in here, which is most of the lobby/garage trips, so the extra beat
	-- has to live at the one place they all pass through.
	if lowering then
		clog("lower gen=%d IGNORED -- a base hold is already running", token)
		return
	end
	lowering = true
	clog("lower gen=%d -- base hold %.2fs", token, BASE_HOLD)
	task.spawn(function()
		local t0 = os.clock()
		while os.clock() - t0 < BASE_HOLD do
			if token ~= generation then
				lowering = false
				clog("lower gen=%d abandoned in base hold after %.2fs -- gen=%d owns the screen now",
					token, os.clock() - t0, generation)
				return
			end
			task.wait(0.05)
		end
		local waitedFor = os.clock() - t0
		lowering = false
		if token ~= generation or not up then
			clog("lower gen=%d dropped after its %.2fs hold (gen=%d, up=%s)",
				token, waitedFor, generation, tostring(up))
			return
		end
		clog("lower gen=%d -- wiping after %.2fs hold", token, waitedFor)
		wipe(token)
	end)
end

wipe = function(token: number)
	up = false
	manual = false
	stopCue()
	-- Pick the wheel up mid-crawl and carry it the rest of the way, while the gradient wipes off
	-- behind it. The wheel never stops or restarts: the crawl and the finish are one continuous run
	-- to the left, and only their speed differs.
	stopCreep()
	local fromX = wheelX
	-- FROM where the crawl left the gradient, not from 0: the background has already been dragged
	-- part of the way by the wheel, and restarting it at covered would jerk it backwards.
	local fromP = currentProgress
	run(WIPE_OUT, function(q)
		wheelX = fromX + (WHEEL_END - fromX) * q
		applyState(fromP + (1 - fromP) * q, wheelX)
	end, function()
		if token == generation and not up then
			stopSpin()
			hideSlow()
			if gui then
				(gui :: ScreenGui).Enabled = false
			end
		end
	end)
end

-- The grounded-gated wait, then the wipe. Split out of playAuto because a SERVER-driven transition
-- raises the screen before it touches the world, so its wait has to start when the server says the move
-- is DONE -- starting it at the raise would gate on ground the player has not left yet and clear the
-- screen a beat before the teleport it exists to hide.
-- The generation whose hold loop is live. playAuto may already be polling when settle() hands the same
-- cover over, and two loops on one generation both run to the end and both call lower.
local holdingGen = 0

local function holdThenLower(token: number)
	if holdingGen == token then
		return
	end
	holdingGen = token
	task.spawn(function()
		local started = os.clock()
		local lastWhy = ""
		local released = false
		local readyAt: number? = nil
		-- Poll rather than wait on a signal: streaming has no "this area is ready" event, and the
		-- honest question is whether there is ground under the character yet.
		while os.clock() - started < MAX_HOLD do
			if token ~= generation then
				-- Retires WITHOUT lowering, on purpose: a newer cover owns the screen and it is that
				-- one's job to clear it. Logged because if the successor never releases, this line is
				-- where a screen that stayed up forever went quiet.
				clog("hold gen=%d retired at %.2fs -- superseded by gen=%d", token, os.clock() - started, generation)
				return
			end
			local waited = os.clock() - started
			local ready, why = grounded()
			if why ~= lastWhy then
				lastWhy = why
				clog("hold gen=%d @%.2fs: %s", token, waited, why)
			end
			if ready then
				readyAt = readyAt or os.clock()
			else
				-- Lost it again (a rebuild, a stream-out): the settle is about a STABLE arrival, so it
				-- starts over rather than counting time the player was not actually there.
				readyAt = nil
			end
			if waited >= MIN_HOLD and readyAt and os.clock() - readyAt >= ARRIVAL_SETTLE then
				clog("hold gen=%d releasing after %.2fs (%s, settled %.2fs)",
					token, waited, why, os.clock() - readyAt)
				released = true
				break
			end
			if waited >= SLOW_AFTER then
				showSlow()
			end
			task.wait(0.05)
		end
		if not released then
			-- ALWAYS SPEAKS, not behind the log attribute: this is the screen lifting onto a world that
			-- never arrived -- the player is about to be shown the hole this cover exists to hide -- and
			-- for as long as it was a gated print, the only report of it was a player saying the map
			-- didn't load. `lastWhy` names which gate was still holding, which is the whole question.
			warn(string.format("[Cover] lifted on an unfinished world: held the full %.0fs and the last"
				.. " gate was still %q", MAX_HOLD, lastWhy))
		end
		lower(token)
	end)
end

local function playAuto()
	if manual or up then
		return -- a hand-driven hold, or an in-flight cover, owns the screen
	end
	local token = raise()
	if not token then
		return
	end
	holdThenLower(token)
end

-- PUBLIC --------------------------------------------------------------------

local function armManualLimit(token: number)
	task.delay(MANUAL_LIMIT, function()
		if manual and token == generation then
			-- Reaching this means nobody released the hold. Whoever raised it owns that.
			warn(`[TransitionCover] manual hold gen={token} ran past {MANUAL_LIMIT}s with no release; dropping it so the player is not stuck`)
			lower(token)
		end
	end)
end

-- Hold the cover open until hide(). For a wait that is not a teleport -- matchmaking searching for
-- players is the case this exists for.
-- Returns the raise's token so the caller can release exactly the cover it put up (see settle).
function TransitionCoverController.show(_label: string?): number?
	local token = raise()
	if not token then
		return nil
	end
	clog("show gen=%d -- manual hold, waits for a release", token)
	manual = true
	showSlow() -- a hand-driven hold is a wait by definition; nothing to escalate into
	armManualLimit(token)
	return token
end

-- Hold the cover open and YIELD until the screen is solid, for a caller whose next act is a cut it
-- must not be seen making -- the garage's camera jump across the map is the case this exists for.
-- Returns the release; calling it wipes away. Unlike show(), the wait card only appears if the caller
-- turns out to be slow, because a move is not a wait and a tip that flashes for 200ms is noise.
-- Falls back to ScreenFade's plain black when the authored art is missing, so a caller can hand its
-- cut over unconditionally.
function TransitionCoverController.cover(): () -> ()
	local token = raise()
	if not token then
		local tk = ScreenFade.fadeOut()
		return function()
			ScreenFade.fadeIn(nil, tk)
		end
	end
	manual = true
	armManualLimit(token)
	task.delay(SLOW_AFTER, function()
		if manual and token == generation then
			showSlow()
		end
	end)
	task.wait(FADE_IN)
	return function()
		-- A superseded session must not wipe away its replacement's cover; lower() already refuses a
		-- stale token, and clearing `manual` here would let playAuto stomp the newer hold.
		if token ~= generation then
			return
		end
		manual = false
		lower(token)
	end
end

-- THE MOVE IS DONE. A server-driven transition holds this screen from before it touches the world, so
-- something has to say when the player is actually somewhere -- only the server knows. Every client-side
-- guess at it breaks a case: "is there ground under me" is true of a player who has not left yet, and
-- "have I moved" is false for a spectator whose body never does.
-- `token` is the raise this release belongs to (show() hands it back). A DELAYED release must carry one
-- or it can clear a cover somebody else raised in the meantime -- the caller means "release the screen I
-- put up", never "release whatever is up now".
function TransitionCoverController.settle(token: number?)
	if not up then
		clog("settle IGNORED -- no cover is up")
		return
	end
	if token and token ~= generation then
		clog("settle gen=%d IGNORED -- superseded by gen=%d", token, generation)
		return
	end
	clog("settle gen=%d -- handing to the grounded gate", generation)
	manual = false
	holdThenLower(generation)
end

function TransitionCoverController.hide()
	if not manual then
		return
	end
	manual = false
	lower(generation)
end

function TransitionCoverController.isUp(): boolean
	return up
end

function TransitionCoverController:Init()
	loadTips()

	local previous = PlayerState.get()
	-- observe() fires immediately with the current zone; `previous` is already that value, so the boot
	-- call falls out of the guard below rather than covering the screen over the loading screen.
	PlayerState.observe(function(zone)
		local was = previous
		previous = zone
		if was == zone or PLACE[was] == PLACE[zone] then
			return
		end
		-- Being CLAIMED by a match moves nobody: the body stands in the lobby through the vote, and the
		-- grid mount that finally travels happens with the zone already Match. The ballot opens in the
		-- same frame as the claim, so all this wipe ever did was swallow the map vote a beat after it
		-- appeared. The way back out is covered by the server, from before teardown touches anything.
		if zone == Zones.Zone.Match then
			clog("zone %s -> %s -- a claim moves nobody; no cover", was, zone)
			return
		end
		-- Reaching here uncovered means the transition never went through the server's "show", so
		-- its fade starts behind the move by construction.
		clog("zone %s -> %s%s", was, zone,
			if up then " (already covered, good)" else " -- NOT pre-covered, this will be late")
		playAuto()
	end)
end

function TransitionCoverController:Start()
	-- /cover [seconds] — the animation is otherwise only reachable by actually travelling between
	-- areas, which is a slow way to look at a wipe.
	Network.onClient("ZoneCover", function(arg)
		-- COVER FIRST, MOVE SECOND. A server-driven teleport cannot rely on the Zone attribute to raise
		-- this: the client only learns about the move AFTER the server has decided to make it, and then
		-- spends FADE_IN fading in -- so the teleport landed inside the fade and the player watched their
		-- own camera jump before the screen arrived.
		if arg == "show" then
			local at = os.clock()
			local token = TransitionCoverController.show()
			-- THE CLIENT OWNS ITS OWN SCREEN. The server's "settle" is an optimisation -- it knows the
			-- exact moment the move finished -- but it is a message, and a message can be late, dropped,
			-- or never sent because the flow that owed it threw. Waiting on one is how a player on a bad
			-- connection eats a black screen. So arm our own release too: whichever lands first wins, and
			-- the token makes the loser a no-op.
			if token then
				task.delay(SERVER_RELEASE_GRACE, function()
					clog("no release from the server after %.0fs -- settling ourselves", SERVER_RELEASE_GRACE)
					TransitionCoverController.settle(token)
				end)
			end
			-- Answer when the screen is SOLID, not when it was asked for: the server holds its teleport
			-- on this ack, and a fade still running is a teleport the player watches happen. Already
			-- opaque means already an answer -- no reason to make the server wait out a second fade.
			local left = math.max(0, solidAt - os.clock())
			clog("server asked for a cover; solid in %.2fs", left)
			task.delay(left, function()
				clog("solid after %.2fs -- acking, server may move now", os.clock() - at)
				Network:FireServer("ZoneCoverReady")
			end)
			return
		end
		-- The move is done; hand the screen back to the ordinary grounded-gated wipe.
		if arg == "settle" then
			clog("server released the cover (move done); handing to the grounded gate")
			TransitionCoverController.settle()
			return
		end
		if arg == "hide" then
			clog("server hid the cover")
			TransitionCoverController.hide()
			return
		end
		-- /cover [seconds] — the animation is otherwise only reachable by actually travelling between
		-- areas, which is a slow way to look at a wipe.
		local hold = math.clamp(tonumber(arg) or 3, 0.1, 30)
		TransitionCoverController.show()
		task.delay(hold, TransitionCoverController.hide)
	end)
end

return TransitionCoverController
