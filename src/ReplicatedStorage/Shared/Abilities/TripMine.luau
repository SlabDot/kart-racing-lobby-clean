--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

local DROP_BEHIND = 8
local MINE_LIFETIME = 20
local ARM_DELAY = 0.5
local TRIGGER_RADIUS = 4
local EXPLOSION_PEAK = 12

local function spinOutKart(kart: Model)
	local body = Karts.getBody(kart)
	if not body then return end
	local origCFrame = body.CFrame
	local origColor = body.Color
	body.Color = Color3.fromRGB(255, 100, 60)

	-- Spin in segments — a single CFrame tween picks shortest-arc and
	-- can't cover a full 360° cleanly.
	task.spawn(function()
		local steps = 6
		local stepTime = 0.6 / steps
		for i = 1, steps do
			if not body.Parent then return end
			local lift = if i <= 3 then (i / 3) * 4 else ((6 - i) / 3) * 4
			local angle = math.rad(360 * (i / steps))
			local target = origCFrame * CFrame.new(0, lift, 0) * CFrame.Angles(0, angle, 0)
			TweenService:Create(body, TweenInfo.new(stepTime, Enum.EasingStyle.Linear), {
				CFrame = target,
			}):Play()
			task.wait(stepTime)
		end
		if body.Parent then
			TweenService:Create(body, TweenInfo.new(0.15), {
				CFrame = origCFrame,
				Color = origColor,
			}):Play()
		end
	end)
end

return {
	Id = "TripMine",
	Name = "Trip Mine",
	Icon = "⚠️",
	Description = "Drop a proximity mine. Explodes when an opponent drives over it.",
	Cooldown = 6.0,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		local body = Karts.getBody(kart)
		if not body then return end

		local scope = Scope.new()

		local behind = body.CFrame.LookVector * -DROP_BEHIND
		local spawnPos = body.Position + behind - Vector3.new(0, 1, 0)

		local mine = Instance.new("Part")
		mine.Name = "TripMine"
		mine.Shape = Enum.PartType.Cylinder
		mine.Size = Vector3.new(0.4, 3, 3)
		-- Cylinder long axis is X; rotate so it lies flat on the ground.
		mine.CFrame = CFrame.new(spawnPos) * CFrame.Angles(0, 0, math.rad(90))
		mine.Anchored = true
		mine.CanCollide = false
		mine.CanQuery = true
		mine.Material = Enum.Material.Metal
		mine.Color = Color3.fromRGB(40, 40, 45)
		mine.Parent = workspace
		scope:Add(mine)

		local led = Instance.new("Part")
		led.Name = "LED"
		led.Shape = Enum.PartType.Ball
		led.Size = Vector3.new(0.5, 0.5, 0.5)
		led.Anchored = true
		led.CanCollide = false
		led.CanQuery = false
		led.Material = Enum.Material.Neon
		led.Color = Color3.fromRGB(255, 30, 30)
		led.CFrame = CFrame.new(spawnPos + Vector3.new(0, 0.3, 0))
		led.Parent = mine
		-- led is a child of mine; mine:Destroy() handles it via parent
		-- destruction, no separate scope entry needed.

		local armed = false
		task.delay(ARM_DELAY, function() armed = true end)

		-- LED blink loop. Use scope's :Add(function) so it gets a
		-- self-shutdown signal (just sets a local flag) when scope cleans.
		local blinkAlive = true
		scope:Add(function() blinkAlive = false end)
		task.spawn(function()
			while blinkAlive and mine.Parent do
				led.Transparency = if led.Transparency > 0.5 then 0 else 1
				task.wait(0.4)
			end
		end)

		-- Auto-despawn lifetime. Falls through scope so the Heartbeat
		-- connection is disconnected too.
		scope:CleanAfter(MINE_LIFETIME)

		scope:Connect(RunService.Heartbeat, function()
			if not armed or not mine.Parent then return end
			local minePos = mine.Position
			for _, opp in Karts.opponents(ownerId) do
				if (opp.body.Position - minePos).Magnitude > TRIGGER_RADIUS then continue end
				-- Detonate. Spawn the boom + sound, spin the kart, then
				-- tear down the mine and its Heartbeat in one scope clean.
				local boom = VFX.burstSphere(
					minePos,
					Color3.fromRGB(255, 200, 60),
					1, EXPLOSION_PEAK, 0.25
				)
				boom.Color = Color3.fromRGB(255, 80, 30)
				VFX.playSound(boom, "rbxassetid://138081500", 1)
				spinOutKart(opp.kart)
				scope:Clean()
				return
			end
		end)
	end,
}
