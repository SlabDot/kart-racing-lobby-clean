--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartFumes
--[[@description:
	Exhaust fumes puffed out of a kart's authored `FartVfx` attachment while it's moving, rate rising
	with speed. Keyed by MODEL name so a skin fumes without its base kart inheriting it -- the same
	lookup KartFace and the per-skin engine voices use.

	Emitters parented to that attachment in Studio win; the table below is only the fallback for a
	mount that is still empty, so authoring the art later needs no code change.
]]

local RunService = game:GetService("RunService")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Scripts")
local KartController = script:FindFirstAncestor("KartController")

local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))
local VfxGate = require(KartController.Effects.VfxGate)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PerfMode = Import("PerfMode")

local KartFumes = {}

export type Handle = { detach: () -> () }

type Fume = {
	Texture: string,
	Color: ColorSequence,
	Lifetime: NumberRange,
	Speed: NumberRange,
	Size: NumberSequence,
	Spread: number,
	-- Gas rises: a small +Y world acceleration is what stops the cloud reading as jet exhaust.
	Rise: number,
	Rate: number, -- full-speed rate; the authored path uses each emitter's own instead
}

local MIN_SPEED = 6
local FULL_SPEED = 110
-- Share of full rate at MIN_SPEED, so crawling still trickles rather than snapping on at full blast.
local IDLE_SHARE = 0.25
local EMITTER_NAME = "_FumesFX"
local MOUNT_NAME = "FartVfx"

local FUMES: { [string]: Fume } = {
	Kart4_BananaDenis = {
		Texture = "rbxassetid://133237828327238",
		Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(198, 226, 104)),
			ColorSequenceKeypoint.new(0.45, Color3.fromRGB(150, 190, 70)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(120, 132, 62)),
		}),
		Lifetime = NumberRange.new(1.1, 2.1),
		Speed = NumberRange.new(3, 7),
		Size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.8),
			NumberSequenceKeypoint.new(0.3, 3.4),
			NumberSequenceKeypoint.new(1, 6.5),
		}),
		Spread = 35,
		Rise = 5,
		Rate = 65,
	},
	-- Diesel: slower, darker and heavier than the banana's cloud, and it hangs around longer.
	Tank = {
		Texture = "rbxassetid://133237828327238",
		Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(70, 70, 74)),
			ColorSequenceKeypoint.new(0.4, Color3.fromRGB(48, 48, 52)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(32, 32, 36)),
		}),
		Lifetime = NumberRange.new(1.6, 2.8),
		Speed = NumberRange.new(2, 5),
		Size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 1.2),
			NumberSequenceKeypoint.new(0.3, 4.2),
			NumberSequenceKeypoint.new(1, 8.5),
		}),
		Spread = 28,
		Rise = 7,
		Rate = 50,
	},
}

local FADE = NumberSequence.new({
	NumberSequenceKeypoint.new(0, 1),
	NumberSequenceKeypoint.new(0.15, 0.35),
	NumberSequenceKeypoint.new(1, 1),
})

local function build(fume: Fume, parent: Attachment): ParticleEmitter
	local pe = Instance.new("ParticleEmitter")
	pe.Name = EMITTER_NAME
	pe.Texture = fume.Texture
	pe.Color = fume.Color
	pe.Transparency = FADE
	pe.Size = fume.Size
	pe.Lifetime = fume.Lifetime
	pe.Speed = fume.Speed
	pe.SpreadAngle = Vector2.new(fume.Spread, fume.Spread)
	pe.Acceleration = Vector3.new(0, fume.Rise, 0)
	pe.Rotation = NumberRange.new(0, 360)
	pe.RotSpeed = NumberRange.new(-40, 40)
	pe.LightEmission = 0
	pe.LockedToPart = false
	pe.Enabled = false
	pe.Parent = parent
	return pe
end

function KartFumes.attach(kartModel: Model, state: Types.KartState): Handle
	local noop: Handle = { detach = function() end }

	local fume = FUMES[kartModel.Name]
	if not fume then
		return noop
	end

	local container = kartModel:FindFirstChild("VFXContainer")
	local mount = container and container:FindFirstChild(MOUNT_NAME, true)
	if not (mount and mount:IsA("Attachment")) then
		warn(string.format("[KartFumes] %s has fumes defined but no VFXContainer.%s attachment; fumes off",
			kartModel.Name, MOUNT_NAME))
		return noop
	end

	local emitters: { ParticleEmitter } = {}
	for _, d in mount:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			table.insert(emitters, d)
		end
	end
	-- Only the fallback emitter is ours to destroy; authored art outlives the handle.
	local built = #emitters == 0
	if built then
		emitters = { build(fume, mount) }
	end

	-- Each emitter's full-speed rate. Authored art keeps what it was tuned to in Studio, so the speed
	-- ramp scales its own value instead of replacing it with a number from this file.
	local baseRate: { [ParticleEmitter]: number } = {}
	for _, pe in emitters do
		baseRate[pe] = if built then fume.Rate else pe.Rate
	end

	local share = -1
	local function setShare(value: number)
		if share == value then
			return
		end
		share = value
		for _, pe in emitters do
			pe.Rate = baseRate[pe] * value
			pe.Enabled = value > 0
		end
	end
	setShare(0)

	local conn = RunService.Heartbeat:Connect(function()
		-- Exhaust haze is pure scenery, and it runs on every kart at once.
		if not kartModel.Parent or PerfMode.on() or VfxGate.suppressed(kartModel) then
			setShare(0)
			return
		end
		local speed = math.abs(state.velocity)
		if speed < MIN_SPEED then
			setShare(0)
			return
		end
		local t = math.clamp((speed - MIN_SPEED) / (FULL_SPEED - MIN_SPEED), 0, 1)
		setShare(IDLE_SHARE + (1 - IDLE_SHARE) * t)
	end)

	return {
		detach = function()
			conn:Disconnect()
			for _, pe in emitters do
				if built then
					pe:Destroy()
				else
					pe.Enabled = false
				end
			end
		end,
	}
end

return KartFumes
