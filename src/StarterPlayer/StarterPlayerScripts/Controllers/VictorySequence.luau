--!strict
--@title: VictorySequence
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Plays the modular victory celebration during the winner showcase, alongside
	WinnerShowcaseController (which owns the camera/banner + freezeAll). Driven by the
	same WinnerShowcase remote; each winner row carries a `celebrationId` resolved
	through VictoryConfig.

	Two channels:
	  - Character animation (REPLICATED): if the LOCAL player won, load the celebration
	    Animation onto its own Humanoid.Animator at Action priority and root-lock it to
	    the seat (reusing DriverAnimator's Kart_DriverSeatFix offset) so the seated
	    celebration doesn't slide off the kart. Each winner's own client plays its own,
	    so everyone sees every winner.
	  - VFX (LOCAL/cosmetic): spawn the celebration's burst on EVERY winner kart on this
	    client, so all podium karts sparkle for everyone with no replication.

	A new event supersedes the previous (generation guard); everything tears down after
	payload.duration.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Network = require(Shared:WaitForChild("Network"))
local VictoryConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("VictoryConfig"))
local VictoryVfx = require(script.Parent:WaitForChild("VictoryVfx"))

-- Reuse the driver seat-fix offset so the seated celebration sits exactly where the
-- driving pose does. Same workspace attribute, same default.
local SEAT_FIX_ATTR = "Kart_DriverSeatFix"
local SEAT_FIX_DEFAULT = Vector3.new(0, 0.6, 0.6)

local VictorySequence = {}

local player = Players.LocalPlayer
local generation = 0
local cleanups: { () -> () } = {}

local function runCleanups()
	for _, fn in cleanups do
		pcall(fn)
	end
	table.clear(cleanups)
end

local function findWinnerKart(userId: number): Model?
	local karts = workspace:FindFirstChild("Karts")
	if not karts then
		return nil
	end
	for _, k in karts:GetChildren() do
		if k:IsA("Model") and k:GetAttribute("OwnerUserId") == userId then
			return k
		end
	end
	return nil
end

-- Root Motor6D (HRP -> LowerTorso); pinned each frame so root motion can't slide the
-- seated celebration out of the kart.
local function findRootMotor(char: Model): Motor6D?
	local hrp = char:FindFirstChild("HumanoidRootPart")
	for _, d in char:GetDescendants() do
		if d:IsA("Motor6D") and d.Name == "Root" and (d.Part0 == hrp or d.Part1 == hrp) then
			return d
		end
	end
	return nil
end

-- Play the seated celebration on the LOCAL character. Returns a teardown fn, or nil if
-- it couldn't start (no character / no clip / empty AnimationId).
local function playOwnCelebration(cfg: any): (() -> ())?
	local char = player.Character
	if not char then
		return nil
	end
	local hum = char:FindFirstChildOfClass("Humanoid")
	if not hum then
		return nil
	end
	local animator = hum:FindFirstChildOfClass("Animator")
	if not animator then
		animator = hum:WaitForChild("Animator", 2) :: Animator?
	end
	if not animator then
		return nil
	end

	local folder = ReplicatedStorage:FindFirstChild("VictoryAnimations")
	local animInst = folder and folder:FindFirstChild(cfg.anim)
	if not animInst or not animInst:IsA("Animation") or animInst.AnimationId == "" then
		return nil -- no published clip yet — VFX still plays, just no pose
	end

	local track = animator:LoadAnimation(animInst)
	track.Priority = Enum.AnimationPriority.Action
	track.Looped = true
	track:Play(0.2)

	local rootMotor = findRootMotor(char)
	local conn = RunService.RenderStepped:Connect(function()
		if rootMotor and rootMotor.Parent then
			local fix = workspace:GetAttribute(SEAT_FIX_ATTR)
			local v = if typeof(fix) == "Vector3" then fix else SEAT_FIX_DEFAULT
			rootMotor.Transform = CFrame.new(v)
		end
	end)

	return function()
		conn:Disconnect()
		track:Stop(0.25)
	end
end

local function onWinnerShowcase(payload: any)
	if type(payload) ~= "table" then
		return
	end
	generation += 1
	local myGen = generation
	runCleanups()

	local winners = payload.winners or {}
	local duration = if type(payload.duration) == "number" then payload.duration else 6

	for _, w in winners do
		local cfg = VictoryConfig.Get(w.celebrationId)

		-- VFX on every winner kart (cosmetic, local).
		local kart = findWinnerKart(w.userId)
		if kart then
			local builder = VictoryVfx.get(cfg.vfx)
			if builder then
				local handle = builder(kart)
				table.insert(cleanups, handle.destroy)
			end
		end

		-- Animation only on the local player's own character (replicates to peers).
		if w.userId == player.UserId then
			local stop = playOwnCelebration(cfg)
			if stop then
				table.insert(cleanups, stop)
			end
		end
	end

	task.delay(duration, function()
		if myGen == generation then
			runCleanups()
		end
	end)
end

function VictorySequence:Init() end

function VictorySequence:Start()
	Network.OnClientEvent("WinnerShowcase"):Connect(onWinnerShowcase)
end

return VictorySequence
