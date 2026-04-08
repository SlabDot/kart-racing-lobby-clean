local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer

-- Button Animations
local ButtonAnimations = require(game.ReplicatedStorage.Framework.UI.ButtonAnimations)

-- UI References
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local LeftHudGui = PlayerGui:WaitForChild("LeftHudGui")
local Frame = LeftHudGui:WaitForChild("Frame")
local IndexButton = Frame:WaitForChild("Index")

local IndexGui = PlayerGui:WaitForChild("IndexGui")
local IndexFrame = IndexGui:WaitForChild("Index")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	
	-- Close Button Animation
	ButtonAnimations.OnHover_Expand(IndexButton)
	ButtonAnimations.OnClick_Shrink(IndexButton)

	IndexButton.Activated:Connect(function()
		IndexFrame.Visible = not IndexFrame.Visible
	end)
end
--------------------------------------------------------------------------------------------------------------

return module
