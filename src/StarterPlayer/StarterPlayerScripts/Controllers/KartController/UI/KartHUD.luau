--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartHUD
--[[@description:
	Drives the authored speedometer at StarterGui.KartHUD (Frame > Speed, Unit) from
	the live kart `state.velocity`. Own-kart, cosmetic, no replication.

	Up while you are actually driving: the RACING phase, or the training area (where there is no
	round at all). Not in Loading/Countdown, where the kart exists but the readout would just say
	"0". It follows the RoundPhase remote and the zone, and requests a phase sync so a mid-race
	respawn shows it at once. A missing GUI makes attach a silent no-op.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local UIAnim = Import("UIAnim")
local PlayerState = Import("PlayerState")
local UI = Import("UI")
local Log = Import("Scripts/Log")
local NitroFlames = Import("NitroFlames")
local TopSpeed = require(game:GetService("ReplicatedStorage").Scripts.Kart.TopSpeed)
local Tuning = require(game:GetService("ReplicatedStorage").Scripts.Kart.Config.Tuning)
local DriftBoost = require(script.Parent.DriftBoost)

local KartHUD = {}

export type Handle = { detach: () -> () }

-- The live attach, if any. Module-scoped because the frame OUTLIVES every kart that drives it: this
-- is a Frame in the MatchUI container, so an exclusive context (results / garage / ability picker)
-- blanks it and hands it back "exactly as it found it" when it clears -- with no regard for whether
-- the kart still exists. Lose the kart while such a context is up (a race ending into the end screen,
-- /cruise off from the garage) and the restore switched the speedometer back on over the LOBBY, frozen
-- at the last number written. Same reason InGameHud subscribes refreshAll to UI.onChanged.
local live: { refresh: () -> () }? = nil

local function speedoFrame(): GuiObject?
	local lp = Players.LocalPlayer
	local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
	local gui = pg and pg:FindFirstChild("KartHUD", true)
	return if gui and gui:IsA("GuiObject") then gui else nil
end

-- Every context flip: the attach re-asserts, and with nothing attached the frame is not ours to show.
UI.onChanged(function()
	local attached = live
	if attached then
		attached.refresh()
		return
	end
	local gui = speedoFrame()
	if gui and gui.Visible then
		gui.Visible = false
	end
end)

local UNIT_TEXT = "km/h" -- 1 stud ≈ 1 metre, so studs/s reads cleanly as km/h here

-- The readout was a bare number: same colour parked as at top speed, and it blinked on at Racing.
-- Colour now carries how fast you are going — and it is the BAR'S colour, sampled at the same speed,
-- so the digits and the bar are never two different opinions.
-- THE BAR NEVER RESIZES. It sits at its full authored width and the AUTHORED gradient slides through
-- it — BAR_OFFSET_EMPTY parked, BAR_OFFSET_FULL at the cap — so the readout is which colours are
-- currently over the bar, not how long it is. Width is only the fallback when there is no gradient.
-- BOOSTING READS AS BLUE. Nitro and every other top-speed grant push the kart past what its own
-- engine can do, and the speedo says so: the number, the unit and the bar all wash toward this while
-- a boost is live. Colour rather than a badge, because it is the one channel a driver reads without
-- looking away from the road.
local BOOST_TINT = Color3.fromRGB(90, 195, 255) -- the number and the unit; one flat colour is right there
-- THE NITRO IS ITS OWN GRADIENT. A tint over the speed art reads as "the bar is blue now" — true, and
-- inert. While a boost is live the bar stops being a speed scale and becomes an energy bar: its own
-- multi-band ramp, and the whole ramp SCROLLS, so the colour moves THROUGH the bar rather than sitting
-- on it. The motion is what says "boosting" out of the corner of an eye.
--
-- The first and last band are the same colour on purpose: the ramp wraps, so a scroll that runs
-- forever never shows the seam where it restarts.
local NITRO_RAMP: { { at: number, color: Color3 } } = {
	{ at = 0.00, color = Color3.fromRGB(18, 48, 190) },
	{ at = 0.38, color = Color3.fromRGB(30, 140, 255) },
	{ at = 0.70, color = Color3.fromRGB(105, 235, 255) },
	{ at = 1.00, color = Color3.fromRGB(18, 48, 190) },
}
local BOOST_DEEP = Color3.fromRGB(30, 110, 255) -- the flat path, which has no room for a ramp
local BOOST_HOT = Color3.fromRGB(200, 248, 255)
-- Passes per second, and how wide the core is in gradient units (0..1). Faster and narrower reads as
-- electrical; slower and wider reads as a swell. This is tuned to the former.
local BOOST_SCROLL = 1.7
local BOOST_CORE = 0.14
-- The gradient is rebuilt on this many even stops. A scrolling multi-band ramp needs more resolution
-- than a single core did; ColorSequence tops out at 20.
local BOOST_STOPS = 15
-- The FLAT fallback's ramp, used only when the bar is driven as one solid colour (no authored
-- gradient to slide). Through yellow rather than straight across, because a direct green->red
-- interpolation passes through olive.
local RAMP_SLOW = Color3.fromRGB(16, 255, 0)
local RAMP_MID = Color3.fromRGB(255, 216, 0)
local RAMP_FAST = Color3.fromRGB(255, 0, 0)
-- THE SPEED IS IN THE OFFSET: -0.8 parked, +0.8 at the cap, the same travel either side of the
-- authored home so the sweep is symmetric whatever the art puts at 0.
local BAR_OFFSET_EMPTY = -0.8
local BAR_OFFSET_FULL = 0.8
-- Drive the AUTHORED gradient (colours from the art, speed in the offset, nitro as a core travelling
-- through it). Flip to false for the flat path: one solid colour off the ramp above, nitro pulsing
-- the whole fill. Both are live below and both put the art back on detach.
local USE_GRADIENT = true
-- Rebuilt at most this often. A ColorSequence is an allocation per frame otherwise, and at 30Hz the
-- core still travels smoothly.
local BOOST_HZ = 30
-- MOTION, not just colour. The number and the bar breathe on the SAME clock the core travels on, so
-- the three read as one system rather than three things that happen to be blue at once.
local PULSE_NUMBER = 0.055 -- how far the readout swells at the top of the breath
local PULSE_BAR = 0.035 -- less on the bar: it is wide, so the same figure reads as a wobble
-- The kick a landing boost gives the number, and how fast it decays. Folded in here rather than left
-- as UIAnim.punch because both write the SAME UIScale — a punch and a pulse on one node is two
-- writers, and the pulse simply overwrote the punch on the next frame.
local KICK_AMOUNT = 0.28
local KICK_TAU = 0.11
-- The bar's own outline (its authored `Inner` UIStroke) lights up with the boost and pulses on the
-- same clock. A fill bar has no spare room for an effect INSIDE it — the fill is the information —
-- so the energy goes on its edge, where it cannot be mistaken for a higher reading.
local BOOST_EDGE_LIFT = 0.55 -- how far toward opaque the outline is pulled at full boost
local BOOST_EDGE_FLOOR = 0.6 -- the dimmest the lit edge gets at the bottom of the breath
-- Fast, but not a hard cut: a snap looks like a rendering glitch and a slow fade misses the boost
-- entirely. ~0.1s in, and it is the same curve on the way out.
local TINT_TAU = 0.1
-- A jump this big in one frame is a boost, not acceleration -- worth a kick on the number.
local BOOST_JUMP = 14

-- DRIFT IS AN OUTLINE, and nothing else. A drift pays out on the RELEASE, and until now nothing on
-- screen said so — the tier lived in the colour of the flame behind the kart, where the driver cannot
-- see it. It is drawn ON the speed bar's own edge: a line that draws itself around the bar as the
-- charge builds, in the tier's colour (NitroFlames owns that palette, so the edge and the jet cannot
-- disagree). Complete outline = a release is worth something.
--
-- NO WORDS AND NO NUMBERS. A driver at speed reads a shape, not a sentence, and the bar's own reading
-- has to survive underneath: the fill still says speed the whole time the edge is saying charge.
--
-- OFF for now: it was more feedback than the driver wanted mid-slide. Nothing else here is drift
-- feedback, so the nitro treatment (bar tint, number, flame hues) is untouched — and the release
-- still colours the boost blue, because that is the nitro reading, not this one.
local DRIFT_EDGE = false
local DRIFT_FAIL = Color3.fromRGB(255, 96, 88)
-- How long the edge holds its verdict colour after a drift ends, and the fade out of it.
local VERDICT_TIME = 0.45
local VERDICT_FADE = 0.3
-- Charge under this fraction of tier 1 is a tap, not an attempt: no flash for it.
local ATTEMPT_FRAC = 0.18
-- The edge thickens as the charge climbs, and breathes once a tier is banked. In FRACTIONS OF THE
-- BAR'S HEIGHT, never pixels: the speedo is scaled per device, and a fixed 3px that reads right on a
-- monitor is a slab on a phone.
local EDGE_THICK_MIN, EDGE_THICK_MAX = 0.16, 0.4
local EDGE_BREATH_PERIOD = { 0.75, 0.6, 0.45, 0.34 } -- faster at each tier: the pace is the urgency
local EDGE_BREATH = 0.35
local DEFAULT_TIER_CHARGE = { 60, 240, 520, 800 } -- the Default kart's thresholds; a fallback only

local function rampColor(frac: number): Color3
	local f = math.clamp(frac, 0, 1)
	if f <= 0.5 then
		return RAMP_SLOW:Lerp(RAMP_MID, f / 0.5)
	end
	return RAMP_MID:Lerp(RAMP_FAST, (f - 0.5) / 0.5)
end

function KartHUD.attach(state: any, stats: any): Handle
	local lp = Players.LocalPlayer
	local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
	local gui = pg and pg:FindFirstChild("KartHUD", true) :: Frame?
	-- FOUND BY NAME, RECURSIVELY. These used to be read as gui.Frame.Speed, so renaming that wrapper
	-- in Studio (it is `Content` now) left speedLabel nil and the whole speedo silently dead — the
	-- same failure the race banner and the countdown had. The parts are what matter, not the box they
	-- happen to sit in.
	local speedLabel = gui and gui:FindFirstChild("Speed", true) :: TextLabel?
	if not (gui and speedLabel) then
		warn("[KartHUD] no Speed label under KartHUD — speedometer disabled")
		return { detach = function() end }
	end
	local unitLabel = gui:FindFirstChild("Unit", true) :: TextLabel?
	-- The wrapper the entrance slide moves: whatever box the readout actually lives in, so a rename
	-- in Studio costs the slide nothing. Falls back to the speedo's own parent.
	-- RECURSIVE, like every other lookup here: the readout sits inside a bottom-anchored `Stack`
	-- wrapper now (the aspect-driven box that keeps it clear of the ability bar — see
	-- docs/responsive-ui), and a shallow search would have missed it and silently slid the fallback.
	local frame = (gui:FindFirstChild("Content", true) or gui:FindFirstChild("Frame", true)
		or speedLabel.Parent) :: GuiObject?
	-- The bar's colour scale. Optional: without one the fill still grows and carries the flat ramp, so
	-- a KartHUD authored without a gradient keeps a working speedometer.
	local barGradient = nil :: UIGradient?
	-- Scoped to SpeedBar: the drift readout ships a `Bar` of its own, and which of the two a
	-- recursive search reaches first is child order, not a contract.
	local barNode = (gui:FindFirstChild("SpeedBar", true) or gui):FindFirstChild("Bar", true)
	if barNode then
		barGradient = barNode:FindFirstChildOfClass("UIGradient")
	end
	if not barGradient then
		Log.print("[KartHUD] no SpeedBar.Bar UIGradient; the bar fills flat, with no colour sweep")
	end
	local gradientHomeEnabled = if barGradient then barGradient.Enabled else nil
	if barGradient then
		-- An art pass that switches it off would take the sweep with it, silently.
		barGradient.Enabled = USE_GRADIENT
	end
	-- FULL WIDTH, ONCE. The bar's width is not the readout any more — the gradient's offset is — so this
	-- loop never animates Size. Set here rather than trusted, because the authored value comes from
	-- whatever state the art was last saved in. The authored height and Y are kept, and detach puts the
	-- whole UDim2 back.
	local barHomeSize = if barNode and barNode:IsA("GuiObject") then (barNode :: GuiObject).Size else nil
	if barNode and barNode:IsA("GuiObject") and barHomeSize then
		local home = barHomeSize :: UDim2
		(barNode :: GuiObject).Size = UDim2.new(1, home.X.Offset, home.Y.Scale, home.Y.Offset)
	end
	-- A UIGradient MULTIPLIES the fill's BackgroundColor3, and the bar is authored pure green — which
	-- would zero the red channel and render the fast end of the scale black. So under the gradient the
	-- base is forced white and the colour is all in the ramp; flat, the base IS the colour. Either way
	-- the authored value comes back on detach.
	local barColorHome = if barNode and barNode:IsA("GuiObject") then (barNode :: GuiObject).BackgroundColor3 else nil
	if barNode and barNode:IsA("GuiObject") and USE_GRADIENT then
		(barNode :: GuiObject).BackgroundColor3 = Color3.new(1, 1, 1)
	end
	local barStroke = if barNode then barNode:FindFirstChildOfClass("UIStroke") else nil
	local strokeHomeColor = if barStroke then barStroke.Color else nil
	local strokeHomeTransparency = if barStroke then barStroke.Transparency else 0
	-- The AUTHORED look is what we wash away from and return to, captured once. Nothing here invents a
	-- resting colour: the designer's gradient and the unit's own colour are the zero point.
	local barHomeColor = if barGradient then barGradient.Color else nil
	local barHomeOffset = if barGradient then barGradient.Offset else nil
	local unitHome = if unitLabel then unitLabel.TextColor3 else nil

	-- MIRRORED, so the scale runs the way the sweep does. A gradient CLAMPS past its ends: at -0.8 the
	-- whole bar shows the sequence's LAST colour and at +0.8 its first. The art is authored green-first,
	-- which put green at the cap and red when parked — so the sequence is flipped once here and the
	-- authored one is what detach hands back. Everything downstream (the bar at rest, the number's
	-- colour, the base the nitro paints over) reads this, never the raw authored order.
	local function mirrored(seq: ColorSequence): ColorSequence
		local src = seq.Keypoints
		local keys: { ColorSequenceKeypoint } = {}
		for i = #src, 1, -1 do
			table.insert(keys, ColorSequenceKeypoint.new(1 - src[i].Time, src[i].Value))
		end
		return ColorSequence.new(keys)
	end
	local barScaleColor = if barHomeColor then mirrored(barHomeColor :: ColorSequence) else nil
	if barGradient and barScaleColor then
		barGradient.Color = barScaleColor :: ColorSequence
	end

	-- THE NUMBER WEARS THE BAR'S SCALE, as one flat TextColor3 rather than a gradient of its own: the
	-- label's authored gradient is a vertical white-to-grey shade and it stays exactly as the art left
	-- it, so the digits keep their shading and only their hue is ours.
	--
	-- EXCEPT ON NITRO. A boost is the one moment the digits are worth more than a hue, so for its
	-- duration the label's gradient is borrowed and the scrolling nitro ramp runs THROUGH the number
	-- itself. Nothing is touched until the first boost, and it all goes back the moment one ends.
	local speedTextHome = speedLabel.TextColor3
	local speedGradient = if USE_GRADIENT then speedLabel:FindFirstChildOfClass("UIGradient") else nil
	local speedGradientHome = if speedGradient
		then {
			color = speedGradient.Color,
			offset = speedGradient.Offset,
			rotation = speedGradient.Rotation,
			enabled = speedGradient.Enabled,
		}
		else nil
	local speedLit = false -- is the label currently wearing the nitro ramp

	local function speedGradientHomeRestore()
		local g, home = speedGradient, speedGradientHome
		if not (g and home) then
			return
		end
		g.Color = home.color
		g.Offset = home.offset
		g.Rotation = home.rotation
		g.Enabled = home.enabled
		speedLit = false
	end
	local tint = 0 -- 0 = authored, 1 = fully boosted
	local tintClock = 0 -- rebuild throttle
	local atHome = true -- is the gradient currently wearing the authored colours
	local head = 0 -- where the hot core currently sits, 0..1
	local kick = 0 -- decaying impulse from a boost landing, folded into the scale below

	-- One UIScale per animated node, and this loop is its ONLY writer.
	local function ensureScale(node: GuiObject?): UIScale?
		if not node then
			return nil
		end
		local found = node:FindFirstChildOfClass("UIScale")
		if found then
			return found
		end
		local made = Instance.new("UIScale")
		made.Parent = node
		return made
	end
	local speedScale = ensureScale(speedLabel)
	local barScale = ensureScale(if barNode then barNode.Parent :: GuiObject? else nil)
	-- The AUTHORED scale is the base everything multiplies, not 1. These nodes may already carry a
	-- UIScale from the designer, and writing an absolute value would quietly undo it.
	local speedBase = if speedScale then speedScale.Scale else 1
	local barBase = if barScale then barScale.Scale else 1

	-- The nitro ramp, scrolled by `head`. Reading it at (x - head) is what makes the whole band travel:
	-- every stop shows the colour that was one step behind it a moment ago.
	-- Which drift paid for the boost that is running, or 0 for a boost from anywhere else (a panel, a
	-- NitroBoost cast). A drift release reads blue rather than in the speed ramp's hues — the flames
	-- behind the kart do the same, and the bar follows them. The tier only buys boost time.
	local releaseTier = 0

	local function nitroColorAt(x: number, head: number): Color3
		local t = (x - head) % 1
		if releaseTier > 0 then
			local soft, hot = NitroFlames.driftTint(releaseTier)
			return if t < 0.5 then soft:Lerp(hot, t / 0.5) else hot:Lerp(soft, (t - 0.5) / 0.5)
		end
		for i = 1, #NITRO_RAMP - 1 do
			local a, b = NITRO_RAMP[i], NITRO_RAMP[i + 1]
			if t <= b.at then
				local span = b.at - a.at
				return a.color:Lerp(b.color, if span > 1e-6 then (t - a.at) / span else 0)
			end
		end
		return NITRO_RAMP[#NITRO_RAMP].color
	end

	-- Scrolling ramp, plus a hot core riding its crest — centred on `head` and wrapping at the ends so
	-- it never visibly restarts. Gaussian rather than linear so the core has a soft shoulder.
	local function boostColorAt(x: number, head: number): Color3
		local d = math.abs(x - head)
		d = math.min(d, 1 - d) -- wrap: the far end is adjacent to the near one
		local hot = math.exp(-(d * d) / (2 * BOOST_CORE * BOOST_CORE))
		return nitroColorAt(x, head):Lerp(BOOST_HOT, hot)
	end

	local function sampleHome(x: number): Color3
		local home = barScaleColor
		if not home then
			return rampColor(1 - x) -- no art to mirror; the flat ramp is green-first too
		end
		local keys = (home :: ColorSequence).Keypoints
		for i = 1, #keys - 1 do
			local a, b = keys[i], keys[i + 1]
			if x <= b.Time then
				local span = b.Time - a.Time
				return a.Value:Lerp(b.Value, if span > 1e-6 then (x - a.Time) / span else 0)
			end
		end
		return keys[#keys].Value
	end

	-- The nitro wash, painted OVER the authored colours rather than instead of them: the art is the
	-- speed scale now (the offset is what moves), so a rebuild that replaced it with one flat hue would
	-- leave the sweep sliding an invisible ramp. Resampled onto BOOST_STOPS even stops because a
	-- travelling core needs the resolution the authored three cannot carry.
	-- The colour the BAR is showing at its middle right now — the same scale, the same nitro, read at
	-- one point instead of across the whole width. That is what the number is painted with, so the two
	-- agree without the digits needing a gradient of their own. Their authored shading survives, since
	-- a UIGradient multiplies whatever this writes.
	local function centreColor(fill: number, amount: number, head: number): Color3
		local offset = BAR_OFFSET_EMPTY + (BAR_OFFSET_FULL - BAR_OFFSET_EMPTY) * fill
		local x = math.clamp(0.5 - offset, 0, 1) -- the gradient clamps past its ends, and so does this
		return sampleHome(x):Lerp(boostColorAt(x, head), amount)
	end

	local function barSequence(amount: number, head: number): ColorSequence
		local keys: { ColorSequenceKeypoint } = {}
		for i = 0, BOOST_STOPS - 1 do
			local x = i / (BOOST_STOPS - 1)
			table.insert(keys, ColorSequenceKeypoint.new(x, sampleHome(x):Lerp(boostColorAt(x, head), amount)))
		end
		return ColorSequence.new(keys)
	end

	-- The NUMBER'S nitro paint. Its base is the one colour the digits would be wearing anyway, not the
	-- bar's whole scale: the bar can afford the scale because its offset clamps all but a sliver of it,
	-- and the digits' gradient sits at 0 where nothing is clamped. Handing them the scale drew a full
	-- green-to-red wash across the number for as long as the boost was fading in or out — the rainbow on
	-- either side of a nitro. With a flat base, amount 0 IS the resting colour, so there is nothing to
	-- see at the hand-over in either direction.
	local function speedSequence(fill: number, amount: number, head: number): ColorSequence
		local base = centreColor(fill, 0, head)
		local keys: { ColorSequenceKeypoint } = {}
		for i = 0, BOOST_STOPS - 1 do
			local x = i / (BOOST_STOPS - 1)
			table.insert(keys, ColorSequenceKeypoint.new(x, base:Lerp(boostColorAt(x, head), amount)))
		end
		return ColorSequence.new(keys)
	end
	local function tierCharge(tier: number): number
		local v = if type(stats) == "table" then tonumber(stats["DriftTier" .. tier .. "Charge"]) else nil
		return if v and v > 0 then v else DEFAULT_TIER_CHARGE[tier]
	end
	local tier1, tierTop = tierCharge(1), tierCharge(4)
	local driftMinSpeed = (if type(stats) == "table" then tonumber(stats.DriftMinSpeed) else nil) or 4

	-- The charge/tier readout is its own widget and its own module; this file owns the speedometer.
	local drift = DriftBoost.attach(gui, { tier1, tierCharge(2), tierCharge(3), tierTop })

	-- THE EDGE ITSELF: a ring frame laid over the bar's track, carrying a stroke of our own masked by a
	-- gradient. The mask is opaque up to the charge and invisible past it, so the outline is DRAWN as
	-- the drift builds rather than merely brightening.
	--
	-- IT NEEDS ITS OWN FRAME. Roblox renders exactly ONE UIStroke per GuiObject, and the track already
	-- wears the authored border — a second stroke parented there is simply never drawn, which looked
	-- from the outside exactly like the effect not running. The frame is transparent and inherits the
	-- track's corner radius, so the ring sits precisely on the authored border and fills over it.
	local barTrack = if barNode then barNode.Parent :: GuiObject? else nil
	local innerOn = if barStroke then barStroke.Enabled else nil
	local edgeRing: Frame? = nil
	local edge: UIStroke? = nil
	local edgeMask: UIGradient? = nil
	if DRIFT_EDGE and barTrack then
		local track = barTrack :: GuiObject
		local ring = Instance.new("Frame")
		ring.Name = "DriftEdge"
		ring.BackgroundTransparency = 1
		ring.Size = UDim2.fromScale(1, 1)
		ring.Active = false
		ring.Visible = false
		ring.ZIndex = track.ZIndex + 5
		ring.Parent = track
		local round = Instance.new("UICorner")
		local authoredRound = track:FindFirstChildOfClass("UICorner")
		round.CornerRadius = if authoredRound then authoredRound.CornerRadius else UDim.new(1, 0)
		round.Parent = ring
		local made = Instance.new("UIStroke")
		made.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		made.Color = Color3.new(1, 1, 1)
		made.Thickness = 0
		made.Parent = ring
		local mask = Instance.new("UIGradient")
		mask.Parent = made
		edgeRing, edge, edgeMask = ring, made, mask
	elseif DRIFT_EDGE then
		Log.print("[KartHUD] no SpeedBar track under Bar; the drift edge has nowhere to draw")
	end

	-- The edge's own colour: the NITRO treatment in the drift's two hues — a band that wraps and scrolls
	-- with a hot core riding it, on the same clock the flames use. Built here rather than shared with
	-- barSequence because that one bakes in the speed scale underneath, which the edge has no business
	-- wearing.
	local function edgeSequence(tier: number, head: number): ColorSequence
		local soft, hot = NitroFlames.driftTint(tier)
		local keys: { ColorSequenceKeypoint } = {}
		for i = 0, BOOST_STOPS - 1 do
			local x = i / (BOOST_STOPS - 1)
			local t = (x - head) % 1
			local band = if t < 0.5 then soft:Lerp(hot, t / 0.5) else hot:Lerp(soft, (t - 0.5) / 0.5)
			local d = math.abs(x - head)
			d = math.min(d, 1 - d)
			table.insert(keys, ColorSequenceKeypoint.new(x,
				band:Lerp(BOOST_HOT, math.exp(-(d * d) / (2 * BOOST_CORE * BOOST_CORE)))))
		end
		return ColorSequence.new(keys)
	end

	-- Opaque to `fraction`, gone after it. The two-keypoint step is what makes an outline that fills
	-- rather than one that fades up as a whole.
	local function edgeMaskFor(fraction: number): NumberSequence
		if fraction >= 0.99 then
			return NumberSequence.new(0)
		end
		local f = math.max(fraction, 0.001)
		return NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0),
			NumberSequenceKeypoint.new(f, 0),
			NumberSequenceKeypoint.new(math.min(f + 0.008, 0.999), 1),
			NumberSequenceKeypoint.new(1, 1),
		})
	end

	-- Off, and the art's own lines back on. Called the frame a drift's flash finishes and again on
	-- detach, so the widget spends every other moment exactly as it was authored.
	local function edgeRest()
		if edgeRing then
			(edgeRing :: Frame).Visible = false
		end
		if barStroke and innerOn ~= nil then
			barStroke.Enabled = innerOn :: boolean
		end
	end

	-- The PREVIOUS frame's drift, kept because the tick that ends one clears the very fields that say
	-- how it went: by the time driftDir reads 0, the charge and the tier are already zero.
	local hadDir, hadTier, hadCharge = 0, 0, 0
	local verdictUntil = 0
	local verdictColor = Color3.new(1, 1, 1)
	local driftShownAt = 0
	local edgeClock = 0 -- the scroll is rebuilt on a clock, like the nitro core it borrows from

	-- HOW IT ENDED, in one colour and no words: blue when it paid, red when it did not.
	-- Order matters — a stun also leaves you slow, and reading the speed first would call every crash a
	-- stall. A tap that never charged says nothing at all.
	local function driftEnded(speed: number)
		local attempt = hadCharge >= tier1 * ATTEMPT_FRAC
		local paid = hadTier >= 1
			and (state.bounceStunTicksRemaining or 0) == 0
			and speed >= driftMinSpeed * 0.25
		-- The readout says it in words and motion; the edge below says the same thing in one colour, and
		-- is off. Both read the SAME verdict rather than each deciding what counts as a boost.
		drift.release(paid, attempt, hadTier)
		if paid then
			verdictColor = select(2, NitroFlames.driftTint(hadTier))
			releaseTier = hadTier -- non-zero = the boost about to land came from a drift, so it wears blue
		elseif attempt then
			verdictColor = DRIFT_FAIL
		else
			verdictUntil = 0 -- a tap says nothing, and must not leave the LAST drift's colour up
			return
		end
		verdictUntil = os.clock() + VERDICT_TIME
	end

	if unitLabel then
		unitLabel.Text = UNIT_TEXT
	end
	-- No HudScale.attach here: the readout hangs off a Width-dominant wrapper (docs/responsive-ui.md),
	-- so its footprint and its gap to the ability bar are already a constant fraction of the screen. A
	-- viewport fit on top is the double-scale this file excludes the control clusters for.

	local bound = true
	gui.Visible = false -- until refresh() decides otherwise, on the frame after this
	local driving = false
	local phase: any = nil
	-- Training has no round, so there is no phase to wait for: you are driving the moment you are in
	-- there. Blanking contexts are folded into the ANSWER rather than left to the exclusive pass: it
	-- watches for anything switching itself on underneath, so agreeing with it (writing false while one
	-- is up, true again once it clears) is what keeps the two from writing over each other every frame.
	-- Compared against the frame's ACTUAL Visible, not a remembered one -- that is what lets this notice,
	-- and undo, a restore that switched the speedometer on behind our back.
	local function refresh()
		if not (bound and gui.Parent) then
			return
		end
		local nowDriving = phase == Enums.Phase.Racing or PlayerState.isTraining()
		local began = nowDriving and not driving
		driving = nowDriving
		local want = nowDriving and not UI.exclusiveActive()
		if gui.Visible == want then
			return
		end
		gui.Visible = want
		-- Slides up from the bottom edge like the rest of the driving HUD instead of blinking on at GO.
		-- Only when the DRIVING started: coming back from behind the garage or the picker is a return,
		-- not an arrival, and re-playing the entrance there reads as a glitch.
		if want and began and frame then
			UIAnim.slideIn(frame, Vector2.new(0, math.max(frame.AbsoluteSize.Y, 60) + 40), { skipFade = true })
		end
	end
	live = { refresh = refresh }
	local phaseConn = Network.onClient("RoundPhase", function(payload)
		if type(payload) == "table" then
			phase = payload.phase
		end
	end)
	-- Mid-race respawn: ask the server to replay the current phase so we don't wait
	-- for the next transition to reveal the speedo.
	pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)

	local lastSpeed = 0
	-- Last values actually WRITTEN. The speedo reads in whole studs and the bar is a width, so both hold
	-- still for long stretches -- constant speed, stopped on the grid, parked in the pits -- while this
	-- loop keeps running every frame. A Text write re-measures the label and a Size write invalidates
	-- the layout, so the compare is cheaper than the write it skips.
	local shownSpeed: number? = nil
	local shownBarSize: UDim2? = nil
	local conn = RunService.RenderStepped:Connect(function(dt: number)
		if not bound then
			return
		end
		-- The zone is read here rather than off PlayerState.Changed: this loop is already running, and
		-- a subscription per attach would outlive every kart it was made for.
		refresh()
		local speed = math.abs(state.velocity or 0)
		-- Undo the hidden speed scales: the number is the SENSATION of speed, and the whole point of slowing the
		-- kart is that the player should not be able to tell from the dial.
		local shownStuds = math.floor(speed / Tuning.shownSpeedScale() + 0.5)
		if shownStuds ~= shownSpeed then
			shownSpeed = shownStuds
			speedLabel.Text = tostring(shownStuds) -- tostring allocates too; only on a real change
		end

		-- BOOSTING? The sim's own flag, not "faster than usual": a kart dragged past its base speed
		-- downhill has not been boosted, and colouring that blue would teach the wrong thing.
		local boosting = state.boostActive == true
		tint += ((if boosting then 1 else 0) - tint) * (1 - math.exp(-math.min(dt, 0.25) / TINT_TAU))
		-- The core's clock runs whenever there is a wash to carry, INDEPENDENT of whether a gradient
		-- exists to draw it — the number and the bar breathe on it too, and tying it to the gradient
		-- froze them on a KartHUD authored without one.
		head = (head + BOOST_SCROLL * dt) % 1
		-- THE BREATH. Sine on `head`, which is the core's own position — so the swell peaks as the hot
		-- band passes, and the number, the bar and its colour are visibly one effect. At tint 0 every
		-- term it feeds vanishes, which is what makes this safe to run always.
		local breath = 0.5 + 0.5 * math.sin(head * math.pi * 2)

		-- THE DRIFT. `driftDir` is the honest "in a slide" flag: it is what the charge accumulates
		-- under, so the bar and the sim start and stop together.
		-- A REVERSE slide reads as no slide at all here, not merely a hidden one: Tick gates the charge on
		-- forward motion, so the widget would rise on every pivot to sit empty at x1 -- and leaving driftDir
		-- live would let the pivot END carry the LAST forward drift's snapshot into a verdict it never earned.
		local driftDir = if (state.velocity or 0) < 0 then 0 else (state.driftDir or 0)
		if hadDir ~= 0 and driftDir == 0 then
			driftEnded(speed)
		end
		local now = os.clock()
		local drifting = driftDir ~= 0
		local verdict = now < verdictUntil
		local driftTier = if drifting then (state.driftTier or 0) else hadTier
		if drifting and hadDir == 0 then
			driftShownAt = now
		end
		-- The bar is a fraction of the cap AT THIS MOMENT, not of the kart's paper top speed: full
		-- means "as fast as I can currently go". A boost raises the ceiling, so the fill dips and then
		-- refills as you accelerate into the new headroom — which is the boost being worth something,
		-- rather than a bar that was already pinned and cannot show it.
		--
		-- NO smoothing: this runs every frame off the live sim value, and easing it would make the
		-- number and the bar disagree about how fast you are going.
		local cap = TopSpeed.live(state, stats)
		-- The bar keeps reading SPEED right through a drift. The charge is on its edge, so neither
		-- reading costs the other.
		local fill = if cap > 1 then math.clamp(speed / cap, 0, 1) else 0
		local charge = if drifting then (state.driftCharge or 0) else hadCharge
		if unitLabel and unitHome then
			unitLabel.TextColor3 = unitHome:Lerp(BOOST_TINT, tint)
		end

		-- THE DRIFT EDGE: drawn to the charge, coloured by the tier, thickening as it fills and
		-- breathing once it is worth releasing. On the way out it holds one colour — the tier's if it
		-- paid, red if it did not — and fades. Everything else is the authored stroke, untouched.
		if edgeRing and edge and edgeMask then
			local ring = edgeRing :: Frame
			local mask = edgeMask :: UIGradient
			-- The authored border STAYS ON under it: it is the unfilled part of the ring, and a charge
			-- that draws over a visible line reads as filling something. Only the FILL's inner line goes
			-- dark, because that one is inside the bar competing with the reading.
			local lit = drifting or verdict
			if ring.Visible ~= lit then
				ring.Visible = lit
				if barStroke and innerOn ~= nil then
					barStroke.Enabled = if lit then false else (innerOn :: boolean)
				end
			end
			-- Thickness rides the bar's own height, so it holds its proportion at any HUD scale.
			local unit = math.max(ring.AbsoluteSize.Y, 6)
			if drifting then
				local drawn = math.clamp(charge / tierTop, 0, 1)
				local swell = 0
				if driftTier >= 1 then
					local period = EDGE_BREATH_PERIOD[math.min(driftTier, #EDGE_BREATH_PERIOD)]
					swell = EDGE_BREATH * (0.5 + 0.5 * math.sin((now - driftShownAt) * math.pi * 2 / period))
				end
				mask.Transparency = edgeMaskFor(drawn)
				-- White under the gradient, for the same reason the bar's fill is white under its own:
				-- a UIStroke colour multiplies whatever the gradient paints.
				edge.Color = Color3.new(1, 1, 1)
				edge.Thickness = unit * (EDGE_THICK_MIN + (EDGE_THICK_MAX - EDGE_THICK_MIN) * drawn) * (1 + swell)
				edge.Transparency = 0
				edgeClock += dt
				if edgeClock >= 1 / BOOST_HZ then
					edgeClock = 0
					mask.Color = edgeSequence(driftTier, head)
				end
			elseif verdict then
				local left = (verdictUntil - now) / VERDICT_FADE
				mask.Transparency = NumberSequence.new(0)
				mask.Color = ColorSequence.new(Color3.new(1, 1, 1))
				edge.Color = verdictColor
				edge.Thickness = unit * EDGE_THICK_MAX
				edge.Transparency = math.clamp(1 - left, 0, 1)
			end
		end

		drift.set(charge, driftTier, drifting)

		if USE_GRADIENT and barGradient then
			-- THE SPEED, and the only thing that carries it: the bar keeps its full width and the gradient
			-- slides through it.
			barGradient.Offset = Vector2.new(BAR_OFFSET_EMPTY + (BAR_OFFSET_FULL - BAR_OFFSET_EMPTY) * fill,
				barGradient.Offset.Y)
			-- THE NITRO, on a clock: a ColorSequence is an allocation, and at 30Hz the core still travels
			-- smoothly. Off boost the authored colours are put back ONCE rather than rebuilt at every
			-- tick — the sweep is the whole normal-state animation and it costs nothing.
			tintClock += dt
			if tintClock >= 1 / BOOST_HZ then
				tintClock = 0
				-- THREE JOBS, ONE BAR, and it only ever wears one of them: the drift outranks the nitro
				-- (you can hold both, and mid-slide the charge is the thing you are steering by), and the
				-- speed scale is what is left when neither is running. Repainted only when the job or the
				-- tier changes, so a plain lap costs nothing.
				if tint < 0.01 then
					releaseTier = 0 -- the boost is over; the next one owns its own colour
					if not atHome and barScaleColor then
						barGradient.Color = barScaleColor :: ColorSequence
						atHome = true
					end
					if speedLit then
						speedGradientHomeRestore()
					end
				else
					barGradient.Color = barSequence(tint, head)
					atHome = false
					if speedGradient then
						-- Rotated flat and parked at 0 so the band travels ACROSS the digits: the bar's
						-- sweep is a speed reading, and borrowing it here would just clamp the number to
						-- one end colour at the very speeds a boost happens at.
						if not speedLit then
							speedGradient.Enabled = true
							speedGradient.Rotation = 0
							speedGradient.Offset = Vector2.zero
							speedLit = true
						end
						speedGradient.Color = speedSequence(fill, tint, head)
					end
				end
			end
		elseif barNode and barNode:IsA("GuiObject") and barHomeSize then
			-- Flat: no gradient to slide, so this path is back to a WIDTH fill in one solid colour, and
			-- nitro pulses the whole thing between deep and hot on the breath clock rather than travelling.
			local home = barHomeSize :: UDim2
			local wantSize = UDim2.new(fill, home.X.Offset, home.Y.Scale, home.Y.Offset)
			if wantSize ~= shownBarSize then
				shownBarSize = wantSize
				;(barNode :: GuiObject).Size = wantSize
			end
			local boostHue = BOOST_DEEP:Lerp(BOOST_HOT, breath * 0.55)
			;(barNode :: GuiObject).BackgroundColor3 = rampColor(fill):Lerp(boostHue, tint)
		end
		-- AFTER the gradient work, never before: `speedLit` can flip in there, and reading it a line too
		-- early left the digits white for one frame against their restored authored shade.
		-- White while the ramp is in them (a gradient multiplies this), the flat speed colour otherwise.
		speedLabel.TextColor3 = if speedLit then Color3.new(1, 1, 1) else centreColor(fill, tint, head)

		-- A landing boost kicks the number; the kick then decays into the same scale the breath uses.
		if speed - lastSpeed > BOOST_JUMP then
			kick = 1
		end
		kick -= kick * (1 - math.exp(-math.min(dt, 0.25) / KICK_TAU))
		lastSpeed = speed

		if speedScale then
			speedScale.Scale = speedBase * (1 + kick * KICK_AMOUNT + tint * PULSE_NUMBER * breath)
		end
		if barScale then
			barScale.Scale = barBase * (1 + tint * PULSE_BAR * breath)
		end
		-- The FILL's own outline: hot and brighter while boosting, breathing with the core, and exactly
		-- the authored stroke again at rest. The drift has the bar's outer edge; this one stays the
		-- boost's, so the two never say the same thing twice.
		if barStroke and strokeHomeColor then
			local lit = tint * (BOOST_EDGE_FLOOR + (1 - BOOST_EDGE_FLOOR) * breath)
			barStroke.Color = (strokeHomeColor :: Color3):Lerp(BOOST_HOT, lit)
			barStroke.Transparency = strokeHomeTransparency
				+ (0 - strokeHomeTransparency) * (lit * BOOST_EDGE_LIFT)
		end
		hadDir, hadTier, hadCharge = driftDir, driftTier, charge
	end)

	local function detach()
		if not bound then
			return
		end
		bound = false
		-- Cleared BEFORE the hide: from here the frame belongs to nobody, and the module-level watcher
		-- above is what keeps it down if a context restore tries to hand it back.
		if live and live.refresh == refresh then
			live = nil
		end
		conn:Disconnect()
		phaseConn:Disconnect()
		-- PUT THE ART BACK. The boost wash lives on the AUTHORED gradient and the AUTHORED unit colour,
		-- so a kart that despawns mid-boost would otherwise leave StarterGui's own copy tinted blue for
		-- the rest of the session — and the next kart would start its life already looking boosted.
		if barGradient and barHomeColor then
			barGradient.Color = barHomeColor
		end
		if barGradient and barHomeOffset then
			barGradient.Offset = barHomeOffset :: Vector2
		end
		speedGradientHomeRestore()
		speedLabel.TextColor3 = speedTextHome
		if barGradient and gradientHomeEnabled ~= nil then
			barGradient.Enabled = gradientHomeEnabled :: boolean
		end
		if unitLabel and unitHome then
			unitLabel.TextColor3 = unitHome
		end
		-- The drift edge is ours: the whole ring goes, and the fill's inner line comes back on.
		edgeRest()
		drift.detach()
		if edgeRing then
			(edgeRing :: Frame):Destroy() -- takes the stroke and its mask with it
			edgeRing, edge, edgeMask = nil, nil, nil
		end
		if barNode and barHomeSize then
			(barNode :: GuiObject).Size = barHomeSize :: UDim2
		end
		if barStroke and strokeHomeColor then
			barStroke.Color = strokeHomeColor :: Color3
			barStroke.Transparency = strokeHomeTransparency
		end
		if barNode and barColorHome and barNode:IsA("GuiObject") then
			(barNode :: GuiObject).BackgroundColor3 = barColorHome :: Color3
		end
		if speedScale then
			speedScale.Scale = speedBase
		end
		if barScale then
			barScale.Scale = barBase
		end
		if gui.Parent then
			gui.Visible = false
		end
	end

	return { detach = detach }
end

return KartHUD
