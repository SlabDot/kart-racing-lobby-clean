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
	matchmaking hold being the reason it exists.

	Art is authored at StarterGui.ZoneCoverV2.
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

local TransitionCoverController = {}

local player = Players.LocalPlayer

-- Which physical part of the world each zone puts you in. Zones that share a place are the same room
-- with different UI over it; only a change of PLACE is a teleport worth covering.
local PLACE: { [string]: string } = {
	[Zones.Zone.Lobby] = "lobby",
	[Zones.Zone.Queue] = "lobby",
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
-- Where the visible edge sits relative to Offset, in screen widths. The ramp finishes at t=0.3, so
-- its middle is the line the eye reads as "the edge" -- and the line the wheel should ride.
local EDGE = 0.2

local WIPE_IN = 0.22 -- the server pivots ~0.1s after the zone flips
local WIPE_OUT = 0.42 -- the reveal is the money shot; give it longer than the cover
local MIN_HOLD = 1.5 -- below this the cover reads as a flicker rather than a transition
local MAX_HOLD = 12 -- a cover that can trap the player is worse than one that lifts too early
local SPIN_DEG = 420 -- per second
-- While the cover is HELD, the wheel drives left to right across it on a loop -- the same travel the
-- reveal ends with, run as a cycle so a wait reads as motion rather than a wheel spinning on the spot.
local TRAVEL_FROM = -0.18 -- off the left edge
local TRAVEL_TO = 1.18 -- off the right edge
local TRAVEL_TIME = 1.7
local TRAVEL_AFTER = 0.45 -- let the cover-in wipe land before the loop takes the wheel over
local SOUND_FADE = 0.22 -- the cue outlasts a warm load; ramp it out instead of cutting it
-- A hand-driven hold is the caller's to release, but a caller that errors between show and hide must
-- not leave the player staring at a wheel forever.
local MANUAL_LIMIT = 45

local gui: ScreenGui?
local gradient: UIGradient?
local marks: { { node: ImageLabel, restX: number, y: UDim } } = {}
local tips: { string } = {}

local spin: RBXScriptConnection?
local travel: RBXScriptConnection?
local cue: Sound?
local sweeping: thread?
local currentOffset = CLEAR
-- Where the marks park when the wipe's edge has not reached them. nil = wherever the art put them;
-- the travel loop drives it while the cover is held.
local travelX: number? = nil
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
	local found = UI.get("ZoneCoverV2") or player:WaitForChild("PlayerGui"):FindFirstChild("ZoneCoverV2")
	if not (found and found:IsA("ScreenGui")) then
		return false
	end
	local background = found:FindFirstChild("Background")
	local backdrop = background and background:FindFirstChild("Background")
	local grad = backdrop and backdrop:FindFirstChildOfClass("UIGradient")
	if not grad then
		warn("[TransitionCover] ZoneCoverV2.Background.Background has no UIGradient; the wipe is disabled")
		return false
	end
	gui = found :: ScreenGui
	gradient = grad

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

-- One offset drives the whole picture. The marks ride the edge only once it has reached them --
-- before that they sit where they were authored, which is what makes the wipe look like it is
-- carrying them rather than them being tweened alongside it.
local function applyOffset(offset: number)
	currentOffset = offset
	local grad = gradient
	if grad then
		grad.Offset = Vector2.new(offset, 0)
	end
	local edge = offset + EDGE
	local lead = marks[1]
	for _, mark in marks do
		-- Marks keep their authored spacing while travelling: the flame is offset from the wheel by a
		-- fixed amount, and driving both to the same x would collapse the mark into itself.
		local park = if travelX and lead then travelX + (mark.restX - lead.restX) else mark.restX
		local x = math.min(park, edge)
		mark.node.Position = UDim2.new(x, 0, mark.y.Scale, mark.y.Offset)
	end
end

local function easeInOut(t: number): number
	return if t < 0.5 then 4 * t * t * t else 1 - (-2 * t + 2) ^ 3 / 2
end

-- Cancelable: a sweep in flight when the next one starts must not keep writing Offset behind it.
local function sweep(from: number, to: number, duration: number, onDone: (() -> ())?)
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
			applyOffset(from + (to - from) * easeInOut(t))
			RunService.RenderStepped:Wait()
		end
		applyOffset(to)
		sweeping = nil
		if onDone then
			onDone()
		end
	end)
end

local function stopTravel()
	if travel then
		travel:Disconnect()
		travel = nil
	end
end

-- The held-cover loading state: the wheel drives across the screen and wraps. Phase starts at the
-- mark's authored x so the loop picks it up exactly where the cover-in wipe parked it -- entering the
-- cycle at 0 instead would snap the wheel to the left edge the moment the wait begins.
local function startTravel()
	stopTravel()
	local lead = marks[1]
	if not lead then
		return
	end
	local span = TRAVEL_TO - TRAVEL_FROM
	local phase0 = math.clamp((lead.restX - TRAVEL_FROM) / span, 0, 1)
	local started = os.clock()
	travel = RunService.RenderStepped:Connect(function()
		local t = (phase0 + (os.clock() - started) / TRAVEL_TIME) % 1
		travelX = TRAVEL_FROM + span * t
		applyOffset(currentOffset)
	end)
end

local function stopSpin()
	if spin then
		spin:Disconnect()
		spin = nil
	end
end

local function startSpin()
	stopSpin()
	local wheel = marks[1] and marks[1].node
	if not wheel then
		return
	end
	spin = RunService.RenderStepped:Connect(function(dt)
		wheel.Rotation = (wheel.Rotation + dt * SPIN_DEG) % 360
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
	travelX = nil
	;(gui :: ScreenGui).Enabled = true
	applyOffset(CLEAR)
	sweep(CLEAR, COVERED, WIPE_IN)
	startSpin()
	-- Hand the wheel to the travel loop only once the cover-in wipe has landed; running both would
	-- have the loop fighting the edge for the same x.
	task.delay(TRAVEL_AFTER, function()
		if up and token == generation then
			startTravel()
		end
	end)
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
	-- Freeze the travel loop but KEEP travelX: the reveal then picks the wheel up wherever the loop
	-- left it and carries it out from there, instead of teleporting it back to its authored spot.
	stopTravel()
	sweep(COVERED, CLEAR, WIPE_OUT, function()
		if token == generation and not up then
			stopSpin()
			travelX = nil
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
			if os.clock() - started >= MIN_HOLD and grounded() then
				break
			end
			task.wait(0.05)
		end
		lower(token)
	end)
end

-- PUBLIC --------------------------------------------------------------------

-- Hold the cover open until hide(). For a wait that is not a teleport -- matchmaking searching for
-- players is the case this exists for.
function TransitionCoverController.show(_label: string?)
	local token = raise()
	if not token then
		return
	end
	manual = true
	task.delay(MANUAL_LIMIT, function()
		if manual and token == generation then
			warn(`[TransitionCover] manual hold ran past {MANUAL_LIMIT}s; dropping it so the player is not stuck`)
			lower(token)
		end
	end)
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
	Network.OnClientEvent("ZoneCover"):Connect(function(seconds)
		local hold = math.clamp(tonumber(seconds) or 3, 0.1, 30)
		TransitionCoverController.show()
		task.delay(hold, TransitionCoverController.hide)
	end)
end

return TransitionCoverController
