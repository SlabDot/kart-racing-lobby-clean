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

local KartTuning = {}

local player = Players.LocalPlayer
local ATTR_PREFIX = "Setting_"

-- "auto" clears the workspace attribute rather than writing a number, which is what RemoteKartView
-- reads as "run the measured/adaptive path". A sentinel string rather than an absent option because
-- the dropdown matches stored value against option value, and nil is how the panel spells "untouched".
local AUTO = "auto"

-- The netcode collapsed to ONE estimator + ONE policy constant (see RemoteKartNet), so the tab
-- collapsed with it: the Coast Horizon and Adapt Rate rows tuned feedback loops that no longer exist,
-- and Prediction became a plain number of milliseconds instead of a fraction of a measured lever.
KartTuning.ROWS = {
	{ kind = "header", inst = "Header" },
	-- Kart_Lead. Seconds of measured staleness handed back as prediction. This is THE dial: 0 is pure
	-- interpolation (always smooth, always a little behind), and each step trades ~a quarter stud of
	-- prediction error for ~12 studs of lag removed. Default 50 ms.
	{ kind = "dropdown", inst = "Extrapolate", pref = "KartLead", default = AUTO, options = {
		{ label = "Default (50 ms)", value = AUTO },
		{ label = "0 — pure interp", value = "0" },
		{ label = "25 ms", value = "0.025" },
		{ label = "50 ms", value = "0.05" },
		{ label = "80 ms", value = "0.08" },
		{ label = "120 ms — max", value = "0.12" },
	} },
	-- Kart_RenderDelay. Pins the whole lag, bypassing the staleness estimator. Auto is the measured
	-- p95 plus a margin, which is what ships; the fixed values are for A/B against a known number.
	{ kind = "dropdown", inst = "RenderDelay", pref = "KartRenderDelay", default = AUTO, options = {
		{ label = "Auto (measured)", value = AUTO },
		{ label = "60 ms — thin", value = "0.06" },
		{ label = "100 ms", value = "0.1" },
		{ label = "150 ms", value = "0.15" },
		{ label = "250 ms — spectator", value = "0.25" },
	} },
	-- Kart_ClockWarp. How far playback may run off real speed to track the render target. Only has one
	-- slow input to follow now, so ±2% is the default where ±5% used to be needed.
	{ kind = "dropdown", inst = "ClockWarp", pref = "KartClockWarp", default = AUTO, options = {
		{ label = "Auto (±2%)", value = AUTO },
		{ label = "Follow exactly", value = "0" },
		{ label = "±5% — old", value = "0.05" },
		{ label = "±15% — loose", value = "0.15" },
	} },
	-- Kart_Correction. "Raw" shows what the absorber is hiding, which is how you size the problem.
	{ kind = "dropdown", inst = "Correction", pref = "KartCorrection", default = "smooth", options = {
		{ label = "Smooth (absorb)", value = "smooth" },
		{ label = "Raw — show it", value = "raw" },
	} },
	-- Kart_LossRecovery. What happens when a burst of packets goes missing and the correction waiting
	-- at the end of it is large. "Catch up" sizes the absorb ceiling by how much time actually passed
	-- (a respawn still snaps, because no time passed); the other two are the ends of that scale.
	{ kind = "dropdown", inst = "LossRecovery", pref = "KartLossRecovery", default = "catchup", options = {
		{ label = "Catch up (default)", value = "catchup" },
		{ label = "Snap — pre-fix", value = "snap" },
		{ label = "Always absorb", value = "absorb" },
	} },
	-- Kart_SnapDistance. Studs of disagreement above which we give up sliding and teleport. Auto scales
	-- it by how much time actually passed (so a respawn still snaps and a packet burst does not); the
	-- fixed values pin it flat. "Never" always slides -- at which point a real respawn slides too.
	{ kind = "dropdown", inst = "SnapDistance", pref = "KartSnapDistance", default = AUTO, options = {
		{ label = "Auto (by gap)", value = AUTO },
		{ label = "60 studs", value = "60" },
		{ label = "150 studs", value = "150" },
		{ label = "300 studs", value = "300" },
		{ label = "Never teleport", value = "1000000" },
	} },
	-- Kart_NetLog. Prints every snap / catchup / outage / silence / resync to the output window as it
	-- happens. The overlay keeps a short tail and running counts; this is the full stream.
	{ kind = "toggle", inst = "NetLog", pref = "KartNetLog", default = false },
	-- Kart_ClockDebug, which arms the existing ClockDebug overlay: per-kart draw lag, buffer depth and
	-- measured trip. The readout is the point of the tab -- without it the sliders are guesswork.
	{ kind = "toggle", inst = "ClockDebug", pref = "KartClockDebug", default = false },
	-- Setting_FpsCap. Not a Kart_* knob and not applied here -- Shared/FpsCap owns the attribute and
	-- does the limiting. It sits on this tab because this is where the staff-gated A/B knobs live, and
	-- because what it exists to exercise (the sim's fixed-step accumulator, KartCamera's teleport and
	-- occlusion gates) is what this tab is for. Nothing below 10 is offered: the sim caps at 4 ticks
	-- per Heartbeat, so under ~15 FPS the kart is also running slow-motion and you are reading two
	-- problems at once.
	{ kind = "dropdown", inst = "FpsCap", pref = "FpsCap", default = 0, options = {
		{ label = "Off", value = 0 },
		{ label = "60 FPS", value = 60 },
		{ label = "45 FPS", value = 45 },
		{ label = "30 FPS", value = 30 },
		{ label = "24 FPS", value = 24 },
		{ label = "20 FPS", value = 20 },
		{ label = "15 FPS", value = 15 },
		{ label = "10 FPS", value = 10 },
	} },

	-- NOT a netcode knob -- it rides here because this tab is the one thing in Settings already gated
	-- on staff, and one overlay does not earn an authored tab of its own. Read by
	-- Controllers/Tutorial/OnboardingDebug; F4 does the same thing as a hold.
	{ kind = "toggle", inst = "OnboardingPlates", pref = "OnboardingPlates", default = false },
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
end

return KartTuning
