--[[
	OrbPickup — client-driven proximity pickup for loot orbs.

	The Little Legend prefab is anchored and its CFrame is written from the
	client (PlayerWalk). The server never observes that walk, so the
	server-side Touched event on a loot orb never fires for an LL walking
	into it. We fix that here: each frame, walk our local podium's orb
	folder, measure 2D distance HRP↔orb, and fire `PickupOrb(orbId)` when
	we cross the orb's `PickupRadius`. Server then validates ownership and
	applies the outcome.

	Orbs are tagged at spawn (`PickupService.registerOrb`) with `OrbId` and
	`OwnerSlot` attributes. We only consider orbs whose `OwnerSlot` matches
	our own slot, so a client can't claim someone else's loot even if we
	wanted to spoof.
]]

local Players          = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService       = game:GetService("RunService")
local Workspace        = game:GetService("Workspace")

local Remotes = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local PickupOrb = Remotes.Get("PickupOrb")

local OrbPickup = {}

local LocalPlayer = Players.LocalPlayer
local mySlotIndex
local myPrefab
local myHRP

-- Orbs we've already fired pickup for, to avoid re-firing every frame
-- while we're still inside the radius (the server's destroy reply
-- replicates asynchronously — without this we'd spam).
local firedThisLife = {}        -- [OrbId] = true

local function findMyPrefab()
	local arena = Workspace:FindFirstChild("Arena")
	if not arena then return nil end
	for _, podium in ipairs(arena:GetChildren()) do
		local avatar = podium:FindFirstChild("PlayerAvatar")
		local avatarFolder = avatar and avatar:FindFirstChild("Avatar")
		if avatarFolder then
			for _, child in ipairs(avatarFolder:GetChildren()) do
				if child:IsA("Model") and child:GetAttribute("OwnerSlot") == mySlotIndex then
					return child
				end
			end
		end
	end
	return nil
end

local function refreshPrefab()
	if not mySlotIndex then return end
	if myPrefab and myPrefab.Parent and myPrefab.PrimaryPart then return end
	myPrefab = findMyPrefab()
	myHRP = myPrefab and myPrefab.PrimaryPart or nil
end

-- Find the podium folder for our slot. We only look for orbs parented
-- under our own podium so we never iterate the whole workspace.
local function findMyPodium()
	local arena = Workspace:FindFirstChild("Arena")
	if not arena then return nil end
	for _, podium in ipairs(arena:GetChildren()) do
		if podium.Name:sub(1, 7) == "Podium_" and podium:GetAttribute("Slot") == mySlotIndex then
			return podium
		end
	end
	-- Fall back: match by avatar OwnerSlot if the Podium itself doesn't
	-- carry a Slot attribute. (Arena currently doesn't tag the podium
	-- model with Slot, so this fallback is the common path.)
	for _, podium in ipairs(arena:GetChildren()) do
		local avatar = podium:FindFirstChild("PlayerAvatar")
		if avatar and avatar:FindFirstChild("Avatar") then
			for _, child in ipairs(avatar.Avatar:GetChildren()) do
				if child:IsA("Model") and child:GetAttribute("OwnerSlot") == mySlotIndex then
					return podium
				end
			end
		end
	end
	return nil
end

local function dist2DSq(a, b)
	local dx = a.X - b.X
	local dz = a.Z - b.Z
	return dx * dx + dz * dz
end

local function step()
	if not mySlotIndex then return end
	refreshPrefab()
	if not myHRP or not myHRP.Parent then return end

	local podium = findMyPodium()
	if not podium then return end

	-- Orbs live in podium.Effects (PickupService spawns there). Iterate
	-- just that folder — typically 0..3 entries per podium.
	local effects = podium:FindFirstChild("Effects")
	if not effects then return end

	local origin = myHRP.Position
	for _, inst in ipairs(effects:GetChildren()) do
		if inst:IsA("Model") then
			local orbId = inst:GetAttribute("OrbId")
			if orbId and not firedThisLife[orbId]
				and inst:GetAttribute("OwnerSlot") == mySlotIndex then
				local touchPart = inst.PrimaryPart
				if touchPart then
					local radius = inst:GetAttribute("PickupRadius") or 4.5
					if dist2DSq(origin, touchPart.Position) <= radius * radius
						and math.abs(origin.Y - touchPart.Position.Y) <= 8 then
						firedThisLife[orbId] = true
						PickupOrb:FireServer(orbId)
					end
				end
			end
		end
	end
end

function OrbPickup.Init(slotIndex)
	mySlotIndex = slotIndex
	myPrefab = nil
	myHRP = nil
	firedThisLife = {}
	RunService.Heartbeat:Connect(step)
end

return OrbPickup
