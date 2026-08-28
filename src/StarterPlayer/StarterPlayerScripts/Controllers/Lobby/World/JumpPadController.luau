--@title: JumpPadController
--[[@description: World shop pads. Parts tagged "JumpPad" open on approach — no card, no key, no
	prompt: walking up to a pedestal is the interaction. Crossing a pad's inner radius (attrs Action /
	Tab / Target / Range / OpenRange) opens its panel, and opening again needs a fresh approach: the
	pad re-arms only after the player leaves that radius, so closing a panel while stood on the pad
	stays closed.

	A pad carrying a `Stand` attribute stands under one of the Kart Selecting pedestals and deep-links
	to that pedestal's live KartId instead of its own Target — the shelf rotates, so an authored kart
	id there would open last cycle's kart.

	A pedestal that should ask for a keypress instead is tagged "LobbyInteract" with the same attrs;
	the `garage` action registered here serves both. Client-only. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local InteractionController = require(Controllers.InteractionController)
local KartShowcaseController = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("KartShowcaseController"))
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))

local TAG = "JumpPad"
local STAND_TAG = "KartStand"
local DEFAULT_RANGE = 28
local OPEN_FRACTION = 0.5 -- of Range, when no OpenRange is authored
local HEIGHT = 20 -- studs above/below a pad that still count as being at it
local POLL = 0.1

local JumpPadController = {}

local player = Players.LocalPlayer

local inside: BasePart? = nil -- the pad whose inner radius we are standing in; re-arms on exit

-- Resolved once per pad rather than per poll, but re-checked: the lobby streams, and a stand that
-- has been out and back is a NEW instance.
-- WEAK KEYS: the comment above is the reason. A pad that streamed out is a destroyed instance, and a
-- strong key here would pin it -- plus its stand -- for the session, once per stream cycle.
local standOf: { [BasePart]: Instance } = setmetatable({}, { __mode = "k" }) :: any

local function standFor(part: BasePart): Instance?
	local cached = standOf[part]
	if cached and cached:IsDescendantOf(Workspace) then
		return cached
	end
	local index = tonumber(part:GetAttribute("Stand"))
	if not index then
		return nil
	end
	for _, stand in CollectionService:GetTagged(STAND_TAG) do
		if stand:GetAttribute("StandIndex") == index then
			standOf[part] = stand
			return stand
		end
	end
	return nil
end

-- A pedestal pad answers from the kart currently on its stand (KartStandService stamps it), so
-- walking up to a kart always opens THAT kart.
local function targetOf(part: BasePart): string?
	local stand = standFor(part)
	if not stand then
		return part:GetAttribute("Target") :: string?
	end
	local kartId = stand:GetAttribute("KartId")
	return if type(kartId) == "string" and kartId ~= "" then kartId else nil
end

local function rangeOf(part: BasePart): number
	return tonumber(part:GetAttribute("Range")) or DEFAULT_RANGE
end

local function openRangeOf(part: BasePart): number
	return tonumber(part:GetAttribute("OpenRange")) or rangeOf(part) * OPEN_FRACTION
end

local function activate(part: BasePart)
	InteractionController.open(tostring(part:GetAttribute("Action") or "shop"), part)
end

-- Which pad you are at is decided by DISTANCE and nothing else: they sit a few studs apart, and
-- anything fuzzier has a pedestal opening its neighbour's kart.
local function nearest(): (BasePart?, number)
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not root then
		return nil, math.huge
	end
	local best: BasePart?, bestDist = nil, math.huge
	for _, part in CollectionService:GetTagged(TAG) do
		if part:IsA("BasePart") then
			local delta = part.Position - root.Position
			local flat = Vector2.new(delta.X, delta.Z).Magnitude
			if math.abs(delta.Y) <= HEIGHT and flat <= rangeOf(part) and flat < bestDist then
				best, bestDist = part, flat
			end
		end
	end
	return best, bestDist
end

local function poll()
	-- Re-opening from under an open panel is the loop the re-arm rule exists to prevent.
	if MenuManager.groupOpen("panel") then
		return
	end
	local part, dist = nearest()
	local within = if part and dist <= openRangeOf(part) then part else nil
	if within ~= inside then
		inside = within
		if within then
			activate(within)
		end
	end
end

-- Registered here rather than in the garage itself: the stand deep-link is pad data, and an E-prompted
-- pedestal (tagged LobbyInteract instead of JumpPad) must resolve its target the same way.
function JumpPadController:Init()
	InteractionController.registerPanel("garage", function(part)
		local tab = if part then part:GetAttribute("Tab") :: string? else nil
		KartShowcaseController.OpenTo(tab, if part then targetOf(part) else nil)
	end)
end

function JumpPadController:Start()
	local acc = 0
	RunService.Heartbeat:Connect(function(dt)
		acc += dt
		if acc >= POLL then
			acc = 0
			poll()
		end
	end)
end

return JumpPadController
