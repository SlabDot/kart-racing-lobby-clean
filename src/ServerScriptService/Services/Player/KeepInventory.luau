-- On death, brainrot tools get cloned into a per-player DeathLockbox folder.
-- On respawn, the lockbox empties back into the new Backpack.

local Players = game:GetService("Players")

local KeepInventory = {}

local function isBrainrotTool(inst)
	return inst:IsA("Tool") and inst:GetAttribute("SourceFolder") ~= nil
end

local function stash(container, lockbox)
	if not container then return end
	for _, item in ipairs(container:GetChildren()) do
		if isBrainrotTool(item) then
			item:Clone().Parent = lockbox
		end
	end
end

local function wirePlayer(player)
	local lockbox = Instance.new("Folder")
	lockbox.Name = "DeathLockbox"
	lockbox.Parent = player

	player.CharacterAdded:Connect(function(character)
		local backpack = player:WaitForChild("Backpack")
		for _, tool in ipairs(lockbox:GetChildren()) do
			tool.Parent = backpack
		end

		local humanoid = character:WaitForChild("Humanoid")
		humanoid.Died:Connect(function()
			stash(player:FindFirstChild("Backpack"), lockbox)
			stash(character, lockbox)
		end)
	end)
end

function KeepInventory.Start()
	Players.PlayerAdded:Connect(wirePlayer)
	for _, p in ipairs(Players:GetPlayers()) do task.spawn(wirePlayer, p) end
end

return KeepInventory
