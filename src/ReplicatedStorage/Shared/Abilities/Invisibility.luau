--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

return {
	Id = "Invisibility",
	Name = "Invisibility",
	Icon = "👻",
	Description = "Fades your kart so opponents can barely see you. You stay visible to yourself.",
	Cooldown = 14.0,
	-- No Apply: invisibility is a pure render effect, no physics change.
	OnActivated = function(ownerId: number, abilityId: string, kartModel: Model?)
		if not kartModel then return end

		local Players = game:GetService("Players")
		local localPlayer = Players.LocalPlayer
		local isSelf = localPlayer ~= nil and ownerId == localPlayer.UserId
		-- The activator sees a softer fade so they can still steer
		-- confidently; spectators see them as a ghost.
		local target = isSelf and 0.5 or 0.85
		local DURATION = 5

		local originals: { [BasePart]: number } = {}
		for _, desc in kartModel:GetDescendants() do
			if desc:IsA("BasePart") then
				originals[desc] = desc.Transparency
				-- Don't make already-invisible parts more solid.
				if desc.Transparency < target then
					desc.Transparency = target
				end
			end
		end

		task.delay(DURATION, function()
			for part, t in originals do
				if part.Parent then
					part.Transparency = t
				end
			end
		end)
	end,
}
