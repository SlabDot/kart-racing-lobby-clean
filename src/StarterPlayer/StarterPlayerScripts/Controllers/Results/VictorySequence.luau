--!strict
--@title: VictorySequence
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Plays the victory celebration during the winner showcase, alongside WinnerShowcaseController
	(camera/banner + freezeAll). Same WinnerShowcase remote; each winner carries a `celebrationId`
	resolved via VictoryConfig. Two channels:
	  - Animation (replicated): if the local player won, play the celebration on its own
	    Animator at Action priority, root-locked to the seat (Kart_DriverSeatFix offset) so it
	    doesn't slide off. Each winner's client plays its own.
	  - VFX (local/cosmetic): spawn the burst on every winner kart on this client.
	A new event supersedes the previous (generation guard); tears down after payload.duration.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local AnimKit = require(Shared:WaitForChild("AnimKit"))
local VictoryConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("VictoryConfig"))
local VictoryVfx = require(script.Parent:WaitForChild("VictoryVfx"))

-- Reuse the driver seat-fix offset so the seated celebration sits exactly where the
-- driving pose does. Same workspace attribute, same default.
local SEAT_FIX_ATTR = "Kart_DriverSeatFix"
local SEAT_FIX_DEFAULT = Vector3.new(0, 0.6, 0.6)
local CELEBRATION_FADE = 0.25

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
	return MatchScene.findByOwner(userId)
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
	local animator = AnimKit.animatorOf(hum)
	if not animator then
		return nil
	end

	local folder = ReplicatedStorage:FindFirstChild("VictoryAnimations")
	local animInst = folder and folder:FindFirstChild(cfg.anim)
	if not animInst or not animInst:IsA("Animation") or animInst.AnimationId == "" then
		return nil -- no published clip yet — VFX still plays, just no pose
	end

	local book = AnimKit.book(animator)
	local track = book.load(animInst)
	if not track then
		return nil
	end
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
		book.release(CELEBRATION_FADE)
	end
end

local function onWinnerShowcase(payload: any)
	if type(payload) ~= "table" or payload.uiOnly then
		return -- uiOnly is the /testwin screen test: no karts to celebrate on, no seat to pose in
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
	Network.onClient("WinnerShowcase", onWinnerShowcase)
end

return VictorySequence
