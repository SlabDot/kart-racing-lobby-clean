--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))

local DURATION = 5.0
local FIELD_RADIUS = 20
local PULL_OUTER = 25   -- max pull range
local PULL_INNER = 8    -- below this, don't pull (avoid stacking on top)
local STEP_NUDGE = 0.4  -- per-Heartbeat pull magnitude

return {
	Id = "Magnetizer",
	Name = "Magnetizer",
	Icon = "🧲",
	Description = "Magnetic field drags nearby opponents toward your kart.",
	Cooldown = 16.0,
	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = Karts.findByOwner(ownerId)
		local body = Karts.getBody(activator)
		if not body then return end

		local scope = Scope.new()

		-- Translucent field sphere welded to the activator's Body so it
		-- follows the kart automatically.
		local field = Instance.new("Part")
		field.Name = "MagnetField"
		field.Shape = Enum.PartType.Ball
		field.Material = Enum.Material.ForceField
		field.Color = Color3.fromRGB(120, 200, 255)
		field.Transparency = 0.7
		field.Anchored = false
		field.CanCollide = false
		field.CanQuery = false
		field.CanTouch = false
		field.Massless = true
		field.Size = Vector3.new(FIELD_RADIUS, FIELD_RADIUS, FIELD_RADIUS)
		field.CFrame = body.CFrame
		field.Parent = workspace
		scope:Add(field)

		local weld = Instance.new("WeldConstraint")
		weld.Part0 = field
		weld.Part1 = body
		weld.Parent = field
		scope:Add(weld)

		scope:Connect(RunService.Heartbeat, function()
			-- Activator's kart can disappear mid-effect (death, respawn,
			-- player leave). Abort cleanly instead of erroring every frame.
			if not body.Parent then
				scope:Clean()
				return
			end
			local activatorPos = body.Position
			for _, opp in Karts.opponents(ownerId) do
				local flat = activatorPos - opp.body.Position
				flat = Vector3.new(flat.X, 0, flat.Z)
				local dist = flat.Magnitude
				if dist > PULL_OUTER or dist < PULL_INNER then continue end
				local dir = flat.Unit
				TweenService:Create(
					opp.body,
					TweenInfo.new(0.08, Enum.EasingStyle.Linear),
					{ CFrame = opp.body.CFrame + dir * STEP_NUDGE }
				):Play()

				-- Crackle spark on the affected kart. Cheap, Debris-owned,
				-- so no per-spark connection to disconnect.
				local spark = Instance.new("Part")
				spark.Shape = Enum.PartType.Ball
				spark.Material = Enum.Material.Neon
				spark.Color = Color3.fromRGB(120, 230, 255)
				spark.Size = Vector3.new(1, 1, 1)
				spark.Anchored = true
				spark.CanCollide = false
				spark.CanQuery = false
				spark.CanTouch = false
				spark.Massless = true
				spark.CFrame = opp.body.CFrame * CFrame.new(
					math.random(-15, 15) / 10,
					math.random(-5, 15) / 10,
					math.random(-15, 15) / 10
				)
				spark.Parent = workspace
				Debris:AddItem(spark, 0.1)
			end
		end)

		-- Tear-down at end of duration: cancel Heartbeat (scope owns it),
		-- fade then destroy field. Wrapped so a kart death mid-fade still
		-- ends cleanly via scope.
		task.delay(DURATION, function()
			if field.Parent then
				local fade = TweenService:Create(
					field,
					TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
					{ Transparency = 1 }
				)
				fade:Play()
				task.delay(0.3, function() scope:Clean() end)
			else
				scope:Clean()
			end
		end)
	end,
}
