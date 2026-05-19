local Players = game:GetService("Players")
local humanoid = script.Parent:WaitForChild("Humanoid")
local head     = script.Parent:WaitForChild("Head")

-- Preserve any GUI/accessories on the Head that ApplyDescription might destroy
local savedHeadChildren = {}
for _, child in ipairs(head:GetChildren()) do
	savedHeadChildren[child.Name] = child
end

local success, err = pcall(function()
	local userId = Players:GetUserIdFromNameAsync("RIP_HEROBRINE")
	local description = Players:GetHumanoidDescriptionFromUserId(userId)
	humanoid:ApplyDescription(description)
end)
if not success then
	warn("SellMan: failed to load avatar — " .. tostring(err))
end

-- Restore any Head children that were removed
for name, child in pairs(savedHeadChildren) do
	if not head:FindFirstChild(name) then
		child.Parent = head
	end
end
