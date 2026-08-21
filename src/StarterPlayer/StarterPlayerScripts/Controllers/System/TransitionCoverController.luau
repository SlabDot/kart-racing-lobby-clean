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
local MIN_HOLD = 0.75 -- floor only; the real gate is grounded(), so a cold stream still waits longer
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
-- not leave the player staring at a wheel forever.
local MANUAL_LIMIT = 45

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

local function grounded(): boolean
	local character = player.Character
	local rootInst = character and character:FindFirstChild("HumanoidRootPart")
	if not (rootInst and rootInst:IsA("BasePart")) then
		return false
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { character :: Instance }
	local from = (rootInst :: BasePart).Position + Vector3.new(0, 4, 0)
	return workspace:Raycast(from, Vector3.new(0, -300, 0), params) ~= nil
end

local function raise(): number?
	if not bind() then
		return nil
	end
	generation += 1
	local token = generation
	if up then
		return token
	end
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

local function lower(token: number)
	if token ~= generation or not up then
		return
	end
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

local function playAuto()
	if manual or up then
		return -- a hand-driven hold, or an in-flight cover, owns the screen
	end
	local token = raise()
	if not token then
		return
	end
	task.spawn(function()
		local started = os.clock()
		-- Poll rather than wait on a signal: streaming has no "this area is ready" event, and the
		-- honest question is whether there is ground under the character yet.
		while os.clock() - started < MAX_HOLD do
			if token ~= generation then
				return
			end
			local waited = os.clock() - started
			if waited >= MIN_HOLD and grounded() then
				break
			end
			if waited >= SLOW_AFTER then
				showSlow()
			end
			task.wait(0.05)
		end
		lower(token)
	end)
end

-- PUBLIC --------------------------------------------------------------------

local function armManualLimit(token: number)
	task.delay(MANUAL_LIMIT, function()
		if manual and token == generation then
			warn(`[TransitionCover] manual hold ran past {MANUAL_LIMIT}s; dropping it so the player is not stuck`)
			lower(token)
		end
	end)
end

-- Hold the cover open until hide(). For a wait that is not a teleport -- matchmaking searching for
-- players is the case this exists for.
function TransitionCoverController.show(_label: string?)
	local token = raise()
	if not token then
		return
	end
	manual = true
	showSlow() -- a hand-driven hold is a wait by definition; nothing to escalate into
	armManualLimit(token)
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
		if was ~= zone and PLACE[was] ~= PLACE[zone] then
			playAuto()
		end
	end)
end

function TransitionCoverController:Start()
	-- /cover [seconds] — the animation is otherwise only reachable by actually travelling between
	-- areas, which is a slow way to look at a wipe.
	Network.onClient("ZoneCover", function(seconds)
		local hold = math.clamp(tonumber(seconds) or 3, 0.1, 30)
		TransitionCoverController.show()
		task.delay(hold, TransitionCoverController.hide)
	end)
end

return TransitionCoverController
