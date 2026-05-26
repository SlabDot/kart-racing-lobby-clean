--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))

local SUCTION_DURATION = 4.0
local COLLAPSE_DURATION = 0.5
local SUCTION_RADIUS = 30
local SUCTION_INNER = 5      -- below this, don't pull (avoid karts merging into the hole)
local LAUNCH_RADIUS = 18

return {
	Id = "BlackHole",
	Name = "Black Hole",
	Icon = "🕳️",
	Description = "Drops a singularity behind you that sucks in racers, then flings them.",
	Cooldown = 18.0,
	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = Karts.findByOwner(ownerId)
		local body = Karts.getBody(activator)
		if not body then return end

		local scope = Scope.new()

		-- "Behind" = opposite of LookVector. Drop the hole 12 studs back,
		-- 2 studs up so it sits at kart-eye-level.
		local backVec = -body.CFrame.LookVector
		local holePos = body.Position + backVec * 12 + Vector3.new(0, 2, 0)

		local inner = Instance.new("Part")
		inner.Name = "BlackHoleCore"
		inner.Shape = Enum.PartType.Ball
		inner.Material = Enum.Material.Neon
		inner.Color = Color3.fromRGB(40, 20, 80)
		inner.Anchored = true
		inner.CanCollide = false
		inner.CanQuery = false
		inner.CanTouch = false
		inner.Massless = true
		inner.Size = Vector3.new(8, 8, 8)
		inner.CFrame = CFrame.new(holePos)
		inner.Parent = workspace
		scope:Add(inner)

		local outer = Instance.new("Part")
		outer.Name = "BlackHoleHorizon"
		outer.Shape = Enum.PartType.Ball
		outer.Material = Enum.Material.ForceField
		outer.Color = Color3.fromRGB(150, 50, 200)
		outer.Transparency = 0.6
		outer.Anchored = true
		outer.CanCollide = false
		outer.CanQuery = false
		outer.CanTouch = false
		outer.Massless = true
		outer.Size = Vector3.new(10, 10, 10)
		outer.CFrame = CFrame.new(holePos)
		outer.Parent = workspace
		scope:Add(outer)

		local weld = Instance.new("WeldConstraint")
		weld.Part0 = inner
		weld.Part1 = outer
		weld.Parent = inner
		scope:Add(weld)

		local spinAngle = 0
		local elapsed = 0

		scope:Connect(RunService.Heartbeat, function(dt)
			elapsed += dt
			spinAngle += 3 * dt
			outer.CFrame = CFrame.new(holePos) * CFrame.Angles(0, spinAngle, 0)
			if elapsed >= SUCTION_DURATION then return end
			for _, opp in Karts.opponents(ownerId) do
				local toHole = holePos - opp.body.Position
				local dist = toHole.Magnitude
				if dist > SUCTION_RADIUS or dist < SUCTION_INNER then continue end
				local dir = toHole.Unit
				TweenService:Create(
					opp.body,
					TweenInfo.new(0.08, Enum.EasingStyle.Linear),
					{ CFrame = opp.body.CFrame + dir * 0.6 }
				):Play()
			end
		end)

		task.delay(SUCTION_DURATION, function()
			-- Launch phase. Cleanup happens after the collapse via scope.
			for _, opp in Karts.opponents(ownerId) do
				local away = opp.body.Position - holePos
				local dist = away.Magnitude
				if dist > LAUNCH_RADIUS then continue end
				local dir = if dist > 0.001 then away.Unit else Vector3.new(1, 0, 0)
				local target = opp.body.CFrame + dir * 25 + Vector3.new(0, 15, 0)
				TweenService:Create(
					opp.body,
					TweenInfo.new(COLLAPSE_DURATION, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
					{ CFrame = target }
				):Play()
			end

			-- Collapse visuals in parallel with the launch arc.
			TweenService:Create(
				inner,
				TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ Size = Vector3.new(0.1, 0.1, 0.1), Transparency = 1 }
			):Play()
			TweenService:Create(
				outer,
				TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ Size = Vector3.new(0.1, 0.1, 0.1), Transparency = 1 }
			):Play()

			-- Wait long enough for both the launch tween AND the collapse
			-- to finish before tearing down. Scope handles Heartbeat
			-- disconnect + instance destruction in one call.
			task.delay(COLLAPSE_DURATION, function()
				scope:Clean()
			end)
		end)
	end,
}
