--!strict
--@title: KartFX
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Ground-effect controller for one kart (own or spectated; no replication). Runs a
	single-winner selector over kartModel.VFXContainer, keeping exactly one folder
	emitting (or none): Drifting (drift or standstill rev; tier-aware via Drifting1/2/3),
	SideTurns (steering, drift key up), TireTrails (moving straight), or nil.

	Inside Drifting, "Back" runs the whole slide while "Forward"/"Foward" only lights up
	once the slide is sufficiently sideways (slip-angle hysteresis). Exhaust/Nitro folders
	are owned elsewhere. Emitter lists are gathered once at attach().
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local Utilities = Shared:WaitForChild("Utilities")
local KartController = script:FindFirstAncestor("KartController")

local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local VfxGate = require(KartController.Effects.VfxGate)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PerfMode = Import("PerfMode")
local Log = Import("Scripts/Log")

local KartFX = {}

local LOG_FX = false

local STEER_DEADZONE = 0.1
local MOVING_SPEED = 5
-- Slip thresholds with hysteresis gating Drifting/Forward over Drifting/Back, as
-- FRACTIONS of the kart's own DriftMaxSlipAngle: slip pins near the cap when committed,
-- so Forward only lights up there. Absolute angles went dark the moment the cap was
-- tightened, taking the whole Forward plume with them.
local FORWARD_ON_FRAC = 0.78
local FORWARD_OFF_FRAC = 0.69
local DEFAULT_SLIP_CAP = math.rad(74)
local TIER_UP_BURST = 14 -- particles per emitter popped the moment a drift reaches a new tier

export type Handle = {
	detach: () -> (),
}

type Emitter = ParticleEmitter | Trail | Beam

-- Effects the art pins to a spinning wheel can't sit in VFXContainer; this attribute joins them to the
-- pool that burns whenever the kart is moving on the ground.
local POOL_ATTR = "KartFX"

local function isEmitter(d: Instance): boolean
	return d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam")
end

-- Gather every emitter under `root`, optionally skipping anything that lives
-- inside one of the `blocked` instances (used to split Back/Forward out of the
-- base Drifting list).
local function gather(root: Instance, blocked: { Instance? }?): { Emitter }
	local out: { Emitter } = {}
	for _, d in root:GetDescendants() do
		if not isEmitter(d) then continue end
		if blocked then
			local skip = false
			for _, b in blocked do
				if b and d:IsDescendantOf(b) then skip = true; break end
			end
			if skip then continue end
		end
		table.insert(out, d :: Emitter)
	end
	return out
end

local function setOn(list: { Emitter }, on: boolean)
	for _, e in list do (e :: any).Enabled = on end
end

function KartFX.attach(
	kartModel: Model,
	state: Types.KartState,
	getInput: () -> Types.Input?,
	slipCap: number?
): Handle
	local container = kartModel:WaitForChild("VFXContainer", 10)
	if not container then
		warn("[KartFX] No VFXContainer; effects off")
		return { detach = function() end }
	end

	-- Emitter pools, resolved once.
	local baseDrift: { Emitter } = {}
	local tierDrift: { { Emitter } } = { {}, {}, {} } -- [1]=Drifting1 .. [3]=Drifting3
	local backDrift: { Emitter } = {}
	local fwdDrift: { Emitter } = {}
	local sideTurns: { Emitter } = {}
	local tireTrails: { Emitter } = {}
	local driving: { Emitter } = {}

	local driftFolder = container:FindFirstChild("Drifting")
	if driftFolder then
		local back = driftFolder:FindFirstChild("Back")
		-- tolerate the "Foward" misspelling so a mis-named rig still gets gated
		local fwd = driftFolder:FindFirstChild("Forward") or driftFolder:FindFirstChild("Foward")
		if back then backDrift = gather(back) end
		if fwd then
			fwdDrift = gather(fwd)
		else
			warn("[KartFX] Drifting has no Forward/Foward subfolder; Forward can't be gated")
		end
		baseDrift = gather(driftFolder, { back, fwd })
	else
		warn("[KartFX] Drifting folder missing; drift effect off")
	end

	for tier = 1, 3 do
		local f = container:FindFirstChild("Drifting" .. tier)
		if f then tierDrift[tier] = gather(f) end
	end

	local sideFolder = container:FindFirstChild("SideTurns")
	if sideFolder then sideTurns = gather(sideFolder) else warn("[KartFX] SideTurns missing") end
	local trailFolder = container:FindFirstChild("TireTrails")
	if trailFolder then tireTrails = gather(trailFolder) else warn("[KartFX] TireTrails missing") end
	for _, d in kartModel:GetDescendants() do
		if isEmitter(d) and d:GetAttribute(POOL_ATTR) == "Driving" then table.insert(driving, d :: Emitter) end
	end

	-- Tier-specific list when authored and non-empty, else the base list, so tiers
	-- can be opted into one at a time.
	-- Walks DOWN to the best authored set rather than straight to baseDrift. Tier 4 has no
	-- Drifting4 emitters authored, and dropping it to the plain sparks made the highest tier look
	-- weaker than the one below it. A new tier is a config row; its VFX is a model change.
	local function listForTier(tier: number): { Emitter }
		for i = tier, 1, -1 do
			local t = tierDrift[i]
			if t and #t > 0 then return t end
		end
		return baseDrift
	end

	-- normalize to a known-off starting point
	local allPools = { baseDrift, tierDrift[1], tierDrift[2], tierDrift[3], backDrift, fwdDrift, sideTurns, tireTrails, driving }
	local function allOff()
		for _, p in allPools do setOn(p, false) end
	end
	allOff()

	local active: string? = nil
	local activeDrift: { Emitter }? = nil
	local activeTier = 0
	local forwardOn = false
	local drivingOn = false
	local lastLog = 0
	local alive = true
	local suppressedNow = false
	local trove = ModuleUtils.Trove.new()

	local cap = if slipCap and slipCap > 0 then slipCap else DEFAULT_SLIP_CAP
	local FORWARD_ON_SLIP = cap * FORWARD_ON_FRAC
	local FORWARD_OFF_SLIP = cap * FORWARD_OFF_FRAC

	local function slipAngle(): number
		return math.abs(MathUtil.shortestArcDelta(state.yaw, state.velDirAngle))
	end

	trove:Connect(RunService.Heartbeat, function()
		if not alive or not kartModel.Parent then return end

		-- Cross-layer kart (another match): kill every emitter so its dust/trails don't leak.
		if VfxGate.suppressed(kartModel) then
			if not suppressedNow then
				suppressedNow = true
				allOff()
				active, activeDrift, activeTier, forwardOn, drivingOn = nil, nil, 0, false, false
			end
			return
		end
		suppressedNow = false

		local input = getInput()
		if not input then return end

		-- Choose the winning effect for this frame.
		local target: string? = nil
		local moving = math.abs(state.velocity) > MOVING_SPEED
		if state.revActive then
			target = "Drifting" -- standstill burnout reuses the drift trail/smoke
		elseif state.onGround and moving then
			if state.drift then
				target = "Drifting"
			elseif PerfMode.on() then
				-- Perf keeps DRIFTING and drops the rest: the drift plume is the tier read the player
				-- charges a boost off, where side dust and straight-line tire trails are scenery that
				-- happens to run on every kart on the grid, every frame.
				target = nil
			elseif math.abs(input.steer) > STEER_DEADZONE and not input.drift then
				target = "SideTurns"
			else
				target = "TireTrails"
			end
		end

		if (target ~= nil) ~= drivingOn then
			drivingOn = target ~= nil
			setOn(driving, drivingOn)
		end

		local tier = state.driftTier or 0

		-- Tier swap while staying in Drifting (no target change).
		if target == "Drifting" and active == "Drifting" and tier ~= activeTier then
			if activeDrift then setOn(activeDrift, false) end
			local tierList = listForTier(tier)
			activeDrift = tierList
			setOn(tierList, true)
			if tier > activeTier then
				for _, e in tierList do
					if e:IsA("ParticleEmitter") then e:Emit(TIER_UP_BURST) end
				end
			end
			activeTier = tier
			if LOG_FX then Log.printf("[FX] tier -> %d", tier) end
		end

		-- While drifting, update the Forward gate every frame via hysteresis.
		if active == "Drifting" then
			local slip = slipAngle()
			local want = forwardOn
			if slip > FORWARD_ON_SLIP then want = true
			elseif slip < FORWARD_OFF_SLIP then want = false end
			if want ~= forwardOn then
				forwardOn = want
				setOn(fwdDrift, want)
			end
			if workspace:GetAttribute("Kart_DriftLog") == true and (os.clock() - lastLog) > 0.15 and Log.isVerbose() then
				lastLog = os.clock()
				Log.printf("[DriftFX] slip=%.1f fwd=%s (on>=%.0f/off<%.0f) tier=%d v=%.1f",
					math.deg(slip), tostring(forwardOn), math.deg(FORWARD_ON_SLIP), math.deg(FORWARD_OFF_SLIP),
					tier, state.velocity)
			end
		end

		if target == active then return end

		-- Tear down the outgoing effect.
		if active == "Drifting" then
			if activeDrift then setOn(activeDrift, false) end
			setOn(backDrift, false)
			setOn(fwdDrift, false)
			forwardOn = false
			activeDrift = nil
			activeTier = 0
		elseif active == "SideTurns" then
			setOn(sideTurns, false)
		elseif active == "TireTrails" then
			setOn(tireTrails, false)
		end

		-- Bring up the incoming effect.
		if target == "Drifting" then
			activeDrift = listForTier(tier)
			setOn(activeDrift, true)
			setOn(backDrift, true) -- Back runs the whole slide
			forwardOn = slipAngle() > FORWARD_ON_SLIP -- Forward only if already sideways
			setOn(fwdDrift, forwardOn)
			activeTier = tier
		elseif target == "SideTurns" then
			setOn(sideTurns, true)
		elseif target == "TireTrails" then
			setOn(tireTrails, true)
		end

		active = target
		if LOG_FX then Log.printf("[FX] -> %s (tier=%d)", tostring(target), tier) end
	end)

	trove:Add(function()
		if kartModel.Parent then allOff() end
	end)

	return {
		detach = function()
			if not alive then return end
			alive = false
			trove:Clean()
		end,
	}
end

return KartFX
