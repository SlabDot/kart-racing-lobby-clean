--!nonstrict
-- World/DayNight: drives Lighting.ClockTime on a configurable day-length and
-- interpolates Ambient/FogStart/FogEnd between user-supplied color stops keyed
-- on in-game hour. Server-driven; intended to be started once at boot.
--
-- HourChanged fires on every whole in-game hour. IsNight fires when crossing
-- 19:00/06:00 boundaries (configurable via transitions, but the night-flag
-- threshold is fixed at hours >= 19 or < 6 to keep the API tiny).
--
-- local DayNight = require(Packages.World.DayNight)
-- DayNight.start({
--   dayLengthSecs = 600,
--   startHour     = 6,
--   transitions   = {
--     {  6, { ambient = Color3.fromRGB(70,80,100),  fog = 200 } },
--     { 12, { ambient = Color3.fromRGB(130,140,150), fog = 800 } },
--     { 18, { ambient = Color3.fromRGB(90,70,60),    fog = 300 } },
--     { 22, { ambient = Color3.fromRGB(20,20,40),    fog = 80  } },
--   },
-- })
-- DayNight.setHour(20); DayNight.hour()
-- DayNight.HourChanged:Connect(function(int) end)
-- DayNight.IsNight:Connect(function(bool) end)

local Lighting   = game:GetService("Lighting")
local RunService = game:GetService("RunService")

local Signal = require(script.Parent.Parent.Parent.Signal)
local Motion = require(script.Parent.Parent.Parent.Motion)

local DayNight = {}
DayNight.HourChanged = Signal.new()
DayNight.IsNight = Signal.new()

local state = {
	running       = false,
	hour          = 6,           -- 0..24
	dayLengthSecs = 600,
	transitions   = {},
	conn          = nil,
	lastWhole     = -1,
	lastIsNight   = false,
}

local function sortTransitions(t)
	local copy = table.clone(t)
	table.sort(copy, function(a, b) return a[1] < b[1] end)
	return copy
end

local function lerpColor(a: Color3, b: Color3, k: number): Color3
	return Color3.new(a.R + (b.R - a.R) * k, a.G + (b.G - a.G) * k, a.B + (b.B - a.B) * k)
end

local function sampleAt(hour: number)
	local stops = state.transitions
	if #stops == 0 then return nil end
	local prev, nextStop = stops[#stops], stops[1]
	for i, stop in ipairs(stops) do
		if stop[1] > hour then nextStop = stop; prev = stops[i - 1] or stops[#stops]; break end
		prev = stop; nextStop = stops[(i % #stops) + 1]
	end
	local pHour = prev[1]
	local nHour = nextStop[1]
	if nHour <= pHour then nHour += 24 end
	local h = hour
	if h < pHour then h += 24 end
	local span = nHour - pHour
	local k = span > 0 and (h - pHour) / span or 0
	return {
		ambient = lerpColor(prev[2].ambient, nextStop[2].ambient, k),
		fog     = prev[2].fog + (nextStop[2].fog - prev[2].fog) * k,
	}
end

local function apply(hour: number)
	Lighting.ClockTime = hour
	local s = sampleAt(hour); if not s then return end
	Lighting.Ambient = s.ambient
	Lighting.OutdoorAmbient = s.ambient
	Lighting.FogStart = math.max(0, s.fog * 0.25)
	Lighting.FogEnd = s.fog
end

local function isNightHour(h: number): boolean
	return h >= 19 or h < 6
end

function DayNight.start(opts)
	if state.running then return end
	opts = opts or {}
	state.dayLengthSecs = opts.dayLengthSecs or 600
	state.hour = opts.startHour or 6
	state.transitions = sortTransitions(opts.transitions or {})
	state.running = true
	state.lastWhole = math.floor(state.hour)
	state.lastIsNight = isNightHour(state.hour)
	apply(state.hour)

	state.conn = RunService.Heartbeat:Connect(function(dt)
		local hoursPerSec = 24 / state.dayLengthSecs
		state.hour = (state.hour + dt * hoursPerSec) % 24
		apply(state.hour)
		local whole = math.floor(state.hour)
		if whole ~= state.lastWhole then
			state.lastWhole = whole
			DayNight.HourChanged:Fire(whole)
			local night = isNightHour(state.hour)
			if night ~= state.lastIsNight then
				state.lastIsNight = night
				DayNight.IsNight:Fire(night)
			end
		end
	end)
end

function DayNight.stop()
	if state.conn then state.conn:Disconnect(); state.conn = nil end
	state.running = false
end

function DayNight.setHour(h: number, fadeSecs: number?)
	state.hour = h % 24
	if fadeSecs and fadeSecs > 0 then
		local s = sampleAt(state.hour)
		if s then
			Motion.tween(Lighting, { Ambient = s.ambient, OutdoorAmbient = s.ambient, FogEnd = s.fog, FogStart = math.max(0, s.fog * 0.25) }, fadeSecs)
		end
		Lighting.ClockTime = state.hour
	else
		apply(state.hour)
	end
	state.lastWhole = math.floor(state.hour)
end

function DayNight.hour(): number return state.hour end

function DayNight.Destroy()
	DayNight.stop()
end

return DayNight
