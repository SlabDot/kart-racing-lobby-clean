local Workspace    = game:GetService("Workspace")
local TweenService = game:GetService("TweenService")

local ClientEffects = {}

-- Fire a neon sphere from `src` (Vector3) to `dst` (Vector3) with a burst on impact.
-- color: Color3, startSize: number (stud radius), speed: number (travel seconds)
function ClientEffects.SpawnProjectile(src, dst, color, startSize, speed)
	local ball = Instance.new("Part")
	ball.Name        = "CombatProjectile"
	ball.Anchored    = true
	ball.CanCollide  = false
	ball.CanQuery    = false
	ball.Shape       = Enum.PartType.Ball
	ball.Size        = Vector3.new(startSize, startSize, startSize)
	ball.Color       = color
	ball.Material    = Enum.Material.Neon
	ball.CastShadow  = false
	ball.CFrame      = CFrame.new(src)
	ball.Parent      = Workspace
	local light      = Instance.new("PointLight", ball)
	light.Brightness = 4; light.Range = 14; light.Color = color

	local travel = TweenService:Create(ball,
		TweenInfo.new(speed, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
		{ CFrame = CFrame.new(dst), Size = Vector3.new(startSize*.4, startSize*.4, startSize*.4) })
	travel:Play()
	travel.Completed:Connect(function()
		TweenService:Create(ball,
			TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ Size = Vector3.new(startSize*2.5, startSize*2.5, startSize*2.5) }):Play()
		task.delay(0.1, function()
			TweenService:Create(ball,
				TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{ Transparency = 1 }):Play()
		end)
		task.delay(0.45, function() if ball.Parent then ball:Destroy() end end)
	end)
end

-- Expanding green ring burst at a world position (used for win celebrations).
function ClientEffects.PlayWinBurst(pos)
	local ring = Instance.new("Part")
	ring.Name = "WinBurst"; ring.Anchored = true
	ring.CanCollide = false; ring.CanQuery = false
	ring.Shape = Enum.PartType.Ball; ring.Size = Vector3.new(1,1,1)
	ring.Color = Color3.fromRGB(80,230,130); ring.Material = Enum.Material.Neon
	ring.CastShadow = false; ring.CFrame = CFrame.new(pos); ring.Parent = Workspace
	TweenService:Create(ring,
		TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = Vector3.new(10,10,10), Transparency = 1 }):Play()
	task.delay(0.5, function() if ring.Parent then ring:Destroy() end end)
end

return ClientEffects
