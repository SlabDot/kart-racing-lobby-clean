--!strict
--@title: VictoryVfx
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Cosmetic victory-burst builders, keyed by name (VictoryConfig entry's `vfx`). A
	builder spawns a non-replicated emitter on a winner kart and returns a handle whose
	destroy() tears it down. VictorySequence runs these LOCALLY on every winner kart, so
	all clients see the podium sparkle without any replication. Add a celebration's
	look = one builder here.

	No Init/Start — a plain helper module; the loader just requires it.
]]

local VictoryVfx = {}

export type Handle = { destroy: () -> () }

local NOOP: Handle = { destroy = function() end }

local function bodyOf(kart: Model): BasePart?
	local b = kart:FindFirstChild("Body")
	return (b and b:IsA("BasePart")) and b or nil
end

-- Colorful upward confetti/sparkle burst over the kart.
local function confetti(kart: Model): Handle
	local body = bodyOf(kart)
	if not body then
		return NOOP
	end
	local att = Instance.new("Attachment")
	att.Name = "_VictoryVfx"
	att.Position = Vector3.new(0, 3, 0)
	att.Parent = body

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 80, 80)),
		ColorSequenceKeypoint.new(0.25, Color3.fromRGB(255, 220, 60)),
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(80, 220, 120)),
		ColorSequenceKeypoint.new(0.75, Color3.fromRGB(80, 160, 255)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(220, 120, 255)),
	})
	pe.Lifetime = NumberRange.new(1.4, 2.4)
	pe.Speed = NumberRange.new(16, 30)
	pe.SpreadAngle = Vector2.new(160, 160)
	pe.Rate = 35
	pe.Rotation = NumberRange.new(0, 360)
	pe.RotSpeed = NumberRange.new(-220, 220)
	pe.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.7),
		NumberSequenceKeypoint.new(1, 0.2),
	})
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.1),
		NumberSequenceKeypoint.new(0.8, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Acceleration = Vector3.new(0, -22, 0)
	pe.LightEmission = 0.4
	pe.Parent = att
	pe:Emit(70)

	return {
		destroy = function()
			att:Destroy()
		end,
	}
end

VictoryVfx.builders = {
	confetti = confetti,
} :: { [string]: (Model) -> Handle }

-- Resolve a builder by name; nil if unknown.
function VictoryVfx.get(name: string?): ((Model) -> Handle)?
	return name and VictoryVfx.builders[name] or nil
end

return VictoryVfx
