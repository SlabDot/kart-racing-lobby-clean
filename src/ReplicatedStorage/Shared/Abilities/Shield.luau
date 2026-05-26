--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

return {
	Id = "Shield",
	Name = "Shield",
	Icon = "🛡️",
	Description = "Energy bubble that blocks damage, knockback, and collision force for a few seconds.",
	Cooldown = 12.0,
	-- No Apply: the contract for other abilities is the ShieldActive
	-- attribute on the kart Model -- they read it to decide whether to
	-- skip their effect on this target. Set in OnActivated below.
	OnActivated = function(ownerId: number, abilityId: string, kartModel: Model?)
		if not kartModel then return end
		local body = kartModel:FindFirstChild("Body")
		if not body or not body:IsA("BasePart") then return end

		local Debris = game:GetService("Debris")
		local TweenService = game:GetService("TweenService")
		local DURATION = 5

		kartModel:SetAttribute("ShieldActive", true)
		task.delay(DURATION, function()
			-- Guard against the model being destroyed mid-respawn.
			if kartModel.Parent then
				kartModel:SetAttribute("ShieldActive", false)
			end
		end)

		local FULL_SIZE = Vector3.new(10, 10, 10)
		local bubble = Instance.new("Part")
		bubble.Name = "ShieldBubble"
		bubble.Shape = Enum.PartType.Ball
		bubble.Size = Vector3.new(1, 1, 1)
		bubble.Material = Enum.Material.ForceField
		bubble.Color = Color3.fromRGB(100, 200, 255)
		bubble.Transparency = 0.5
		bubble.CanCollide = false
		bubble.CanQuery = false
		bubble.CanTouch = false
		bubble.Massless = true
		bubble.Anchored = false
		bubble.CFrame = body.CFrame

		local weld = Instance.new("WeldConstraint")
		weld.Part0 = body
		weld.Part1 = bubble
		weld.Parent = bubble

		bubble.Parent = body

		-- Quick pop-in: scale from a point up to full size for visual
		-- punch. Tweening Size on a welded part is fine; the weld holds
		-- the centerpoint, only the radius changes.
		local tween = TweenService:Create(
			bubble,
			TweenInfo.new(0.2, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
			{ Size = FULL_SIZE }
		)
		tween:Play()

		Debris:AddItem(bubble, DURATION)
	end,
}
