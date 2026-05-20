-- While the local player is seated in a drill vehicle, hide the cash HUD and
-- the modal-opener buttons (Settings, Rebirth, Shop, Daily Rewards) so the
-- driving view is uncluttered. Restores them to their previous Enabled state
-- when the player gets out (or dies, or respawns).

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Platform = require(ReplicatedStorage.Shared.Util.Platform)

local DrillHudHide = {}

local HIDE_GUIS = {
	"CashHUD",
	"SettingsGui",
	"RebirthGui",
	"RobuxShopGui",
	"UpgradeShopGui",
	"3DShopGui",
	"DailyRewardsGui",
}

local previousEnabled = {}
local hidden = false

local function isDrillSeat(seat)
	if not seat or not seat:IsA("VehicleSeat") then return false end
	local model = seat:FindFirstAncestorWhichIsA("Model")
	return model ~= nil and string.find(model.Name, "DrillVehicle") ~= nil
end

local function setHidden(playerGui, shouldHide)
	if shouldHide == hidden then return end
	hidden = shouldHide
	for _, name in ipairs(HIDE_GUIS) do
		local sg = playerGui:FindFirstChild(name)
		if sg then
			if shouldHide then
				previousEnabled[name] = sg.Enabled
				sg.Enabled = false
			else
				-- Restore previous state, defaulting to true (most GUIs start enabled).
				if previousEnabled[name] ~= nil then
					sg.Enabled = previousEnabled[name]
					previousEnabled[name] = nil
				else
					sg.Enabled = true
				end
			end
		end
	end
end

function DrillHudHide.Init() end

function DrillHudHide.Start()
	-- The HUD hide is a screen-real-estate concession for cramped phone
	-- screens. PC, console, and hybrid-touch laptops have plenty of room and
	-- want their HUD + shop buttons available while drilling.
	if not Platform.IsMobile() then return end

	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui")

	RunService.Heartbeat:Connect(function()
		local char = player.Character
		local humanoid = char and char:FindFirstChildOfClass("Humanoid")
		local seatPart = humanoid and humanoid.SeatPart
		setHidden(playerGui, isDrillSeat(seatPart))
	end)
end

return DrillHudHide
