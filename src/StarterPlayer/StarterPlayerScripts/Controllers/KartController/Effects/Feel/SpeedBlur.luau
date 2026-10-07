--!strict
--@title: SpeedBlur
--[[@description:
	Speed-driven depth of field for the OWN kart: the kart stays sharp while the world nearer and
	further than it softens, which is the racing-game look. Drives the DepthOfFieldEffect the OnKart
	lighting preset already ships (all intensities 0, waiting for a driver) rather than adding an
	effect -- a BlurEffect is uniform and takes the kart with it.

	FocusDistance is MEASURED camera-to-kart every frame, so every camera move that changes the
	distance (boost dolly, air follow, giant mode, the height pref) keeps the kart in focus for free.
	LightingController destroys and re-clones preset effects on every zone swap, so the effect is
	re-resolved each frame and never cached.
]]

local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Types = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Kart"):WaitForChild("Types"))
local Tuning = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Kart"):WaitForChild("Config"):WaitForChild("Tuning"))

local SpeedBlur = {}

local player = Players.LocalPlayer
-- Opt-IN: an unstamped attribute means off, so the effect only runs for a player who went and asked
-- for it. Note this is the opposite sense to Haptics and the other Video rows.
local SETTING = "Setting_SpeedBlur"

-- Studs/s, and the speedometer prints studs/s as km/h 1:1 -- so these ARE the numbers on the HUD.
-- Base top speed is 138 and a tier-3 drift caps near 162, so only a boost or a long straight reaches
-- the start of the ramp.
-- Scaled with the hidden speed scales so the blur still arrives at the same point on the dial.
local SPEED_START = 170 * Tuning.shownSpeedScale()
local SPEED_FULL = 215 * Tuning.shownSpeedScale()
-- NEAR carries the effect: it softens the ground and the scenery rushing PAST the kart, which is
-- where the sense of speed lives. FAR stays low on purpose -- the road ahead is what the player is
-- reading to take the next corner, and blurring it is how a speed effect turns into a handicap.
local NEAR_PEAK = 0.6
local FAR_PEAK = 0.18
-- Studs around the focus plane that stay sharp. Wide enough to hold the whole kart (the longest is
-- ~20 studs nose to tail) plus the road immediately under it.
local FOCUS_RADIUS = 14
local TAU = 0.25

export type Handle = { detach: () -> () }

local function kartPosition(model: Model): Vector3?
	local primary = model.PrimaryPart or model:FindFirstChild("Body")
	return if primary and primary:IsA("BasePart") then primary.Position else nil
end

function SpeedBlur.attach(kartModel: Model, state: Types.KartState): Handle
	local amount = 0
	local alive = true

	local function restore(dof: DepthOfFieldEffect?)
		local d = dof or Lighting:FindFirstChildOfClass("DepthOfFieldEffect")
		if d then
			d.NearIntensity = 0
			d.FarIntensity = 0
		end
	end

	local conn = RunService.RenderStepped:Connect(function(dt)
		if not alive then
			return
		end
		local dof = Lighting:FindFirstChildOfClass("DepthOfFieldEffect")
		-- Not enabled means either a preset that wants no DOF or PerfMode's heavy-FX cull
		-- (DepthOfFieldEffect is in its list), and both are answers this must not override.
		if not dof or not dof.Enabled then
			amount = 0
			return
		end
		local speed = math.abs(state.velocity or 0)
		local target = if player:GetAttribute(SETTING) ~= true
			then 0
			else math.clamp((speed - SPEED_START) / (SPEED_FULL - SPEED_START), 0, 1)
		amount += (target - amount) * (1 - math.exp(-dt / TAU))
		if amount < 0.01 then
			amount = 0
		end

		local camera = Workspace.CurrentCamera
		local pos = kartPosition(kartModel)
		if camera and pos then
			dof.FocusDistance = (camera.CFrame.Position - pos).Magnitude
			dof.InFocusRadius = FOCUS_RADIUS
		end
		dof.NearIntensity = amount * NEAR_PEAK
		dof.FarIntensity = amount * FAR_PEAK
	end)

	return {
		detach = function()
			alive = false
			conn:Disconnect()
			restore(nil)
		end,
	}
end

return SpeedBlur
