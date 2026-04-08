local module = {}

-- Services
local Players = game:GetService("Players")

-- Button Animations
local ButtonAnimations = require(game.ReplicatedStorage.Framework.UI.ButtonAnimations)

local LocalPlayer = Players.LocalPlayer

local function BindButton(button)
	if not button:IsA("GuiButton") then return end
	ButtonAnimations.OnClick_Shrink(button)
end

function module.Initialize()
	local playerGui = LocalPlayer:WaitForChild("PlayerGui")

	for _, descendant in ipairs(playerGui:GetDescendants()) do
		BindButton(descendant)
	end

	playerGui.DescendantAdded:Connect(function(descendant)
		BindButton(descendant)
	end)
end

return module
