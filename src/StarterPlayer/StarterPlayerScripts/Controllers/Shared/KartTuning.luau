--!strict
--@title: KartTuning
--[[@description:
	Staff-only live tuning for remote-kart netcode (Settings > Karts). Each row maps a Setting_Kart*
	player attribute onto the workspace attribute RemoteKartView already watches, so a change lands on
	the next frame -- no remote, no rejoin. Client-local by construction: a workspace attribute set on
	a client never replicates, so these only ever change what THIS screen draws.

	`visible` below is the only staff gate in Settings, so the tab has become where staff-only switches
	live whether or not they tune a kart -- see the onboarding-plates row at the end of ROWS.
]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RoleConfig = Import("Config/RoleConfig")
local InputMode = Import("InputMode")

local KartTuning = {}

local player = Players.LocalPlayer
local ATTR_PREFIX = "Setting_"

-- "auto" clears the workspace attribute rather than writing a number, which is what RemoteKartView
-- reads as "run the measured/adaptive path". A sentinel string rather than an absent option because
-- the dropdown matches stored value against option value, and nil is how the panel spells "untouched".
local AUTO = "auto"

-- Device defaults for the Admin Mobile rows at the end of ROWS. They live HERE, not in MobileAssist,
-- because that module already depends on this one (for the staff gate) and the panel has to paint the
-- same value the module falls back to -- two copies of this policy would disagree the first time either
-- was tuned.
-- The HARDWARE, not the live input mode: one keypress on a phone flips the mode, and an assist that
-- switches off mid-corner because you brushed a key is worse than no assist at all.
local assisted = InputMode.isTouchDevice() or InputMode.isConsole()
KartTuning.MobileDefaults = {
	scheme = if assisted then "custom" else "off",
	-- STRONG out of the box, not Full: it keeps a little authority through a full-lock thumb (floor
	-- 0.15) without ever taking the corner off the player. Full is on the dropdown for anyone who
	-- wants the kart held on the road outright.
	-- OFF on desktop. The assist is a large system -- road-tangent correction, curvature
	-- feed-forward, a precomputed racing line, a learned lane -- and its studs were sized off corner
	-- SHAPE, never against a measured road width. On by default it was steering the kart during
	-- every handling report. It stays one row away in Settings > Controls for anyone who wants it.
	assist = if assisted then "strong" else "off",
	-- TAME on touch, not Normal: the 74-degree slip angle that gives the drift its character on a
	-- keyboard is unreadable through a thumb (see MobileAssist's TAME table, which halves the slide and
	-- slows the re-grip). The button itself is the same one -- this only decides how the slide behaves.
	-- Console keeps the live drift: real button, real stick.
	drift = if InputMode.isTouchDevice() then "tame" else "normal",
}

-- The netcode collapsed to ONE estimator + ONE policy constant (see RemoteKartNet), so the tab
-- collapsed with it: the Coast Horizon and Adapt Rate rows tuned feedback loops that no longer exist,
-- and Prediction became a plain number of milliseconds instead of a fraction of a measured lever.
KartTuning.ROWS = {
	{ kind = "header", inst = "Header", title = "Karts" },
	-- Kart_Lead. Seconds of measured staleness handed back as prediction. This is THE dial: 0 is pure
	-- interpolation (always smooth, always a little behind), and each step trades ~a quarter stud of
	-- prediction error for ~12 studs of lag removed. Default 50 ms.
	{ kind = "dropdown", inst = "Extrapolate", pref = "KartLead", default = AUTO,
		title = "Prediction Lead", desc = "How far ahead of the last known pose rivals are drawn", options = {
		{ label = "Default (50 ms)", value = AUTO },
		{ label = "0 — pure interp", value = "0" },
		{ label = "25 ms", value = "0.025" },
		{ label = "50 ms", value = "0.05" },
		{ label = "80 ms", value = "0.08" },
		{ label = "120 ms — max", value = "0.12" },
	} },
	-- Kart_RenderDelay. Pins the whole lag, bypassing the staleness estimator. Auto is the measured
	-- p95 plus a margin, which is what ships; the fixed values are for A/B against a known number.
	{ kind = "dropdown", inst = "RenderDelay", pref = "KartRenderDelay", default = AUTO,
		title = "Buffer Depth", desc = "How far behind present rivals are drawn", options = {
		{ label = "Auto (measured)", value = AUTO },
		{ label = "60 ms — thin", value = "0.06" },
		{ label = "100 ms", value = "0.1" },
		{ label = "150 ms", value = "0.15" },
		{ label = "250 ms — spectator", value = "0.25" },
	} },
	-- Kart_ClockWarp. How far playback may run off real speed to track the render target. Only has one
	-- slow input to follow now, so ±2% is the default where ±5% used to be needed.
	{ kind = "dropdown", inst = "ClockWarp", pref = "KartClockWarp", default = AUTO,
		title = "Clock Warp", desc = "How far playback may run off real speed to track", options = {
		{ label = "Auto (±2%)", value = AUTO },
		{ label = "Follow exactly", value = "0" },
		{ label = "±5% — old", value = "0.05" },
		{ label = "±15% — loose", value = "0.15" },
	} },
	-- Kart_Correction. "Raw" shows what the absorber is hiding, which is how you size the problem.
	{ kind = "dropdown", inst = "Correction", pref = "KartCorrection", default = "smooth",
		title = "Correction", desc = "How per-packet disagreement is absorbed", options = {
		{ label = "Smooth (absorb)", value = "smooth" },
		{ label = "Raw — show it", value = "raw" },
	} },
	-- Kart_LossRecovery. What happens when a burst of packets goes missing and the correction waiting
	-- at the end of it is large. "Catch up" sizes the absorb ceiling by how much time actually passed
	-- (a respawn still snaps, because no time passed); the other two are the ends of that scale.
	{ kind = "dropdown", inst = "LossRecovery", pref = "KartLossRecovery", default = "catchup",
		title = "Loss Recovery", desc = "What happens when a burst of packets goes missing", options = {
		{ label = "Catch up (default)", value = "catchup" },
		{ label = "Snap — pre-fix", value = "snap" },
		{ label = "Always absorb", value = "absorb" },
	} },
	-- Kart_SnapDistance. Studs of disagreement above which we give up sliding and teleport. Auto scales
	-- it by how much time actually passed (so a respawn still snaps and a packet burst does not); the
	-- fixed values pin it flat. "Never" always slides -- at which point a real respawn slides too.
	{ kind = "dropdown", inst = "SnapDistance", pref = "KartSnapDistance", default = AUTO,
		title = "Snap Distance", desc = "How far behind before we teleport instead of sliding", options = {
		{ label = "Auto (by gap)", value = AUTO },
		{ label = "60 studs", value = "60" },
		{ label = "150 studs", value = "150" },
		{ label = "300 studs", value = "300" },
		{ label = "Never teleport", value = "1000000" },
	} },
	-- Kart_NetLog. Prints every snap / catchup / outage / silence / resync to the output window as it
	-- happens. The overlay keeps a short tail and running counts; this is the full stream.
	{ kind = "toggle", inst = "NetLog", pref = "KartNetLog", default = false,
		title = "Net Log", desc = "Print every snap, outage and catch-up to the output" },
	-- Kart_ClockDebug, which arms the existing ClockDebug overlay: per-kart draw lag, buffer depth and
	-- measured trip. The readout is the point of the tab -- without it the sliders are guesswork.
	{ kind = "toggle", inst = "ClockDebug", pref = "KartClockDebug", default = false,
		title = "Net Overlay", desc = "Per-kart draw lag, buffer and measured trip" },
	-- Kart_StreamDebug, arming the StreamDebug overlay: how many karts the server actually sent us,
	-- how many of those belong to a layer we do not perceive, what they cost, and an outline on the
	-- nearest ones. ClockDebug measures the karts we are MEANT to have; this one finds the rest.
	{ kind = "toggle", inst = "StreamDebug", pref = "KartStreamDebug", default = false,
		title = "Stream Debug", desc = "Karts resident vs perceived, foreign layers and their cost" },
	-- Kart_ContactDebug: the ContactDebug overlay; its server boxes only reach admins.
	{ kind = "toggle", inst = "ContactDebug", pref = "KartContactDebug", default = false,
		title = "Contact Debug", desc = "Fade karts and draw drawn, client and server hitboxes" },
	-- Setting_FpsCap. Not a Kart_* knob and not applied here -- Shared/FpsCap owns the attribute and
	-- does the limiting. It sits on this tab because this is where the staff-gated A/B knobs live, and
	-- because what it exists to exercise (the sim's fixed-step accumulator, KartCamera's teleport and
	-- occlusion gates) is what this tab is for. Nothing below 10 is offered: the sim caps at 4 ticks
	-- per Heartbeat, so under ~15 FPS the kart is also running slow-motion and you are reading two
	-- problems at once.
	{ kind = "dropdown", inst = "FpsCap", pref = "FpsCap", default = 0,
		title = "Limit FPS", desc = "Simulate a slow device by capping the frame rate", options = {
		{ label = "Off", value = 0 },
		{ label = "60 FPS", value = 60 },
		{ label = "45 FPS", value = 45 },
		{ label = "30 FPS", value = 30 },
		{ label = "24 FPS", value = 24 },
		{ label = "20 FPS", value = 20 },
		{ label = "15 FPS", value = 15 },
		{ label = "10 FPS", value = 10 },
	} },

	-- Setting_Atmosphere, read by System/LightingController. Also not a Kart_* knob: the phone clamp
	-- it overrides is invisible on a desktop, so the only way to judge it is to A/B the two looks on
	-- the device that gets the clamp -- which is what this row is for.
	{ kind = "dropdown", inst = "Atmosphere", pref = "Atmosphere", default = "auto",
		title = "Atmosphere", desc = "Haze/glare wash. Phone clamps it by default; Preset shows the raw authored look", options = {
		{ label = "Auto (clamped on phone)", value = "auto" },
		{ label = "Preset — raw authored", value = "preset" },
		{ label = "Off — no atmosphere", value = "off" },
	} },

	-- Setting_VfxOff, read by System/VfxKill. A blunt attribution tool, not a perf setting: kills
	-- every world emitter at once so a frame-rate problem is either obviously theirs or obviously
	-- not. PerfMode is the shippable version of this answer.
	{ kind = "toggle", inst = "VfxOff", pref = "VfxOff", default = false,
		title = "All VFX", desc = "Kills every particle, trail, beam and highlight in the world. Diagnostic only" },

	-- MOTION LADDERS, read by Shared/MotionTuning. Ladders rather than toggles because "the lobby runs
	-- at 30" is three questions -- gradients, props, showcase karts -- and each rung answers one of
	-- them without the others moving. Every rung includes the ones above it.
	{ kind = "dropdown", inst = "UiMotion", pref = "UiMotion", default = "all",
		title = "UI Motion", desc = "Stops the gradient rails, then every UI spring and tween", options = {
		{ label = "All (default)", value = "all" },
		{ label = "No gradients", value = "nogradient" },
		{ label = "Off - still UI", value = "off" },
	} },
	{ kind = "dropdown", inst = "LobbyMotion", pref = "LobbyMotion", default = "all",
		title = "Lobby Motion", desc = "Stops kart stands, then spotlights, wheels, then the NPC look", options = {
		{ label = "All (default)", value = "all" },
		{ label = "No kart stands", value = "nostands" },
		{ label = "+ no spotlights", value = "nolamps" },
		{ label = "+ no prize wheels", value = "nowheels" },
		{ label = "Off - + no NPC look", value = "off" },
	} },
	-- The four karts driving the lobby track: an animated rig each, plus a wheel trail each. "Hidden"
	-- takes them out of the local scene entirely, which is the only way to price the meshes themselves
	-- rather than what is animating them.
	{ kind = "dropdown", inst = "LobbyKarts", pref = "LobbyKarts", default = "all",
		title = "Lobby Karts", desc = "Track karts: drops trails, then clips, then the karts themselves", options = {
		{ label = "All (default)", value = "all" },
		{ label = "No wheel trails", value = "notrails" },
		{ label = "+ no animation", value = "still" },
		{ label = "Hidden - + no karts", value = "hidden" },
	} },

	-- NOT a netcode knob -- it rides here because this tab is the one thing in Settings already gated
	-- on staff, and one overlay does not earn an authored tab of its own. Read by
	-- Controllers/Tutorial/OnboardingDebug; F4 does the same thing as a hold.
	{ kind = "toggle", inst = "OnboardingPlates", pref = "OnboardingPlates", default = false,
		title = "Onboarding Plates", desc = "Show each player's onboarding stage overhead" },

	-- ADMIN MOBILE. The experimental touch scheme, read straight off these attributes by
	-- Shared/MobileAssist -- no workspace knob and so no applyAll entry, the same way Atmosphere above
	-- is the LightingController's. All three are independent: a stick can be swapped without touching
	-- the drift, and the assist works on a keyboard too (which is how it gets read at a desk).
	{ kind = "header", inst = "HeaderMobile", title = "Admin Mobile" },
	-- WHICH STICK answers the thumb. "Floating" is our authored one, grabbed anywhere in the lower-left
	-- instead of only on the base; "Roblox" hands steering to the PlayerModule's own dynamic thumbstick.
	{ kind = "dropdown", inst = "MobileScheme", pref = "MobileScheme", default = KartTuning.MobileDefaults.scheme,
		title = "Touch stick", desc = "Which stick answers the thumb. Floating grabs anywhere lower left; Roblox uses the built in one", options = {
		{ label = "Off - live pad", value = "off" },
		{ label = "Floating stick", value = "custom" },
		{ label = "Roblox stick", value = "roblox" },
	} },
	-- Steering assist MOVED to Settings > Controls (SettingsController, the SteerAssist row): it stopped
	-- being a staff experiment when it stopped being touch-only. Same "MobileAssist" pref, so no
	-- player's saved level is lost -- the attribute keeps its name and MobileAssist keeps reading it.
	-- Off takes the control off the pad and puts a gas pedal in its slot. Tame keeps the drift and
	-- softens it (half the slip angle, forgiving counter-steer).
	{ kind = "dropdown", inst = "MobileDrift", pref = "MobileDrift", default = KartTuning.MobileDefaults.drift,
		title = "Mobile drift", desc = "Tame softens the slide. Off drops the Drift button for a gas pedal", options = {
		{ label = "Off - gas pedal instead", value = "off" },
		{ label = "Normal", value = "normal" },
		{ label = "Tame + assist", value = "tame" },
	} },
}

-- Any staff rank at all. Read live rather than cached: the Role attribute lands from the server after
-- join (RoleService stamps it on PlayerAdded off the hardcoded allowlist, then again once the profile
-- lands), so a gate resolved at Init would tell every staff member they are nobody.
--
-- THREE sources, because Role alone is not the question. RoleService clears the attribute outright
-- while a staff member has their tag HIDDEN -- so gating on it would take the dev tools away from
-- anyone testing incognito, which is exactly when they are most likely to want them. RoleHidden is
-- only ever set on someone who has a rank to hide, and the allowlist is client-readable and survives
-- both. A granted-and-hidden rank is covered by the middle test.
function KartTuning.visible(): boolean
	local role = player:GetAttribute("Role")
	if RoleConfig.rank(if type(role) == "string" then role else nil) > 0 then
		return true
	end
	if player:GetAttribute("RoleHidden") == true then
		return true
	end
	return RoleConfig.staffRole(player.UserId) ~= nil
end

local function setKnob(name: string, value: any)
	if workspace:GetAttribute(name) ~= value then
		workspace:SetAttribute(name, value)
	end
end

-- An UNSET pref leaves its knob completely alone, rather than writing a default over it. These same
-- attributes are reachable from the console and the admin path, and a panel that stamped its defaults
-- every time applyAll ran would silently undo a knob set from anywhere else.
local function pref(name: string): any
	return player:GetAttribute(ATTR_PREFIX .. name)
end

function KartTuning.apply()
	if not KartTuning.visible() then
		return
	end
	local lead = pref("KartLead")
	if lead ~= nil then
		setKnob("Kart_Lead", if lead == AUTO then nil else tonumber(lead))
	end
	local rd = pref("KartRenderDelay")
	if rd ~= nil then
		setKnob("Kart_RenderDelay", if rd == AUTO then nil else tonumber(rd))
	end
	local cw = pref("KartClockWarp")
	if cw ~= nil then
		setKnob("Kart_ClockWarp", if cw == AUTO then nil else tonumber(cw))
	end
	local corr = pref("KartCorrection")
	if corr ~= nil then
		setKnob("Kart_Correction", corr)
	end
	local rec = pref("KartLossRecovery")
	if rec ~= nil then
		setKnob("Kart_LossRecovery", rec)
	end
	local sd = pref("KartSnapDistance")
	if sd ~= nil then
		setKnob("Kart_SnapDistance", if sd == AUTO then nil else tonumber(sd))
	end
	local nl = pref("KartNetLog")
	if nl ~= nil then
		setKnob("Kart_NetLog", nl == true)
	end
	local dbg = pref("KartClockDebug")
	if dbg ~= nil then
		setKnob("Kart_ClockDebug", dbg == true)
	end
	local sdbg = pref("KartStreamDebug")
	if sdbg ~= nil then
		setKnob("Kart_StreamDebug", sdbg == true)
	end
	local cdbg = pref("KartContactDebug")
	if cdbg ~= nil then
		setKnob("Kart_ContactDebug", cdbg == true)
	end
end

return KartTuning
