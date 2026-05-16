--[[
	AltarVote — client-driven proximity vote during Space God rounds.

	Same pattern as OrbPickup: the Little Legend prefab is anchored and
	client-driven (PlayerWalk writes its CFrame), so the server never sees
	the walk and a server-side Touched on a vote anchor wouldn't fire. We
	poll locally and fire `SpaceGodPick(altarIndex)` upstream when the LL
	enters a vote anchor's `ClaimRadius`.

	Vote anchors are invisible Parts built by GodStage — tagged with
	`GodAltarIndex = 1|2` and `ClaimRadius = N`. They sit at the foot of
	each altar so walking up to either altar registers as a vote for that
	god.

	Activated by AltarVote.SetActive(true) when SpaceGodOffer { phase =
	"open" } arrives; deactivated on `close`. While inactive the heartbeat
	loop short-circuits — zero overhead between rounds.
--]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")
local Workspace         = game:GetService("Workspace")

local Remotes = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local SpaceGodPick = Remotes.Get("SpaceGodPick")
local PatronPick   = Remotes.Get("PatronPick")

local AltarVote = {}

local mySlotIndex
local myPrefab
local myHRP

local active        = false      -- true between offer open and close
local alreadyVoted  = false      -- one vote per round; reset on each activate
local activeRemote  = SpaceGodPick    -- which remote to fire on proximity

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

-- Vote anchors live under workspace.Arena.GodStage. We walk that folder
-- each step rather than caching, because a Studio hot-reload of Arena.Build
-- would invalidate stored refs.
local function findVoteAnchors()
	local arena = Workspace:FindFirstChild("Arena")
	local godStage = arena and arena:FindFirstChild("GodStage")
	if not godStage then return nil end
	local out = {}
	for _, inst in ipairs(godStage:GetChildren()) do
		if inst:IsA("BasePart") and inst:GetAttribute("GodAltarIndex") then
			table.insert(out, inst)
		end
	end
	return out
end

local function dist2DSq(a, b)
	local dx = a.X - b.X
	local dz = a.Z - b.Z
	return dx * dx + dz * dz
end

local function step()
	if not active or alreadyVoted then return end
	refreshPrefab()
	if not myHRP or not myHRP.Parent then return end

	local anchors = findVoteAnchors()
	if not anchors then return end

	local origin = myHRP.Position
	for _, anchor in ipairs(anchors) do
		local idx = anchor:GetAttribute("GodAltarIndex")
		local radius = anchor:GetAttribute("ClaimRadius") or 12
		if idx and dist2DSq(origin, anchor.Position) <= radius * radius then
			alreadyVoted = true
			activeRemote:FireServer(idx)
			return
		end
	end
end

function AltarVote.Init(slotIndex)
	mySlotIndex = slotIndex
	myPrefab = nil
	myHRP = nil
	active = false
	alreadyVoted = false
	RunService.Heartbeat:Connect(step)
end

-- Open / close the proximity vote window. Called from Client.client.lua
-- on SpaceGodOffer / PatronOffer phase transitions. `mode` selects which
-- remote a proximity vote fires upstream:
--   "offer"  (default) → SpaceGodPick  — per-round X-4 reward pick
--   "patron"           → PatronPick    — one-shot start-of-match god pick
function AltarVote.SetActive(isActive, mode)
	active = isActive and true or false
	if active then
		alreadyVoted = false
		if mode == "patron" then
			activeRemote = PatronPick
		else
			activeRemote = SpaceGodPick
		end
	end
end

return AltarVote
