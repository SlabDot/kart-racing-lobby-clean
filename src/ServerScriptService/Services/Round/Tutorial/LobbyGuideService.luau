--!strict
--@title: LobbyGuideService
--[[@description:
	What happens AFTER the first race. The player lands in a public lobby knowing how to drive and
	nothing else, so they are walked through two beats: buy Mini Mode off Armin's shelf (which is
	where they learn abilities are a thing you own), then press PLAY (which is what the Volts they
	just spent are earned back on, and the control every later session starts with).

	This file only decides WHICH beat is live and stamps it on the player as the LobbyGuide attribute;
	Controllers/Tutorial/LobbyGuideController draws it -- a beam to the shelf, the click icon on the
	button. Beats are satisfied by state the rest of the game already writes -- ownership for the
	shelf, a matchmaking ticket for the queue -- so nothing here has to be told when the player is
	done. The one thing it IS told is a give-up: `skip`, the end screen's PLAY AGAIN -- which also
	arrives the other way round, as an `autoQueue` mode in the teleport data of a player coming home
	from the tutorial place, since that server cannot form a queue itself.

	The merchant beat tops the player up to LobbyGuideConfig.MinVolts before it opens: pointing a new
	player at a 50-Volt purchase they cannot afford is worse than not pointing at all. Pair it with
	StockShopConfig.Pool.Pinned, which keeps Mini Mode on every shelf.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Zones = require(ReplicatedStorage.Scripts.Zones)
local Network = require(ReplicatedStorage.Scripts.Network)
local Log = require(ReplicatedStorage.Scripts.Log)
local LobbyGuideConfig = require(ReplicatedStorage.Config.LobbyGuideConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")
local MatchService = Import("MatchService")

local LobbyGuideService = {}

local ATTR = LobbyGuideConfig.ATTR
local PROFILE_KEY = "Tutorial"
local PROFILE_FIELD = "Guide"
local DONE = "done"
local POLL = 1
-- Told to the client so it can say WHY the server refused something (the training pad and the queue
-- pads are walk-into triggers: nothing on those paths is client-side to notice).
local BLOCK_REMOTE = "LobbyGuideBlocked"
-- The end screen's PLAY AGAIN, which gives up the beats to go straight back into a real race.
local SKIP_REMOTE = "LobbyGuideSkip"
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
		-- A TICKET, however they got one. The beat points at the PLAY button, which queues through
		-- MatchmakingService and never touches the pad flag -- but a player who walks onto a pad
		-- instead has still done the thing the beat is asking for, so both count.
		return Import("MatchmakingService").HasTicket(player.UserId)
			or player:GetAttribute(Zones.QUEUE_ATTR) == true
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
	Analytics.earnedVolts(guide.player, short, AnalyticsConfig.Transaction.GuideTopUp)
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
	-- THE BEATS ARE LOBBY-SIDE, and this is not a preference. A reserved match server has no shelf, no
	-- PLAY button and nobody to race; what it does have is TutorialService.complete calling us the
	-- moment the first race ends, which ran a whole guide there and — because the flag is written when
	-- a guide STARTS — sent the player home already marked `done`. The lobby beats then never played
	-- for anyone whose tutorial teleported, which is everyone outside Studio.
	if not MatchService:IsHubServer() then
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
		-- MARKED DONE AT THE START, not at the end -- the same rule the first race itself follows
		-- (DataTemplate.Tutorial.Done). A player who leaves mid-guide, or whose session breaks under
		-- it, must never come back to a lobby that holds their menus shut on the next join: the hold
		-- is keyed off the LIVE guide, and this makes sure there is never a second one. What they
		-- actually completed is the funnel's business, not this flag's.
		setProfile(player, PROFILE_FIELD, DONE)
		-- Opened up front rather than left to step 1. A player who already owns Mini Mode starts on the
		-- QUEUE beat, whose first report is step 3 -- and a recurring step above 1 with no open session
		-- is dropped on the floor, so those runs would have logged nothing.
		Analytics.beginSession(player, FUNNEL_NAME)
		-- Step 1 is the RETURN itself, reported the moment a finished profile is seen lobby-side. It is
		-- what makes "the race lost them on the way home" visible: Tutorial's last step is recorded on
		-- the match server, and everything after it happens over here.
		fire(guide, "Returned")
		while not guide.stop and player.Parent do
			tick(guide)
			task.wait(POLL)
		end
		if guides[player] == guide then
			guides[player] = nil
		end
	end)
end

-- PLAY AGAIN on the first race's end screen. They are going straight back into a real match, which is
-- what the beats exist to get them to -- so pointing them at a shelf afterwards is asking them to walk
-- back out of the thing they just asked for. Marks the guide walked whether or not it is running yet:
-- on a teleport this press lands before the hub has started one.
function LobbyGuideService.skip(player: Player)
	local guide = guides[player]
	if guide then
		guide.stop = true
		guides[player] = nil
	end
	player:SetAttribute(ATTR, nil)
	setProfile(player, PROFILE_FIELD, DONE)
	Log.printf("[LobbyGuide] %s skipped the lobby guide", player.Name)
end

-- PLAY AGAIN, from this side. The press happens on the tutorial's own reserved server, where there is
-- no queue to join at all (MatchmakingConfig.IsTutorialPlace refuses every launch), so the mode rides
-- home in the teleport data and is formed here the moment they land. Returns whether this player
-- arrived on one, so the join does not ALSO start the beats they just declined.
--
-- Retried rather than fired once: a player who is still arriving can be refused for a reason that
-- clears a second later (a MatchId the old server has not finished dropping, a character that has not
-- spawned), and a press that answers with nothing is the whole bug this replaces.
local AUTO_QUEUE_FIELD = "autoQueue"
local AUTO_QUEUE_WAIT = 30

local function autoQueueOnArrival(player: Player): boolean
	local ok, joinData = pcall(function()
		return player:GetJoinData()
	end)
	local td = if ok and typeof(joinData) == "table" then joinData.TeleportData else nil
	local mode = if typeof(td) == "table" then td[AUTO_QUEUE_FIELD] else nil
	if typeof(mode) ~= "string" then
		return false
	end
	task.spawn(function()
		if not waitForProfile(player) then
			return
		end
		LobbyGuideService.skip(player)
		local deadline = os.clock() + AUTO_QUEUE_WAIT
		while player.Parent and os.clock() < deadline do
			if Import("MatchmakingService").EnqueueGroup({ player }, mode) then
				Log.printf("[LobbyGuide] %s came back on PLAY AGAIN and is queued for %s", player.Name, mode)
				return
			end
			task.wait(1)
		end
		warn(`[LobbyGuide] {player.Name} came back on PLAY AGAIN but could not be queued for {mode}`)
	end)
	return true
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

-- Is this player mid-guide RIGHT NOW? Session-live on purpose: the profile flag is set the moment the
-- guide starts (so it can never run twice), which makes it useless as a "still owes it" test. Anything
-- that wants to hold the lobby shut asks this instead, and it dies with the session that raised it.
function LobbyGuideService.holding(player: Player): boolean
	if not (LobbyGuideConfig.Enabled and LobbyGuideConfig.HoldLobby) then
		return false
	end
	local guide = guides[player]
	return guide ~= nil and not guide.stop
end

-- ...and the narrower one, for the things the LAST beat is trying to get them to do. Racing is held
-- shut while they are being sent to the shelf and opens on the queue beat, because that beat IS
-- "press Play" -- a gate that stayed shut there would refuse the button it is pointing at.
function LobbyGuideService.holdingRace(player: Player): boolean
	local guide = guides[player]
	return LobbyGuideService.holding(player) and (guide == nil or guide.step ~= "queue")
end

-- Say why something was refused. The client owns the wording (NoticeConfig.Text.TutorialFirst); this only
-- names what was blocked, so a second caller cannot invent a second sentence for the same rule.
function LobbyGuideService.refuse(player: Player, what: string)
	Network:FireClient(BLOCK_REMOTE, player, what)
	Log.printf("[LobbyGuide] refused %s for %s: still walking the beats", what, player.Name)
end

function LobbyGuideService.stateOf(player: Player): (string?, boolean)
	local guide = guides[player]
	return (guide and guide.step), profile(player, PROFILE_FIELD) == DONE
end

function LobbyGuideService:Init()
	Network.getRemoteEvent(BLOCK_REMOTE)
	-- Nothing to validate and nothing to exploit: the only thing it can do is give up the player's own
	-- beats, which they can also do by simply not walking them.
	Network.OnServerEvent(SKIP_REMOTE):Connect(function(player: Player)
		LobbyGuideService.skip(player)
	end)
end

function LobbyGuideService:Start()
	-- No `Enabled` gate here: `start` carries it, and the PLAY AGAIN arrival below has to be answered
	-- whether or not the beats are switched on — the queue they came home for is not a beat.
	local function onPlayer(player: Player)
		if not autoQueueOnArrival(player) then
			LobbyGuideService.start(player)
		end
	end
	for _, player in Players:GetPlayers() do
		onPlayer(player)
	end
	Players.PlayerAdded:Connect(onPlayer)
	Players.PlayerRemoving:Connect(function(player)
		local guide = guides[player]
		if guide then
			guide.stop = true
			guides[player] = nil
		end
	end)
end

return LobbyGuideService
