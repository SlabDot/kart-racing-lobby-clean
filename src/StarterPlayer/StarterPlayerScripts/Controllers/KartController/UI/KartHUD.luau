--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartHUD
--[[@description:
	Drives the authored speedometer at StarterGui.KartHUD (Frame > Speed, Unit) from
	the live kart `state.velocity`. Own-kart, cosmetic, no replication.

	Up while you are actually driving: the RACING phase, or the training area (where there is no
	round at all). Not in Loading/Countdown, where the kart exists but the readout would just say
	"0". It follows the RoundPhase remote and the zone, and requests a phase sync so a mid-race
	respawn shows it at once. A missing GUI makes attach a silent no-op.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local UIAnim = Import("UIAnim")
local PlayerState = Import("PlayerState")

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
	-- No HudScale.attach here: UI.autoScale already binds this frame to the "hud" group (it descends
	-- the full-bleed KartHUD wrapper), and attach() would claim that binding away for the FIXED path --
	-- size-only, never moves. The readout sits at y 0.764, a long way off the bottom edge, so staying
	-- put while the ability bar below travels is what left it stranded mid-screen when the HUD was
	-- shrunk and buried under the Q/E/R badges when it was grown. Auto-bound it travels by its anchor
	-- (0.5, 1) instead, keeping its distance to the bottom -- and to the ability bar -- proportional.

	local bound = true
	gui.Visible = false -- until refresh() decides otherwise, on the frame after this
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
	local phase: any = nil
	-- Training has no round, so there is no phase to wait for: you are driving the moment you are in
	-- there. Edge-driven, never re-asserted — an exclusive context (the garage over training, the
	-- ability picker, the results screen) hides this frame itself and hands it back on the way out,
	-- and it WATCHES for anything switching itself on underneath. Writing Visible every frame would
	-- fight that watcher; changing our mind is the only thing worth a write.
	local function refresh()
		if not (bound and gui.Parent) then
			return
		end
		local on = phase == Enums.Phase.Racing or PlayerState.isTraining()
		if on == shown then
			return
		end
		shown = on
		gui.Visible = on
		-- Slides up from the bottom edge like the rest of the driving HUD instead of blinking on at GO.
		if on and frame then
			UIAnim.slideIn(frame, Vector2.new(0, math.max(frame.AbsoluteSize.Y, 60) + 40), { skipFade = true })
		end
	end
	local phaseConn = Network.OnClientEvent("RoundPhase"):Connect(function(payload)
		if type(payload) == "table" then
			phase = payload.phase
		end
	end)
	-- Mid-race respawn: ask the server to replay the current phase so we don't wait
	-- for the next transition to reveal the speedo.
	pcall(function() Network:FireServer("RoundPhaseSyncRequest") end)

	local lastSpeed = 0
	local conn = RunService.RenderStepped:Connect(function()
		if not bound then
			return
		end
		-- The zone is read here rather than off PlayerState.Changed: this loop is already running, and
		-- a subscription per attach would outlive every kart it was made for.
		refresh()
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
