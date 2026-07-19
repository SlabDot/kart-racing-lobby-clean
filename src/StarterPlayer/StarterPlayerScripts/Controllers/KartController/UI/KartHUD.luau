--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartHUD
--[[@description:
	Drives the authored speedometer at StarterGui.KartHUD (Frame > Speed, Unit) from
	the live kart `state.velocity`. Own-kart, cosmetic, no replication.

	Only visible during the RACING phase — the kart spawns (and this attaches) back in
	Loading/Countdown where it would just read "0", so we gate gui.Enabled on the round
	phase (RoundPhase remote) and request a sync so a mid-race respawn shows it at once.
	A missing GUI makes attach a silent no-op.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local HudScale = Import("HudScale")

local KartHUD = {}

export type Handle = { detach: () -> () }

local UNIT_TEXT = "km/h" -- 1 stud ≈ 1 metre, so studs/s reads cleanly as km/h here

function KartHUD.attach(state: any, _stats: any): Handle
	local lp = Players.LocalPlayer
	local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
	local gui = pg and pg:FindFirstChild("KartHUD", true) :: Frame?
	local frame = gui and gui:FindFirstChild("Frame") :: Frame?
	local speedLabel = frame and frame:FindFirstChild("Speed") :: TextLabel?
	if not (gui and speedLabel) then
		return { detach = function() end }
	end
	local unitLabel = frame and frame:FindFirstChild("Unit") :: TextLabel?
	if unitLabel then
		unitLabel.Text = UNIT_TEXT
	end
	if frame then
		HudScale.attach(frame, { group = "hud" }) -- speedometer scales with the gameplay HUD group
	end

	local bound = true
	-- Hidden until the race actually starts; the RoundPhase listener flips it on at
	-- Racing and back off for every other phase.
	gui.Visible = false
	local function applyPhase(phase: any)
		if bound and gui.Parent then
			gui.Visible = (phase == Enums.Phase.Racing)
		end
	end
	local phaseConn = Network.OnClientEvent("RoundPhase"):Connect(function(payload)
		if type(payload) == "table" then applyPhase(payload.phase) end
	end)
	-- Mid-race respawn: ask the server to replay the current phase so we don't wait
	-- for the next transition to reveal the speedo.
	pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)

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
		phaseConn:Disconnect()
		if gui.Parent then
			gui.Visible = false
		end
	end

	return { detach = detach }
end

return KartHUD
