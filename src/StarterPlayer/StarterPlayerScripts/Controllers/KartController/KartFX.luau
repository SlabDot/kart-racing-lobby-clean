--!strict
--@title: KartFX
--@author: wharkk
--@date: 05/07/26
--[[@description:
	Per-kart visual effect controller. Driver-side or spectator-side;
	no replication.

	Mutual-exclusive state machine over folders under
	kartModel.VFXContainer:
	  Drifting    active when state.drift and the kart is moving and grounded.
	              Mario-Kart tier-aware: if VFXContainer has Drifting1 /
	              Drifting2 / Drifting3 subfolders, the one matching
	              state.driftTier is enabled (with Drifting itself as a
	              fallback if the tier subfolder is missing). The base
	              Drifting folder is used while tier == 0.
	  SideTurns   active when |input.steer| > STEER_THRESHOLD and moving and grounded AND the drift key is not held. Held drift suppresses SideTurns so only the Drifting FX (or nothing, when state.drift is false due to velocity/airborne) shows.
	  TireTrails  active when moving and grounded with no significant steer.
	  none        when stationary, airborne, or stateRef/input unavailable.

	Exactly one of those folders has its descendant ParticleEmitters
	and Trails enabled at any time, or none. Exhaust and Nitro folders
	are not read or written here, their state is owned elsewhere.

	Per-frame work is a state read plus an early-out compare against
	currentActive. Toggling Enabled only happens on transition. Effect
	descendants are walked once at attach() and cached.

	Reverse driving uses math.abs(state.velocity), so reversing while
	steering produces SideTurns the same way forward steering does.
	Cosmetic and intentional; this layer does not gate by sign.

	Instance pattern: attach() returns a Handle with detach(). Each
	kart instance gets its own Heartbeat connection. Idempotent detach.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))

local KartFX = {}

local DEBUG_FX_LOG = false

local STEER_THRESHOLD = 0.1
local VELOCITY_THRESHOLD = 5
-- Slip angle (yaw vs motion direction) gating the authored Drifting/Forward trails
-- on top of Drifting/Back. The slip ramps up to and PINS at the drift cap (60 deg =
-- DriftMaxSlipAngle) when fully committed, so we only want Forward right up against
-- that cap. On at 57 deg (essentially maxed), off at 50 (eased out of the slide).
local SIDEWAYS_SLIP_ON = math.rad(58)
local SIDEWAYS_SLIP_OFF = math.rad(51)

export type Handle = {
	detach: () -> (),
}

type EffectInstance = ParticleEmitter | Trail

local function collectEffects(folder: Instance, into: { EffectInstance })
	for _, d in folder:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Trail") then
			table.insert(into, d :: EffectInstance)
		end
	end
end

-- Collect a folder's FX, but skip anything inside the excluded subfolders (used to
-- keep the Drifting/Back + Drifting/Forward subfolders out of the base drift list
-- so they can be toggled independently).
local function collectEffectsExcluding(folder: Instance, exclude: { Instance? }, into: { EffectInstance })
	for _, d in folder:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Trail") then
			local skip = false
			for _, ex in exclude do
				if ex and d:IsDescendantOf(ex) then
					skip = true
					break
				end
			end
			if not skip then
				table.insert(into, d :: EffectInstance)
			end
		end
	end
end

local function setEnabled(list: { EffectInstance }, enabled: boolean)
	for _, fx in list do
		fx.Enabled = enabled
	end
end

function KartFX.attach(
	kartModel: Model,
	state: Types.KartState,
	getInput: () -> Types.Input?
): Handle
	local driftingFx: { EffectInstance } = {}
	-- Tier subfolders are optional. Empty list = "no separate FX for this
	-- tier"; we fall through to the base driftingFx in that case so the
	-- existing single-folder VFX still works.
	local driftingTier1Fx: { EffectInstance } = {}
	local driftingTier2Fx: { EffectInstance } = {}
	local driftingTier3Fx: { EffectInstance } = {}
	local sideTurnsFx: { EffectInstance } = {}
	local tireTrailsFx: { EffectInstance } = {}
	-- Authored Drifting subfolders, toggled independently of the base/tier drift FX:
	-- Back trails the whole slide; Forward only switches on when the drift is sideways.
	local driftBackFx: { EffectInstance } = {}
	local driftForwardFx: { EffectInstance } = {}
	local currentActive: string? = nil
	local bound = true
	local trove = ModuleUtils.Trove.new()

	local vfxContainer = kartModel:WaitForChild("VFXContainer", 10)
	if not vfxContainer then
		warn("[KartFX] No VFXContainer in kartModel, FX disabled")
		return { detach = function() end }
	end

	local drifting = vfxContainer:FindFirstChild("Drifting")
	if drifting then
		-- Pull Drifting/Back and Drifting/Forward into their own lists; the base
		-- driftingFx is everything else under Drifting.
		local backFolder = drifting:FindFirstChild("Back")
		-- Accept the common misspelling "Foward" so a mis-named rig folder still
		-- gets controlled (an unfound folder = empty list = we can't disable it, so
		-- its emitters would play on their authored default = "shown whenever").
		local forwardFolder = drifting:FindFirstChild("Forward") or drifting:FindFirstChild("Foward")
		if backFolder then collectEffects(backFolder, driftBackFx) end
		if forwardFolder then
			collectEffects(forwardFolder, driftForwardFx)
		else
			warn("[KartFX] VFXContainer.Drifting has no 'Forward'/'Foward' subfolder -- Forward trails can't be gated")
		end
		collectEffectsExcluding(drifting, { backFolder, forwardFolder }, driftingFx)
	else
		warn("[KartFX] VFXContainer.Drifting missing, drifting effect disabled")
	end

	local driftingTier1 = vfxContainer:FindFirstChild("Drifting1")
	if driftingTier1 then collectEffects(driftingTier1, driftingTier1Fx) end
	local driftingTier2 = vfxContainer:FindFirstChild("Drifting2")
	if driftingTier2 then collectEffects(driftingTier2, driftingTier2Fx) end
	local driftingTier3 = vfxContainer:FindFirstChild("Drifting3")
	if driftingTier3 then collectEffects(driftingTier3, driftingTier3Fx) end

	local sideTurns = vfxContainer:FindFirstChild("SideTurns")
	if sideTurns then
		collectEffects(sideTurns, sideTurnsFx)
	else
		warn("[KartFX] VFXContainer.SideTurns missing, side-turn effect disabled")
	end

	local tireTrails = vfxContainer:FindFirstChild("TireTrails")
	if tireTrails then
		collectEffects(tireTrails, tireTrailsFx)
	else
		warn("[KartFX] VFXContainer.TireTrails missing, tire-trail effect disabled")
	end

	-- start from a known state regardless of authored Enabled defaults
	setEnabled(driftingFx, false)
	setEnabled(driftingTier1Fx, false)
	setEnabled(driftingTier2Fx, false)
	setEnabled(driftingTier3Fx, false)
	setEnabled(driftBackFx, false)
	setEnabled(driftForwardFx, false)
	setEnabled(sideTurnsFx, false)
	setEnabled(tireTrailsFx, false)

	-- Pick which Drifting* list to enable for a given tier. Returns the
	-- tier-specific list when authored AND non-empty, base Drifting
	-- otherwise. Empty tier subfolders deliberately fall back so the user
	-- can opt in tier-by-tier (e.g. ship Drifting3 sparks first, leave
	-- t1/t2 as the base FX) without authoring every level.
	local function fxForTier(tier: number): { EffectInstance }
		if tier == 3 and #driftingTier3Fx > 0 then return driftingTier3Fx end
		if tier == 2 and #driftingTier2Fx > 0 then return driftingTier2Fx end
		if tier == 1 and #driftingTier1Fx > 0 then return driftingTier1Fx end
		return driftingFx
	end

	local currentDriftFx: { EffectInstance }? = nil
	local currentTier = 0
	local currentForwardOn = false
	local lastDriftLog = 0

	trove:Connect(RunService.Heartbeat, function()
		if not bound or not kartModel.Parent then return end
		local input = getInput()
		if not input then return end

		local target: string? = nil
		local moving = math.abs(state.velocity) > VELOCITY_THRESHOLD
		if state.revActive then
			-- Stationary burnout (brake+gas hold): throw the same Drifting trail/smoke
			-- the powerslide uses, even though we're not moving.
			target = "Drifting"
		elseif state.onGround and moving then
			if state.drift then
				target = "Drifting"
			elseif math.abs(input.steer) > STEER_THRESHOLD and not input.drift then
				target = "SideTurns"
			else
				target = "TireTrails"
			end
		end

		local tier = state.driftTier or 0
		-- Tier-change while drifting: swap the active Drifting* list even
		-- if target didn't change. Done before the target-change branch so
		-- a target swap also re-resolves the right tier list.
		if target == "Drifting" and target == currentActive and tier ~= currentTier then
			if currentDriftFx then setEnabled(currentDriftFx, false) end
			currentDriftFx = fxForTier(tier)
			setEnabled(currentDriftFx, true)
			currentTier = tier
			if DEBUG_FX_LOG then
				print(string.format("[FX] drift tier -> %d", tier))
			end
		end

		-- Forward trails: switch on only once the slide is sideways enough, updated
		-- every frame while drifting (not just on transitions). Back is already on.
		if currentActive == "Drifting" then
			local slip = math.abs(MathUtil.shortestArcDelta(state.yaw, state.velDirAngle))
			-- Hysteresis: turn Forward ON only past the high threshold, OFF below the
			-- low one, so it stays on through small slip wobble while fully sideways.
			local sideways = currentForwardOn
			if slip > SIDEWAYS_SLIP_ON then
				sideways = true
			elseif slip < SIDEWAYS_SLIP_OFF then
				sideways = false
			end
			if sideways ~= currentForwardOn then
				currentForwardOn = sideways
				setEnabled(driftForwardFx, sideways)
			end

			-- Debug: set workspace attribute Kart_DriftLog = true to print the live
			-- slip angle (degrees) and the Forward on/off state while drifting.
			if workspace:GetAttribute("Kart_DriftLog") == true and (os.clock() - lastDriftLog) > 0.15 then
				lastDriftLog = os.clock()
				print(string.format(
					"[DriftFX] slip=%.1f deg  fwd=%s  (on>=%.0f / off<%.0f)  yaw=%.1f velDir=%.1f tier=%d v=%.1f",
					math.deg(slip), tostring(currentForwardOn),
					math.deg(SIDEWAYS_SLIP_ON), math.deg(SIDEWAYS_SLIP_OFF),
					math.deg(state.yaw), math.deg(state.velDirAngle), tier, state.velocity
				))
			end
		end

		if target == currentActive then return end

		if currentActive == "Drifting" then
			if currentDriftFx then setEnabled(currentDriftFx, false) end
			setEnabled(driftBackFx, false)
			setEnabled(driftForwardFx, false)
			currentForwardOn = false
			currentDriftFx = nil
			currentTier = 0
		elseif currentActive == "SideTurns" then
			setEnabled(sideTurnsFx, false)
		elseif currentActive == "TireTrails" then
			setEnabled(tireTrailsFx, false)
		end

		if target == "Drifting" then
			currentDriftFx = fxForTier(tier)
			setEnabled(currentDriftFx, true)
			-- Back trails the whole slide; Forward only if already fully sideways on entry.
			setEnabled(driftBackFx, true)
			currentForwardOn = math.abs(MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)) > SIDEWAYS_SLIP_ON
			setEnabled(driftForwardFx, currentForwardOn)
			currentTier = tier
		elseif target == "SideTurns" then
			setEnabled(sideTurnsFx, true)
		elseif target == "TireTrails" then
			setEnabled(tireTrailsFx, true)
		end

		currentActive = target

		if DEBUG_FX_LOG then
			print(string.format("[FX] -> %s (tier=%d)", tostring(target), tier))
		end
	end)

	trove:Add(function()
		if kartModel.Parent then
			setEnabled(driftingFx, false)
			setEnabled(driftingTier1Fx, false)
			setEnabled(driftingTier2Fx, false)
			setEnabled(driftingTier3Fx, false)
			setEnabled(driftBackFx, false)
			setEnabled(driftForwardFx, false)
			setEnabled(sideTurnsFx, false)
			setEnabled(tireTrailsFx, false)
		end
	end)

	local function detach()
		if not bound then return end
		bound = false
		trove:Clean()
	end

	return { detach = detach }
end

return KartFX
