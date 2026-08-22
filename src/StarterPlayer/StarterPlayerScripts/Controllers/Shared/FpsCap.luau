--!strict
--@title: FpsCap
--[[@description:
	Staff-only frame-rate limiter (Settings > Karts), for testing the low-FPS paths on a machine that
	is too fast to hit them. Burns the tail of each frame on the main thread, so the WHOLE engine loop
	slows: every RenderStep and Heartbeat dt grows for real, the kart sim's fixed-step accumulator
	starts catching up several ticks at once, and KartCamera's per-frame gates see the spacing a phone
	gives them. Nothing downstream can tell this apart from a slow device, which is the point.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local KartTuning = require(script.Parent.KartTuning)

local FpsCap = {}

local player = Players.LocalPlayer
local ATTR = "Setting_FpsCap"

-- Blocking is the only lever. A Heartbeat handler may yield, but yielding hands the frame back and
-- the engine finishes it on time; only holding the main thread pushes the next frame out. Bound at
-- Heartbeat (end of frame) rather than inside the RenderStep chain so it reads as "the frame took
-- longer" to everything that measures dt, instead of landing between two camera binds.
local MAX_SPIN = 0.25 -- never hold the client longer than this, whatever the cap says
local MIN_CAP = 5

local target = 0
local nextFrame = 0
local conn: RBXScriptConnection? = nil

local function spin()
	local now = os.clock()
	local budget = 1 / target
	-- Resync only on a REAL hitch (a whole budget behind), never on the few ms of frame work that
	-- happens after this handler returns. Resyncing on every overrun made the cadence "budget + however
	-- long the frame took", so a 30 cap on a 9ms machine delivered 23 -- and the gap grew with the
	-- scene, which is the one thing a frame-rate test may not do. Absorbed instead: a frame that ran
	-- long shortens the next spin and the average lands on the number in the dropdown.
	if now - nextFrame > budget then
		nextFrame = now
	end
	nextFrame += budget
	local deadline = math.min(nextFrame, now + MAX_SPIN)
	-- selene: allow(empty_loop)
	-- The spin IS the cap: yielding here would hand the frame back and defeat the whole point.
	while os.clock() < deadline do
	end
end

-- Gated on staff for the same three reasons the Karts tab is (see KartTuning.visible), and re-read
-- whenever the rank lands: Role arrives from the server after Init, so a cap resolved once at require
-- time would refuse every staff member.
function FpsCap.apply()
	local v = tonumber(player:GetAttribute(ATTR))
	local want = if v and v >= MIN_CAP and KartTuning.visible() then v else 0
	if want == target then
		return
	end
	target = want
	if conn then
		conn:Disconnect()
		conn = nil
	end
	if target > 0 then
		nextFrame = 0
		conn = RunService.Heartbeat:Connect(spin)
	end
end

FpsCap.apply()
player:GetAttributeChangedSignal(ATTR):Connect(FpsCap.apply)
player:GetAttributeChangedSignal("Role"):Connect(FpsCap.apply)
player:GetAttributeChangedSignal("RoleHidden"):Connect(FpsCap.apply)

return FpsCap
