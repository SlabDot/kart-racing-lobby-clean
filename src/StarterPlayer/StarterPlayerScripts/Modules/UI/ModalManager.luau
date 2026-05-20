-- Enforces "only one modal popup visible at a time" without touching the
-- existing shop LocalScripts. Watches each modal's main frame's Visible
-- property: when one flips to true, all others flip to false.
--
-- Uses ChildAdded watching so dynamically-built modals (e.g. DailyRewards'
-- DailyMainFrame, which is constructed in DailyReward.Start and may be
-- destroyed+rebuilt) re-hook automatically every time the frame appears.

local Players = game:GetService("Players")

local ModalManager = {}

local MODALS = {
	{ gui = "3DShopGui",       frame = "MainContainer" },
	{ gui = "RobuxShopGui",    frame = "MainRobuxShopFrame" },
	{ gui = "UpgradeShopGui",  frame = "MainShopFrame" },
	{ gui = "RebirthGui",      frame = "Rebirth Menu" },
	{ gui = "SettingsGui",     frame = "SettingsMenu" },
	{ gui = "DailyRewardsGui", frame = "DailyMainFrame" },
}

local tracked = {}
local busy = false

local function closeOthers(opener)
	if busy then return end
	busy = true
	for frame in pairs(tracked) do
		if frame ~= opener and frame.Parent and frame.Visible then
			frame.Visible = false
		end
	end
	busy = false
end

local function hookFrame(frame)
	if tracked[frame] then return end
	tracked[frame] = true

	frame:GetPropertyChangedSignal("Visible"):Connect(function()
		if frame.Visible then closeOthers(frame) end
	end)

	frame.AncestryChanged:Connect(function(_, parent)
		if not parent then tracked[frame] = nil end
	end)

end

local function watchScreenGui(sg, frameName)
	-- Hook now if the frame exists; also listen for future creations (rebuilds).
	local existing = sg:FindFirstChild(frameName)
	if existing then hookFrame(existing) end
	sg.ChildAdded:Connect(function(child)
		if child.Name == frameName and child:IsA("GuiObject") then
			hookFrame(child)
		end
	end)
end

function ModalManager.Init() end

function ModalManager.Start()
	local player = Players.LocalPlayer
	local gui = player:WaitForChild("PlayerGui")

	for _, m in ipairs(MODALS) do
		task.spawn(function()
			local sg = gui:WaitForChild(m.gui, 30)
			if not sg then
				warn("[ModalManager] never found ScreenGui '" .. m.gui .. "'")
				return
			end
			watchScreenGui(sg, m.frame)
		end)
	end
end

return ModalManager
