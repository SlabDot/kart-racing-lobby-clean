--!strict
--@title: KartFX
--@author: wharkk
--@date: 05/07/26
--[[@description:
	Per-kart visual effect controller. Driver-side, no replication.

	Mutual-exclusive state machine over three folders under
	kartModel.VFXContainer:
	  Drifting    active when state.drift and the kart is moving and grounded.
	  SideTurns   active when |input.steer| > STEER_THRESHOLD and moving and grounded.
	  TireTrails  active when moving and grounded with no significant steer.
	  none        when stationary, airborne, or stateRef/input unavailable.

	Exactly one of those folders has its descendant ParticleEmitters
	and Trails enabled at any time, or none. Exhaust and Nitro folders
	are not read or written here, their state is owned elsewhere.

	Per-frame work is a state read plus an early-out compare against
	currentActive. Toggling Enabled only happens on transition. Effect
	descendants are walked once at start() and cached.

	Reverse driving uses math.abs(state.velocity), so reversing while
	steering produces SideTurns the same way forward steering does.
	Cosmetic and intentional; this layer does not gate by sign.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))

local KartFX = {}

local DEBUG_FX_LOG = false

local STEER_THRESHOLD = 0.1
local VELOCITY_THRESHOLD = 5

type EffectInstance = ParticleEmitter | Trail

local stateRef: Types.KartState? = nil
local inputGetter: (() -> Types.Input?)? = nil
local connection: RBXScriptConnection? = nil

local driftingFx: { EffectInstance } = {}
local sideTurnsFx: { EffectInstance } = {}
local tireTrailsFx: { EffectInstance } = {}

local currentActive: string? = nil

local function collectEffects(folder: Instance, into: { EffectInstance })
	for _, d in folder:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Trail") then
			table.insert(into, d :: EffectInstance)
		end
	end
end

local function setEnabled(list: { EffectInstance }, enabled: boolean)
	for _, fx in list do
		fx.Enabled = enabled
	end
end

function KartFX.start(
	kartModel: Model,
	state: Types.KartState,
	getInput: () -> Types.Input?
)
	if connection then
		connection:Disconnect()
		connection = nil
	end
	table.clear(driftingFx)
	table.clear(sideTurnsFx)
	table.clear(tireTrailsFx)
	currentActive = nil
	stateRef = state
	inputGetter = getInput

	local vfxContainer = kartModel:FindFirstChild("VFXContainer")
	if not vfxContainer then
		warn("[KartFX] No VFXContainer in kartModel, FX disabled")
		return
	end

	local drifting = vfxContainer:FindFirstChild("Drifting")
	if drifting then
		collectEffects(drifting, driftingFx)
	else
		warn("[KartFX] VFXContainer.Drifting missing, drifting effect disabled")
	end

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
	setEnabled(sideTurnsFx, false)
	setEnabled(tireTrailsFx, false)

	connection = RunService.Heartbeat:Connect(function()
		local s = stateRef
		local g = inputGetter
		if not s or not g then return end
		local input = g()
		if not input then return end

		local target: string? = nil
		local moving = math.abs(s.velocity) > VELOCITY_THRESHOLD
		if s.onGround and moving then
			if s.drift then
				target = "Drifting"
			elseif math.abs(input.steer) > STEER_THRESHOLD then
				target = "SideTurns"
			else
				target = "TireTrails"
			end
		end

		if target == currentActive then return end

		if currentActive == "Drifting" then
			setEnabled(driftingFx, false)
		elseif currentActive == "SideTurns" then
			setEnabled(sideTurnsFx, false)
		elseif currentActive == "TireTrails" then
			setEnabled(tireTrailsFx, false)
		end

		if target == "Drifting" then
			setEnabled(driftingFx, true)
		elseif target == "SideTurns" then
			setEnabled(sideTurnsFx, true)
		elseif target == "TireTrails" then
			setEnabled(tireTrailsFx, true)
		end

		currentActive = target

		if DEBUG_FX_LOG then
			print(string.format("[FX] -> %s", tostring(target)))
		end
	end)
end

function KartFX.stop()
	if connection then
		connection:Disconnect()
		connection = nil
	end

	setEnabled(driftingFx, false)
	setEnabled(sideTurnsFx, false)
	setEnabled(tireTrailsFx, false)

	table.clear(driftingFx)
	table.clear(sideTurnsFx)
	table.clear(tireTrailsFx)
	currentActive = nil
	stateRef = nil
	inputGetter = nil
end

return KartFX
