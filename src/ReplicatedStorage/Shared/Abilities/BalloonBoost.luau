--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

return {
	Id = "BalloonBoost",
	Name = "Balloon Boost",
	Icon = "🎈",
	Description = "Attaches balloons to the kart, lifting it above the ground for a short float.",
	Cooldown = 10.0,
	Apply = function(state: Types.KartState)
		-- Lift first so the integrator's next surface raycast registers
		-- airborne -- same trick as Jump.luau (without it the grounded
		-- branch zeroes verticalVel before we ever leave the floor).
		state.position = state.position + Vector3.new(0, 5, 0)
		-- Bumped a bit higher than Jump so the float hangs for ~2 seconds
		-- under the integrator's gravity before settling back down.
		state.verticalVel = 22
		state.onGround = false
		state.justLeftGround = true
		local fwd = Vector3.new(-math.cos(state.yaw), 0, math.sin(state.yaw))
		state.airHorizontalVel = Vector3.new(fwd.X * state.velocity, 0, fwd.Z * state.velocity)
	end,
	OnActivated = function(ownerId: number, abilityId: string, kartModel: Model?)
		if not kartModel then return end
		local body = kartModel:FindFirstChild("Body")
		if not body or not body:IsA("BasePart") then return end

		local Debris = game:GetService("Debris")

		-- Three balloons clustered above and slightly behind the kart.
		-- Offsets are in local kart space (X=right, Y=up, Z=back).
		local layout = {
			{ color = Color3.fromRGB(220, 60, 60),  offset = Vector3.new(-0.9, 3.2, 1.2) },
			{ color = Color3.fromRGB(240, 215, 70), offset = Vector3.new( 0.0, 3.6, 1.0) },
			{ color = Color3.fromRGB(70, 130, 230), offset = Vector3.new( 0.9, 3.2, 1.2) },
		}

		for _, info in layout do
			local balloon = Instance.new("Part")
			balloon.Name = "BalloonBoostVisual"
			balloon.Shape = Enum.PartType.Ball
			balloon.Size = Vector3.new(1.6, 1.6, 1.6)
			balloon.Material = Enum.Material.SmoothPlastic
			balloon.Color = info.color
			balloon.CanCollide = false
			balloon.CanQuery = false
			balloon.CanTouch = false
			balloon.Massless = true
			balloon.Anchored = false
			balloon.CFrame = body.CFrame * CFrame.new(info.offset)

			local weld = Instance.new("WeldConstraint")
			weld.Part0 = body
			weld.Part1 = balloon
			weld.Parent = balloon

			balloon.Parent = body
			Debris:AddItem(balloon, 3)

			-- String: a skinny dark cylinder running from the kart body up to
			-- the balloon. Length is the offset magnitude minus a hair so it
			-- visually meets the balloon's underside.
			local stringLen = math.max(info.offset.Magnitude - 0.2, 0.5)
			local string = Instance.new("Part")
			string.Name = "BalloonBoostString"
			string.Shape = Enum.PartType.Cylinder
			string.Size = Vector3.new(stringLen, 0.08, 0.08)
			string.Material = Enum.Material.SmoothPlastic
			string.Color = Color3.fromRGB(30, 30, 30)
			string.CanCollide = false
			string.CanQuery = false
			string.CanTouch = false
			string.Massless = true
			string.Anchored = false
			-- Aim the cylinder from body origin to the balloon's local pos.
			local midLocal = info.offset * 0.5
			local dir = info.offset.Unit
			-- Cylinder's long axis is local X, so orient X toward `dir`.
			local up = math.abs(dir.Y) < 0.99 and Vector3.yAxis or Vector3.xAxis
			local right = dir
			local fwdAxis = right:Cross(up).Unit
			local upAxis = fwdAxis:Cross(right).Unit
			string.CFrame = body.CFrame * CFrame.fromMatrix(midLocal, right, upAxis, fwdAxis)

			local sweld = Instance.new("WeldConstraint")
			sweld.Part0 = body
			sweld.Part1 = string
			sweld.Parent = string

			string.Parent = body
			Debris:AddItem(string, 3)
		end
	end,
}
