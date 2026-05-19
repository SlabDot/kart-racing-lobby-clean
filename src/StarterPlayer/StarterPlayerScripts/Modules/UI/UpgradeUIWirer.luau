-- Wires the stand upgrade SurfaceGui buttons to fire UpgradeStand on the server.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local UpgradeUIWirer = {}

local upgradeEvent

local function connectStand(stand)
	if not stand:IsA("Model") then return end

	local upgradePart = stand:WaitForChild("Upgrade", 5)
	if not upgradePart then return end

	local sg = upgradePart:WaitForChild("SurfaceGui", 5)
	if not sg then return end

	local button = sg:FindFirstChildWhichIsA("TextButton", true) or sg:FindFirstChildWhichIsA("ImageButton", true)
	if not button or button:GetAttribute("IsWired") then return end
	button:SetAttribute("IsWired", true)

	button.MouseButton1Click:Connect(function()
		if upgradeEvent then upgradeEvent:FireServer(stand) end
	end)
end

function UpgradeUIWirer.Init()
	upgradeEvent = Remotes.UpgradeStand
end

function UpgradeUIWirer.Start()
	for _, item in ipairs(workspace:GetDescendants()) do
		if item:IsA("Model") and item.Name:match("Stand%d+") then
			task.spawn(connectStand, item)
		end
	end
	workspace.DescendantAdded:Connect(function(item)
		if item:IsA("Model") and item.Name:match("Stand%d+") then
			task.spawn(connectStand, item)
		end
	end)
end

return UpgradeUIWirer
