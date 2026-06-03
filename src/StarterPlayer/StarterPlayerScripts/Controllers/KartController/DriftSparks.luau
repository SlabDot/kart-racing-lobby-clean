--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: DriftSparks
--[[@description:
	Per-kart Mario-Kart-style drift sparks. While the kart is power-sliding
	(state.drift, grounded, moving), two emitters at the rear corners throw
	sparks whose COLOUR escalates with the drift charge tier -- the classic
	"the longer you hold, the hotter the sparks" tell:
	  tier 0  warm white  (charging toward the first boost)
	  tier 1  blue
	  tier 2  orange
	  tier 3  pink/purple (max charge)
	So you can read your boost level at a glance, and the higher tiers look
	progressively cooler. Pure cosmetic, no replication.

	attach(kartModel, state) -> Handle{ detach }. One Heartbeat per kart;
	colour/rate only update on a tier change, not every frame.
]]

local RunService = game:GetService("RunService")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))

local DriftSparks = {}

export type Handle = { detach: () -> () }

local VELOCITY_THRESHOLD = 5

-- Charge-tier spark colours (MK progression).
local TIER_COLORS: { [number]: Color3 } = {
	[0] = Color3.fromRGB(255, 235, 160), -- warm white, pre-tier-1 charge
	[1] = Color3.fromRGB(90, 160, 255), -- blue
	[2] = Color3.fromRGB(255, 150, 40), -- orange
	[3] = Color3.fromRGB(235, 90, 255), -- pink/purple, max
}

local function makeEmitter(): ParticleEmitter
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Rate = 0
	pe.Enabled = false
	pe.Lifetime = NumberRange.new(0.22, 0.5)
	pe.Speed = NumberRange.new(7, 18)
	pe.SpreadAngle = Vector2.new(28, 28)
	pe.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.55),
		NumberSequenceKeypoint.new(1, 0.05),
	})
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.1),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.LightEmission = 1
	pe.LightInfluence = 0
	pe.Acceleration = Vector3.new(0, 14, 0) -- flick upward like sparks off the road
	pe.Rotation = NumberRange.new(0, 360)
	return pe
end

function DriftSparks.attach(kartModel: Model, state: Types.KartState): Handle
	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		return { detach = function() end }
	end

	-- Two rear-corner emitters. Kart's visual rear is local +X (project
	-- convention); +Z is lateral, so ±Z puts one at each rear wheel.
	local emitters: { ParticleEmitter } = {}
	local atts: { Attachment } = {}
	for _, side in { -1, 1 } do
		local att = Instance.new("Attachment")
		att.Name = "DriftSparkAtt"
		att.Position = Vector3.new(1.8, -0.3, side * 1.1)
		att.Parent = body
		local pe = makeEmitter()
		pe.Parent = att
		table.insert(atts, att)
		table.insert(emitters, pe)
	end

	local active = false
	local curTier = -1
	local bound = true

	local conn = RunService.Heartbeat:Connect(function()
		if not bound or not kartModel.Parent then
			return
		end
		local sliding = state.drift and state.onGround and math.abs(state.velocity) > VELOCITY_THRESHOLD
		if sliding then
			local tier = math.clamp(state.driftTier or 0, 0, 3)
			if not active or tier ~= curTier then
				active = true
				curTier = tier
				local col = ColorSequence.new(TIER_COLORS[tier] or TIER_COLORS[0])
				for _, pe in emitters do
					pe.Color = col
					pe.Rate = 55 + tier * 45 -- denser sparks at higher charge
					pe.Enabled = true
				end
			end
		elseif active then
			active = false
			curTier = -1
			for _, pe in emitters do
				pe.Enabled = false
			end
		end
	end)

	local function detach()
		if not bound then
			return
		end
		bound = false
		conn:Disconnect()
		for _, att in atts do
			if att.Parent then
				att:Destroy()
			end
		end
	end
	return { detach = detach }
end

return DriftSparks
