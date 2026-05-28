--!strict
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))

local EMIT_DURATION = 7
local PARTICLE_TAIL = 9
-- Why: previous cloud was a single 12-stud bubble — easy to drive
-- around. The new cloud spans the road width via several anchor points
-- spread along the activator's right axis, so opponents have to
-- physically push through it instead of nudging around it.
local CLOUD_RADIUS = 26
local SPREAD_WIDTH = 28
local SPREAD_ANCHORS = 5

-- Builds one procedural smoke emitter. We layer several of these with
-- slightly different size/lifetime curves so the cloud reads as a
-- thick, churning volume instead of a uniform fog.
local function buildEmitter(layer: number): ParticleEmitter
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
	-- Slight color variation per layer: darker core, lighter halo.
	local shade = if layer == 1 then 90 elseif layer == 2 then 150 else 200
	pe.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(shade + 20, shade + 20, shade + 20)),
		ColorSequenceKeypoint.new(0.6, Color3.fromRGB(shade, shade, shade)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(math.max(shade - 40, 50), math.max(shade - 40, 50), math.max(shade - 40, 50))),
	})
	pe.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 12 + layer * 3),
		NumberSequenceKeypoint.new(0.5, 24 + layer * 5),
		NumberSequenceKeypoint.new(1, 32 + layer * 6),
	})
	-- Realistic dissipation: nearly opaque at birth, fades smoothly out.
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.4),
		NumberSequenceKeypoint.new(0.15, 0.15),
		NumberSequenceKeypoint.new(0.7, 0.55),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(5 + layer, 9 + layer)
	pe.Rate = if layer == 1 then 120 elseif layer == 2 then 90 else 60
	pe.Speed = NumberRange.new(3, 9)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.Drag = 1.5
	pe.Acceleration = Vector3.new(0, 1.2, 0)  -- gentle upward billow
	pe.Rotation = NumberRange.new(0, 360)
	pe.RotSpeed = NumberRange.new(-25, 25)
	pe.LightEmission = 0.02
	pe.LightInfluence = 1
	return pe
end

return {
	Id = "SmokeScreen",
	Name = "Smoke Screen",
	Icon = "🌫️",
	Description = "Leaves a thick gray cloud behind your kart that blinds opponents driving through it.",
	Cooldown = 8.0,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)
		if not body then return end

		-- Centerline behind the kart. Kart's local +Z is the rear.
		local centerCFrame = body.CFrame * CFrame.new(0, 0.5, 10)
		local rightVec = body.CFrame.RightVector

		-- Hidden anchor box used as the centroid for trigger checks and
		-- as parent for the asset rig. Sized to the full spread so
		-- workspace explorer can see what's happening.
		local cloud = Instance.new("Part")
		cloud.Name = "SmokeScreenCloud"
		cloud.Size = Vector3.new(SPREAD_WIDTH + 12, 24, 36)
		cloud.Anchored = true
		cloud.CanCollide = false
		cloud.CanQuery = false
		cloud.CanTouch = false
		cloud.Transparency = 1
		cloud.CFrame = centerCFrame
		cloud.Parent = workspace

		-- Asset emitter rig if authored; we still attach procedural
		-- layers on top so the cloud has volume even when the artist's
		-- emitter is a single PE.
		local emitters: { ParticleEmitter } = {}
		local assetClone = Assets.get("SmokeScreen", "VFX/SmokeCloud")
		if assetClone then
			if assetClone:IsA("ParticleEmitter") then
				assetClone.Parent = cloud
				table.insert(emitters, assetClone)
			elseif assetClone:IsA("BasePart") then
				for _, d in assetClone:GetDescendants() do
					if d:IsA("ParticleEmitter") then
						d.Parent = cloud
						table.insert(emitters, d)
					end
				end
				assetClone:Destroy()
			elseif assetClone:IsA("Model") then
				for _, d in assetClone:GetDescendants() do
					if d:IsA("ParticleEmitter") then
						d.Parent = cloud
						table.insert(emitters, d)
					end
				end
				assetClone:Destroy()
			else
				assetClone:Destroy()
			end
		end

		-- Spread several emitter anchors along the kart's right axis so
		-- the cloud forms a wall across the road instead of one bubble.
		-- Each anchor gets all 3 procedural layers for thickness.
		local halfSpread = (SPREAD_ANCHORS - 1) / 2
		for i = 1, SPREAD_ANCHORS do
			local offset = (i - 1 - halfSpread) * (SPREAD_WIDTH / math.max(SPREAD_ANCHORS - 1, 1))
			for layer = 1, 3 do
				local att = Instance.new("Attachment")
				att.Position = Vector3.new(
					offset + (layer - 2) * 1.5,
					(layer - 2) * 1.2,
					(layer - 2) * 2
				)
				att.WorldPosition = centerCFrame.Position + rightVec * offset + Vector3.new(0, (layer - 2) * 1.2, 0)
				att.Parent = cloud
				local pe = buildEmitter(layer)
				pe.Parent = att
				table.insert(emitters, pe)
			end
		end

		-- Optional looped hiss while the cloud is emitting.
		Assets.playSound("SmokeScreen", "Hiss", cloud, 0.5)

		task.delay(EMIT_DURATION, function()
			for _, pe in emitters do
				if pe.Parent then pe.Enabled = false end
			end
		end)
		Debris:AddItem(cloud, EMIT_DURATION + PARTICLE_TAIL)

		-- Overlay logic only runs for the local client driving into the cloud,
		-- and not for the activator (you don't blind yourself).
		local lp = Players.LocalPlayer
		if not lp or lp.UserId == ownerId then return end

		local localKart = Karts.findByOwner(lp.UserId)
		local localBody = Karts.getBody(localKart)
		if not localBody then return end

		local triggered = false
		local conn: RBXScriptConnection? = nil
		conn = RunService.Heartbeat:Connect(function()
			if triggered or not cloud.Parent or not localBody.Parent then
				if conn then conn:Disconnect() end
				return
			end
			if (localBody.Position - cloud.Position).Magnitude <= CLOUD_RADIUS then
				triggered = true
				if conn then conn:Disconnect() end

				local pg = lp:FindFirstChildOfClass("PlayerGui")
				if not pg then return end

				local gui = Instance.new("ScreenGui")
				gui.Name = "SmokeScreenOverlay"
				gui.IgnoreGuiInset = true
				gui.ResetOnSpawn = false
				gui.DisplayOrder = 50
				gui.Parent = pg

				local frame = Instance.new("Frame")
				frame.Size = UDim2.new(1, 0, 1, 0)
				frame.BackgroundColor3 = Color3.fromRGB(110, 110, 115)
				frame.BackgroundTransparency = 0.1
				frame.BorderSizePixel = 0
				frame.Parent = gui

				TweenService:Create(frame, TweenInfo.new(2.5, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
					BackgroundTransparency = 1,
				}):Play()
				Debris:AddItem(gui, 2.6)
			end
		end)

		-- Safety: drop the watcher when the cloud goes away even if no entry.
		task.delay(EMIT_DURATION + PARTICLE_TAIL + 0.1, function()
			if conn then conn:Disconnect() end
		end)
	end,
}
