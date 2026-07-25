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
local UIAnim = Import("UIAnim")

local KartHUD = {}

export type Handle = { detach: () -> () }

local UNIT_TEXT = "km/h" -- 1 stud ≈ 1 metre, so studs/s reads cleanly as km/h here

-- The readout was a bare number: same colour parked as at top speed, and it blinked on at Racing.
-- Colour now carries how fast you are actually going, which is readable in peripheral vision while
-- you are watching the track rather than the HUD.
local CALM = Color3.fromRGB(235, 240, 255)
local FAST = Color3.fromRGB(255, 214, 110)
local REDLINE = Color3.fromRGB(255, 110, 96)
local FALLBACK_TOP = 138 -- Default kart's BaseTopSpeed; only used when stats carry no top speed
-- A jump this big in one frame is a boost, not acceleration -- worth a kick on the number.
local BOOST_JUMP = 14

local function speedColor(frac: number): Color3
	if frac <= 0.75 then
		return CALM:Lerp(FAST, math.clamp(frac / 0.75, 0, 1))
	end
	return FAST:Lerp(REDLINE, math.clamp((frac - 0.75) / 0.25, 0, 1))
end

function KartHUD.attach(state: any, stats: any): Handle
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
	-- Top speed sets where the colour ramp tops out. Read off the kart's own stats when it has them so
	-- a slow kart still shows red at ITS limit, rather than never leaving white.
	local topSpeed = FALLBACK_TOP
	for _, key in { "BaseTopSpeed", "TopSpeed", "MaxSpeed" } do
		local v = if type(stats) == "table" then tonumber(stats[key]) else nil
		if v and v > 1 then
			topSpeed = v
			break
		end
	end

	local shown = false
	local function applyPhase(phase: any)
		if not (bound and gui.Parent) then
			return
		end
		local on = phase == Enums.Phase.Racing
		gui.Visible = on
		-- Slides up from the bottom edge like the rest of the driving HUD instead of blinking on at GO.
		-- Only on the CHANGE: a mid-race respawn re-sends the phase and would replay the entrance.
		if on and not shown and frame then
			UIAnim.slideIn(frame, Vector2.new(0, math.max(frame.AbsoluteSize.Y, 60) + 40), { skipFade = true })
		end
		shown = on
	end
	local phaseConn = Network.OnClientEvent("RoundPhase"):Connect(function(payload)
		if type(payload) == "table" then applyPhase(payload.phase) end
	end)
	-- Mid-race respawn: ask the server to replay the current phase so we don't wait
	-- for the next transition to reveal the speedo.
	pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)

	local lastSpeed = 0
	local conn = RunService.RenderStepped:Connect(function()
		if not bound then
			return
		end
		local speed = math.abs(state.velocity or 0)
		speedLabel.Text = tostring(math.floor(speed + 0.5))
		speedLabel.TextColor3 = speedColor(speed / topSpeed)
		-- Kick the number when a boost lands. Written straight rather than sprung: this runs every
		-- frame, and a spring would be re-targeted before it ever arrived.
		if speed - lastSpeed > BOOST_JUMP then
			UIAnim.punch(speedLabel, 1.25)
		end
		lastSpeed = speed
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
