--!strict
local Debris = game:GetService("Debris")

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

local DUST_COLOR = Color3.fromRGB(220, 210, 180)
local PUFF_COLOR = Color3.fromRGB(250, 250, 250)

local function dustPuff(pos: Vector3)
	local part = Instance.new("Part")
	part.Shape = Enum.PartType.Ball
	part.Size = Vector3.new(2, 2, 2)
	part.Material = Enum.Material.SmoothPlastic
	part.Color = PUFF_COLOR
	part.Transparency = 0.3
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CFrame = CFrame.new(pos)
	part.Parent = workspace

	local att = Instance.new("Attachment")
	att.Parent = part
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
	pe.Color = ColorSequence.new(DUST_COLOR)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.4, 0.7)
	pe.Rate = 0
	pe.Size = NumberSequence.new(1.2, 3)
	pe.Speed = NumberRange.new(3, 7)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.Parent = att
	pe:Emit(18)

	local game_TweenService = game:GetService("TweenService")
	game_TweenService:Create(part, TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(5, 1, 5),
		Transparency = 1,
	}):Play()

	Debris:AddItem(part, 1.5)
end

return {
	Id = "Jump",
	Name = "Jump",
	Icon = "⤴️",
	Description = "Small vertical hop — clear bumps and short walls.",
	Cooldown = 3.0,
	Apply = function(state: Types.KartState)
		-- Lift the kart a few studs FIRST so the next integrator
		-- tick's surface raycast registers airborne. Without this,
		-- surface.onGround = true on the same tick → the grounded
		-- branch zeroes verticalVel (Integrator line ~804) and the
		-- jump never happens.
		state.position = state.position + Vector3.new(0, 4, 0)
		state.verticalVel = 55
		state.onGround = false
		state.justLeftGround = true
		local fwd = Vector3.new(-math.cos(state.yaw), 0, math.sin(state.yaw))
		state.airHorizontalVel = Vector3.new(fwd.X * state.velocity, 0, fwd.Z * state.velocity)
		-- ~1.5s covers up-and-down at default gravity; camera will be
		-- back to its grounded follow well before landing.
		state.cameraFollowAirUntil = os.clock() + 1.5
	end,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)
		if not body then return end

		-- Anchor visuals at the wheels (slightly below body center).
		local groundPos = body.Position - Vector3.new(0, 1.5, 0)

		if not Assets.spawnVFX("Jump", "LaunchPuff", workspace, CFrame.new(groundPos), 1.5) then
			dustPuff(groundPos)
			VFX.burstRing(groundPos, DUST_COLOR, 1, 8, 0.45)
		end

		Assets.playSound("Jump", "Boing", body, 0.8)
	end,
}
