--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local EMIT_DURATION = 6
local PARTICLE_TAIL = 5
local CLOUD_RADIUS = 10

local function findKart(ownerId: number): Model?
	local karts = workspace:FindFirstChild("Karts")
	if not karts then return nil end
	for _, k in karts:GetChildren() do
		if k:IsA("Model") and k:GetAttribute("OwnerUserId") == ownerId then
			return k
		end
	end
	return nil
end

return {
	Id = "SmokeScreen",
	Name = "Smoke Screen",
	Icon = "🌫️",
	Description = "Leaves a thick gray cloud behind your kart that blinds opponents driving through it.",
	Cooldown = 8.0,
	OnActivated = function(ownerId: number, abilityId: string, kartModel: Model?)
		local kart = kartModel or findKart(ownerId)
		if not kart then return end
		local body = kart:FindFirstChild("Body")
		if not body or not body:IsA("BasePart") then return end

		-- Kart's local +Z is the rear (LookVector = -Z forward).
		local anchorCFrame = body.CFrame * CFrame.new(0, 0.5, 8)

		local cloud = Instance.new("Part")
		cloud.Name = "SmokeScreenCloud"
		cloud.Size = Vector3.new(16, 16, 16)
		cloud.Anchored = true
		cloud.CanCollide = false
		cloud.CanQuery = false
		cloud.CanTouch = false
		cloud.Transparency = 1
		cloud.CFrame = anchorCFrame
		cloud.Parent = workspace

		local emitter = Instance.new("ParticleEmitter")
		emitter.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(180, 180, 180)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(100, 100, 100)),
		})
		emitter.Size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 4),
			NumberSequenceKeypoint.new(1, 12),
		})
		emitter.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.1),
			NumberSequenceKeypoint.new(1, 1),
		})
		emitter.Lifetime = NumberRange.new(3, 5)
		emitter.Rate = 80
		emitter.Speed = NumberRange.new(4, 8)
		emitter.SpreadAngle = Vector2.new(180, 180)
		emitter.Drag = 1
		emitter.Rotation = NumberRange.new(0, 360)
		emitter.RotSpeed = NumberRange.new(-30, 30)
		emitter.LightEmission = 0.05
		emitter.Parent = cloud

		task.delay(EMIT_DURATION, function()
			if emitter.Parent then emitter.Enabled = false end
		end)
		Debris:AddItem(cloud, EMIT_DURATION + PARTICLE_TAIL)

		-- Overlay logic only runs for the local client driving into the cloud,
		-- and not for the activator (you don't blind yourself).
		local lp = Players.LocalPlayer
		if not lp or lp.UserId == ownerId then return end

		local localKart = findKart(lp.UserId)
		if not localKart then return end
		local localBody = localKart:FindFirstChild("Body")
		if not localBody or not localBody:IsA("BasePart") then return end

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
				frame.BackgroundColor3 = Color3.fromRGB(140, 140, 140)
				frame.BackgroundTransparency = 0.4
				frame.BorderSizePixel = 0
				frame.Parent = gui

				TweenService:Create(frame, TweenInfo.new(1.5, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
					BackgroundTransparency = 1,
				}):Play()
				Debris:AddItem(gui, 1.6)
			end
		end)

		-- Safety: drop the watcher when the cloud goes away even if no entry.
		task.delay(EMIT_DURATION + PARTICLE_TAIL + 0.1, function()
			if conn then conn:Disconnect() end
		end)
	end,
}
