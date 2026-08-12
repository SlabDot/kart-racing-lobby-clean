--!strict
--@title: LobbyGuideService
--[[@description:
	What happens AFTER the first race. The player lands in a public lobby knowing how to drive and
	nothing else, so they are walked through two beats: buy Mini Mode off Armin's shelf (which is
	where they learn abilities are a thing you own), then stand on a queue pad (which is what the
	Volts they just spent are earned back on).

	This file only decides WHICH beat is live and stamps it on the player as the LobbyGuide attribute;
	Controllers/Tutorial/LobbyGuideController draws the arrow beam to it. Beats are satisfied by state
	the rest of the game already writes -- ownership for the shelf, Zones.QUEUE_ATTR for the pad -- so
	nothing here has to be told when the player is done.

	The merchant beat tops the player up to LobbyGuideConfig.MinVolts before it opens: pointing a new
	player at a 50-Volt purchase they cannot afford is worse than not pointing at all. Pair it with
	StockShopConfig.Pool.Pinned, which keeps Mini Mode on every shelf.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Zones = require(ReplicatedStorage.Scripts.Zones)
local Log = require(ReplicatedStorage.Scripts.Log)
local LobbyGuideConfig = require(ReplicatedStorage.Config.LobbyGuideConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")

local LobbyGuideService = {}

local ATTR = LobbyGuideConfig.ATTR
local PROFILE_KEY = "Tutorial"
local PROFILE_FIELD = "Guide"
local DONE = "done"
local POLL = 1
local PROFILE_WAIT = 20

-- Funnel step per beat, and the step its purchase/arrival reports. See AnalyticsConfig.LobbyGuide for
-- why these are their own funnel rather than four more Tutorial steps.
local FUNNEL_NAME = "LobbyGuide"
local FUNNEL = {
	merchant = { shown = "Merchant", met = "Bought" },
	queue = { shown = "Queue", met = "Queued" },
}

type Guide = {
	player: Player,
	step: string?,
	toppedUp: boolean,
	fired: { [string]: boolean },
	stop: boolean,
}
local guides: { [Player]: Guide } = {}

local function profile(player: Player, field: string): any
	return DataService:Get(player, { PROFILE_KEY, field })
end

local function setProfile(player: Player, field: string, value: any)
	DataService:Set(player, { PROFILE_KEY, field }, value)
end

local function fire(guide: Guide, step: string?)
	if not step or guide.fired[step] then
		return
	end
	guide.fired[step] = true
	Analytics.funnel(guide.player, FUNNEL_NAME, step)
end

-- Has the beat already been answered? Read off state other systems own, never off a flag this file
-- would have to be told to set.
local function satisfied(player: Player, stepId: string): boolean
	if stepId == "merchant" then
		return Import("AbilityService").ownsAbility(player, LobbyGuideConfig.ShopItem)
	elseif stepId == "queue" then
		return player:GetAttribute(Zones.QUEUE_ATTR) == true
			or player:GetAttribute(Zones.ATTR) == Zones.Zone.Queue
	end
	return true
end

local function nextStep(player: Player): LobbyGuideConfig.Step?
	for _, step in LobbyGuideConfig.Steps do
		if not satisfied(player, step.id) then
			return step
		end
	end
	return nil
end

-- "Go buy it" has to be advice they can take. One top-up per session, and only on the beat that
-- needs it: a player who spends their way back under the floor is not handed it twice.
local function ensureVolts(guide: Guide)
	if guide.toppedUp then
		return
	end
	guide.toppedUp = true
	local volts = tonumber(DataService:Get(guide.player, "Coins")) or 0
	local short = LobbyGuideConfig.MinVolts - volts
	if short <= 0 then
		return
	end
	DataService:Increment(guide.player, "Coins", short)
	Log.printf("[LobbyGuide] %s topped up %d Volts for the merchant beat", guide.player.Name, short)
end

local function finish(guide: Guide)
	guide.stop = true
	guide.player:SetAttribute(ATTR, nil)
	setProfile(guide.player, PROFILE_FIELD, DONE)
	Log.printf("[LobbyGuide] %s finished the lobby guide", guide.player.Name)
end

local function tick(guide: Guide)
	local player = guide.player
	local step = nextStep(player)
	if not step then
		fire(guide, guide.step and FUNNEL[guide.step] and FUNNEL[guide.step].met)
		finish(guide)
		return
	end

	if guide.step and guide.step ~= step.id then
		fire(guide, FUNNEL[guide.step] and FUNNEL[guide.step].met)
	end
	guide.step = step.id

	if step.id == "merchant" then
		ensureVolts(guide)
	end

	-- Paused, not finished: a player who is racing or in the garage still owes this beat, they just
	-- must not be shown a beam across a world they are not standing in.
	local zone = player:GetAttribute(Zones.ATTR)
	if typeof(zone) == "string" and not Zones.isLobbySide(zone) then
		player:SetAttribute(ATTR, nil)
		return
	end

	player:SetAttribute(ATTR, step.id)
	fire(guide, FUNNEL[step.id] and FUNNEL[step.id].shown)
end

-- Waits for a profile rather than assuming one: this runs on join, and the guide's every decision is
-- a profile read.
local function waitForProfile(player: Player): boolean
	local deadline = os.clock() + PROFILE_WAIT
	while os.clock() < deadline do
		if DataService:GetProfile(player) then
			return true
		end
		if not player.Parent then
			return false
		end
		task.wait(0.5)
	end
	return false
end

function LobbyGuideService.start(player: Player, force: boolean?)
	if guides[player] then
		guides[player].stop = true
	end
	if not LobbyGuideConfig.Enabled and not force then
		return
	end
	task.spawn(function()
		if not waitForProfile(player) then
			return
		end
		-- The guide is the tutorial's tail, so it needs the tutorial to have happened. `force` is the
		-- admin command replaying it.
		if not force then
			if profile(player, "Completed") ~= true then
				return
			end
			if profile(player, PROFILE_FIELD) == DONE then
				return
			end
		end

		local guide: Guide = { player = player, step = nil, toppedUp = false, fired = {}, stop = false }
		guides[player] = guide
		-- Opened up front rather than left to step 1. A player who already owns Mini Mode starts on the
		-- QUEUE beat, whose first report is step 3 -- and a recurring step above 1 with no open session
		-- is dropped on the floor, so those runs would have logged nothing.
		Analytics.beginSession(player, FUNNEL_NAME)
		while not guide.stop and player.Parent do
			tick(guide)
			task.wait(POLL)
		end
		if guides[player] == guide then
			guides[player] = nil
		end
	end)
end

-- `/lobbyguide reset`: clears the completion so the beats run again from the top.
function LobbyGuideService.reset(player: Player)
	local guide = guides[player]
	if guide then
		guide.stop = true
		guides[player] = nil
	end
	player:SetAttribute(ATTR, nil)
	setProfile(player, PROFILE_FIELD, "")
end

function LobbyGuideService.stateOf(player: Player): (string?, boolean)
	local guide = guides[player]
	return (guide and guide.step), profile(player, PROFILE_FIELD) == DONE
end

function LobbyGuideService:Init() end

function LobbyGuideService:Start()
	if not LobbyGuideConfig.Enabled then
		return
	end
	for _, player in Players:GetPlayers() do
		LobbyGuideService.start(player)
	end
	Players.PlayerAdded:Connect(function(player)
		LobbyGuideService.start(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		local guide = guides[player]
		if guide then
			guide.stop = true
			guides[player] = nil
		end
	end)
end

return LobbyGuideService
