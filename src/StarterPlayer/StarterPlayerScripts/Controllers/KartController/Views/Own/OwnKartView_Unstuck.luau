--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: OwnKartView_Unstuck
--[[ Notification helper for the server's unstuck/respawn result. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")

local Log = require(ReplicatedStorage.Scripts.Log)

local OwnKartView_Unstuck = {}

function OwnKartView_Unstuck.showUnstuckResult(result)
	local success = result.Success == true
	local reason = tostring(result.Reason or "Failed")
	local text = reason
	if reason == "Cooldown" then
		text = string.format("Cooldown %.1fs", tonumber(result.CooldownRemaining) or 0)
	end
	local ok = pcall(function()
		StarterGui:SetCore("SendNotification", {
			Title = if success then "Kart unstuck" else "Unstuck failed",
			Text = text,
			Duration = 2,
		})
	end)
	if not ok then
		if success then Log.print("[Kart] Unstuck succeeded") else warn("[Kart] Unstuck failed: " .. text) end
	end
end

return OwnKartView_Unstuck
