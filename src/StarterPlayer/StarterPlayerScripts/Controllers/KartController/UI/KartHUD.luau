--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartHUD
--[[@description:
	Drives the authored speedometer at StarterGui.KartHUD (Frame > Speed, Unit) from
	the live kart `state.velocity`. Own-kart, cosmetic, no replication. Shown on attach
	/ hidden on detach; a missing GUI makes attach a silent no-op.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local KartHUD = {}

export type Handle = { detach: () -> () }

local UNIT_TEXT = "km/h" -- 1 stud ≈ 1 metre, so studs/s reads cleanly as km/h here

function KartHUD.attach(state: any, _stats: any): Handle
	local lp = Players.LocalPlayer
	local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
	local gui = pg and pg:FindFirstChild("KartHUD") :: ScreenGui?
	local frame = gui and gui:FindFirstChild("Frame") :: Frame?
	local speedLabel = frame and frame:FindFirstChild("Speed") :: TextLabel?
	if not (gui and speedLabel) then
		return { detach = function() end }
	end
	local unitLabel = frame and frame:FindFirstChild("Unit") :: TextLabel?
	if unitLabel then
		unitLabel.Text = UNIT_TEXT
	end

	gui.Enabled = true

	local bound = true
	local conn = RunService.RenderStepped:Connect(function()
		if not bound then
			return
		end
		local speed = math.abs(state.velocity or 0)
		speedLabel.Text = tostring(math.floor(speed + 0.5))
	end)

	local function detach()
		if not bound then
			return
		end
		bound = false
		conn:Disconnect()
		if gui.Parent then
			gui.Enabled = false
		end
	end

	return { detach = detach }
end

return KartHUD
