--!strict
--@title: HitVignette
--[[@description:
	Screen-edge tint that says something is happening TO YOU. Reads the hostile Effect_* windows the
	server already stamps on your own kart, so every ability that lands -- and every bot that casts
	one -- lights the corners without knowing this file exists. pulse() is the manual door, for beats
	with no effect window behind them (the race banners colour their own wash through it).

	THE ART IS AUTHORED: StarterGui.HitVignette > Root > Wash, a full-screen ImageLabel. Restyle it in
	Studio; this file only decides how bright it is and what colour. It used to BUILD four gradient
	Frames in a CanvasGroup, and the corners were the whole problem -- where two bands crossed, their
	gradients multiplied and the corner darkened faster than the edges, so the wash read as four
	overlapping strips instead of one frame. The CanvasGroup was there only to stop that
	double-darkening, and it could never fix the shape itself. One image has no seams to fix.

	Every ImageLabel under Root is driven, so a designer can layer more than one. Each keeps its
	authored ImageTransparency as its look at FULL strength and fades proportionally from there.

	TINT IS MULTIPLICATIVE (ImageColor3), so the art wants to be WHITE / greyscale for the colour rows
	below to read: a wash baked red cannot be tinted blue for a frost hit.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MatchScene = Import("Scripts/MatchScene")
local Log = Import("Scripts/Log")

local HitVignette = {}

-- One row per hostile effect: the colour its window paints and how hard. Weight is what a full-
-- strength window of that effect looks like; the strongest live row wins the screen, so a stun
-- during a slow reads as the stun.
type Row = { attr: string, color: Color3, weight: number }

local ROWS: { Row } = {
	-- Slow is the ICE family (frost, oil, spikes); the cap is the magnet, so it wears the magnet's
	-- yellow. The colour is the only thing telling you WHAT hit you, so a row's tint should match
	-- the ability you saw, not the fact that you're slower.
	{ attr = "Effect_Slow_Until", color = Color3.fromRGB(90, 195, 255), weight = 0.7 },
	{ attr = "Effect_SpeedCap_Until", color = Color3.fromRGB(255, 200, 45), weight = 0.75 },
	{ attr = "Effect_Drain_Until", color = Color3.fromRGB(255, 200, 45), weight = 0.75 },
	{ attr = "Effect_Slip_Until", color = Color3.fromRGB(110, 220, 90), weight = 0.6 },
	{ attr = "Effect_Pull_Until", color = Color3.fromRGB(255, 90, 90), weight = 0.85 },
	{ attr = "Effect_Stun_Until", color = Color3.fromRGB(255, 65, 65), weight = 1 },
	{ attr = "Effect_BrakesCut_Until", color = Color3.fromRGB(255, 120, 40), weight = 0.85 },
	{ attr = "Effect_Levitate_Until", color = Color3.fromRGB(140, 255, 170), weight = 0.8 },
	{ attr = "Effect_Vortex_Until", color = Color3.fromRGB(170, 90, 255), weight = 0.9 },
	{ attr = "Effect_Twister_Until", color = Color3.fromRGB(170, 90, 255), weight = 0.9 },
	{ attr = "Effect_Tumble_Until", color = Color3.fromRGB(255, 210, 60), weight = 0.75 },
	{ attr = "Effect_Disco_Until", color = Color3.fromRGB(255, 90, 220), weight = 0.7 },
}

-- The falloff that keeps the middle of the track readable -- a vignette that dims the racing line is a
-- worse punishment than the ability -- is now painted INTO the image, not built from gradients here.

-- Snap on, ebb away: the hit has to register on the frame it lands, and the long release is what
-- keeps a pack scrap from strobing.
local ATTACK_TAU = 0.05
local RELEASE_TAU = 0.35
local COLOR_TAU = 0.12
-- Attributes are polled rather than watched: nine AttributeChanged connections would have to be
-- rebound every time the local kart respawns, and a tenth-second of lag on a screen tint is free.
local POLL = 0.1

local player = Players.LocalPlayer

local root: GuiObject? = nil
-- Each authored wash layer with the transparency it was authored at, which is its look at level 1.
local washes: { { img: ImageLabel, base: number } } = {}
local level = 0
local target = 0
local color = Color3.new(1, 1, 1)
local targetColor = color
local pulseLevel = 0
local pulseColor: Color3? = nil
local pulseHold = 0
local conn: RBXScriptConnection? = nil
-- Which hostile windows were open at the last poll, so a window OPENING can be told from one that is
-- merely still running. That rising edge is the only honest "something just landed on me" signal on
-- the client: it comes from an attribute the SERVER stamped on YOUR kart, so it cannot fire early,
-- cannot fire on the wrong person, and cannot fire for a projectile still in the air.
-- The window's END TIME, not just "is it open". A second magnet while the first is still running
-- EXTENDS the window rather than reopening it, so an is-it-open edge saw one continuous hit and gave
-- the second one no reaction at all. A jump forward in the deadline is a fresh application.
local liveUntil: { [string]: number } = {}
local lastEdge: { [string]: number } = {}
local hitListeners: { (Color3, number) -> () } = {}
-- ...but some effects RE-STAMP continuously while you sit in them (SmokeScreen's cloud re-applies its
-- slow on a timer), and each restamp pushes the deadline forward. Without a floor between edges that
-- would fire on every one, so the cloud alone would strobe the lens.
local EDGE_GAP = 0.75
local EDGE_EPSILON = 0.05 -- ignore float noise in the replicated deadline
local cachedKart: Model? = nil
local sincePoll = 0

-- Find the authored wash and cache its layers. Returns nil until PlayerGui has replicated it, which is
-- why every caller goes through ensureLoop rather than assuming it exists at require time.
local function build(): GuiObject?
	local r = root
	if r and r.Parent then return r end
	local pg = player and player:FindFirstChildOfClass("PlayerGui")
	local screen = pg and pg:FindFirstChild("HitVignette")
	local found = screen and screen:FindFirstChild("Root")
	if not (found and found:IsA("GuiObject")) then return nil end

	table.clear(washes)
	for _, d in found:GetDescendants() do
		if d:IsA("ImageLabel") then
			table.insert(washes, { img = d :: ImageLabel, base = (d :: ImageLabel).ImageTransparency })
		end
	end
	if #washes == 0 then
		warn("[HitVignette] StarterGui.HitVignette.Root has no ImageLabel to tint; the wash will not show")
	end
	found.Visible = false
	root = found
	return found
end

local function localKart(): Model?
	local k = cachedKart
	if k and k.Parent then return k end
	cachedKart = if player then MatchScene.findByOwner(player.UserId) else nil
	return cachedKart
end

-- Strongest hostile window currently riding the local kart.
local function poll()
	local kart = localKart()
	if not kart then
		target = 0
		-- No kart: forget what was open. A respawn must not replay its predecessor's windows as fresh
		-- hits the moment the new kart appears.
		table.clear(liveUntil)
		return
	end
	local now = workspace:GetServerTimeNow()
	local best, bestColor = 0, targetColor
	for _, row in ROWS do
		local until_ = kart:GetAttribute(row.attr)
		local active = typeof(until_) == "number" and until_ > now
		if active and row.weight > best then
			best, bestColor = row.weight, row.color
		end
		-- A hit is a window OPENING or its deadline being pushed out — the second covers being magneted
		-- or slimed again while the first is still on you.
		local prev = liveUntil[row.attr]
		if active then
			local fresh = not prev or (until_ :: number) > prev + EDGE_EPSILON
			if fresh and os.clock() - (lastEdge[row.attr] or -math.huge) >= EDGE_GAP then
				lastEdge[row.attr] = os.clock()
				-- The client's own ground truth for "something just landed on me", named. If this
				-- prints and no tutorial hint follows, the gap is a missing Reactions row, not this.
				Log.printf("[HitVignette] HIT %s (weight %.2f, %s) %s", row.attr, row.weight,
					if prev then "re-applied" else "new",
					string.format("for %.1fs", (until_ :: number) - now))
				for _, fn in hitListeners do
					task.spawn(fn, row.color, row.weight)
				end
			end
			liveUntil[row.attr] = until_ :: number
		else
			liveUntil[row.attr] = nil
		end
	end
	target = best
	if best > 0 then targetColor = bestColor end
end

local function step(dt: number)
	dt = math.clamp(dt, 0, 1 / 15)
	sincePoll += dt
	if sincePoll >= POLL then
		sincePoll = 0
		poll()
	end

	if pulseHold > 0 then
		pulseHold -= dt
	else
		pulseLevel -= pulseLevel * (1 - math.exp(-dt / RELEASE_TAU))
		if pulseLevel < 1e-3 then
			pulseLevel = 0
			pulseColor = nil
		end
	end

	local want = math.max(target, pulseLevel)
	local tau = if want > level then ATTACK_TAU else RELEASE_TAU
	level += (want - level) * (1 - math.exp(-dt / tau))

	local r = root
	if not r then return end
	if level < 5e-3 and want <= 0 then
		level = 0
		r.Visible = false
		return
	end

	local wantColor = if pulseLevel > target and pulseColor then pulseColor else targetColor
	color = color:Lerp(wantColor, 1 - math.exp(-dt / COLOR_TAU))
	for _, w in washes do
		w.img.ImageColor3 = color
		-- The authored transparency IS the look at full strength, so fade toward invisible from there
		-- rather than from 0 -- a layer a designer deliberately set to 0.4 never becomes opaque.
		w.img.ImageTransparency = 1 - level * (1 - w.base)
	end
	r.Visible = true
end

local started = false

local function ensureLoop()
	if conn or not player then return end
	if not build() then
		-- PlayerGui isn't up yet at boot; the first step() that finds it wires the rest.
		task.delay(1, build)
	end
	conn = RunService.RenderStepped:Connect(function(dt)
		if not root or not root.Parent then
			root = nil
			build()
		end
		step(dt)
	end)
end

-- Flare for a beat with no effect window behind it: a hit that leaves no lasting status, or a race
-- moment (a lap tick, the result banner). holdSec keeps it at full before the release, so a verdict
-- can sit under its banner instead of flashing past it.
function HitVignette.pulse(tint: Color3, strength: number, holdSec: number?)
	if strength <= 0 then return end
	ensureLoop()
	if strength >= pulseLevel then
		pulseLevel = math.clamp(strength, 0, 1)
		pulseColor = tint
		pulseHold = math.max(holdSec or 0, 0)
	end
end

-- Fired the moment a hostile effect window OPENS on your own kart — i.e. when something actually
-- lands on you, not when someone casts at you. Callers that want to react to being hit should use
-- this rather than the activation broadcast: that broadcast reaches every client, fires while a
-- projectile is still travelling, and names a victim the server has not applied anything to yet.
function HitVignette.onHit(fn: (Color3, number) -> ()): () -> ()
	table.insert(hitListeners, fn)
	HitVignette.start() -- a listener is no use if nothing is polling
	return function()
		local i = table.find(hitListeners, fn)
		if i then
			table.remove(hitListeners, i)
		end
	end
end

function HitVignette.start()
	if started then return end
	started = true
	ensureLoop()
end

function HitVignette.stop()
	if conn then
		conn:Disconnect()
		conn = nil
	end
	started = false
end

return HitVignette
