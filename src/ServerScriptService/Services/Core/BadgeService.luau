--@title: BadgeService
--[[@description: Awards the experience badges (BadgeConfig). Every threshold is re-derived from the
	profile rather than from the moment that crossed it, so an account that already qualified before a
	badge existed earns it on its next join, and a failed web call just retries on the next sweep. ]]

local Badges = game:GetService("BadgeService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local PartyService = Import("PartyService")
local BadgeConfig = Import("Config/BadgeConfig")
local MapConfig = Import("Config/MapConfig")

local BadgeService = {}

local SWEEP = 60

-- userId -> badgeId -> true, set only from a web answer (already owned, or awarded). A pcall failure
-- leaves the entry absent so the sweep tries again.
local held: { [number]: { [number]: boolean } } = {}
-- Awards in flight, so a sweep landing on a slow web call doesn't queue the same badge twice.
local inFlight: { [number]: { [number]: boolean } } = {}

local function mark(store, userId: number, badgeId: number, value: boolean?)
	local row = store[userId]
	if not row then
		if value == nil then
			return
		end
		row = {}
		store[userId] = row
	end
	row[badgeId] = value
end

-- YIELDS on the badge API. Returns whether the account is known to hold the badge afterwards.
local function grant(player: Player, badgeId: number): boolean
	local userId = player.UserId
	if held[userId] and held[userId][badgeId] then
		return true
	end
	if inFlight[userId] and inFlight[userId][badgeId] then
		return false
	end
	if RunService:IsStudio() and not BadgeConfig.AwardInStudio then
		return false
	end
	mark(inFlight, userId, badgeId, true)
	local ok, has = pcall(function()
		return Badges:UserHasBadgeAsync(userId, badgeId)
	end)
	if ok and not has then
		ok = pcall(function()
			Badges:AwardBadge(userId, badgeId)
		end)
	end
	mark(inFlight, userId, badgeId, nil)
	if not ok then
		warn(`[BadgeService] badge {badgeId} failed for {player.Name}`)
		return false
	end
	mark(held, userId, badgeId, true)
	return true
end

-- Spawned: every caller is on a payout / profile-load thread that must not wait on the badge API.
local function award(player: Player, badgeId: number)
	task.spawn(grant, player, badgeId)
end

-- One at a time and in table order, because the order they are awarded in is the order they read in
-- on the profile — see BadgeConfig.Letters. A failure stops the run so the next join resumes in order
-- instead of awarding a later letter first.
local function awardLetters(player: Player)
	task.spawn(function()
		for _, badgeId in BadgeConfig.Letters do
			if not grant(player, badgeId) then
				return
			end
		end
	end)
end

local function distanceDriven(player: Player): number
	local stats = DataService:Get(player, "KartStats")
	if type(stats) ~= "table" then
		return 0
	end
	local total = 0
	for _, row in stats do
		if type(row) == "table" then
			total += tonumber(row.distance) or 0
		end
	end
	return total
end

local function playedEveryMap(player: Player): boolean
	local plays = DataService:Get(player, "MapPlays")
	if type(plays) ~= "table" then
		return false
	end
	for _, mapName in MapConfig.GetAll() do
		if (tonumber(plays[mapName]) or 0) <= 0 then
			return false
		end
	end
	return true
end

-- Someone else in this match shares the player's party. The social party is lobby-side truth, so this
-- reads honestly for an in-lobby arena match; a reserved match server has no party table to ask.
local function racedWithParty(player: Player, roster: { Player }): boolean
	local members = PartyService.GetMembers(player.UserId)
	if #members < 2 then
		return false
	end
	local inParty = {}
	for _, userId in members do
		inParty[userId] = true
	end
	for _, other in roster do
		if other ~= player and inParty[other.UserId] then
			return true
		end
	end
	return false
end

-- Every badge whose condition is a persisted total. Cheap enough to run on a timer: it only reaches
-- the badge API once a threshold is actually met, and each answer is cached for the session.
function BadgeService.evaluate(player: Player)
	if not DataService:GetProfile(player) then
		return
	end
	if DataService:Get(player, { "Tutorial", "Completed" }) == true then
		award(player, BadgeConfig.Tutorial)
	end
	local wins = tonumber(DataService:Get(player, "Wins")) or 0
	for _, step in BadgeConfig.WinLadder do
		if wins >= step.wins then
			award(player, step.id)
		end
	end
	if (tonumber(DataService:Get(player, "WinStreak")) or 0) >= BadgeConfig.StreakGoal then
		award(player, BadgeConfig.Streak)
	end
	if distanceDriven(player) >= BadgeConfig.DistanceGoal then
		award(player, BadgeConfig.Distance)
	end
	if playedEveryMap(player) then
		award(player, BadgeConfig.Traveler)
	end
end

-- Called from the match payout, after it has written Wins / WinStreak / MapPlays and flushed the
-- driving stats, so the totals read here are this race's.
function BadgeService.matchFinished(player: Player, roster: { Player })
	if racedWithParty(player, roster) then
		award(player, BadgeConfig.Friendship)
	end
	BadgeService.evaluate(player)
end

function BadgeService:Init() end

function BadgeService:Start()
	DataService.ProfileLoaded:Connect(function(player: Player, profile)
		awardLetters(player)
		BadgeService.evaluate(player)
		profile.OnSessionEnd:Connect(function()
			held[player.UserId] = nil
			inFlight[player.UserId] = nil
		end)
	end)

	task.spawn(function()
		while true do
			task.wait(SWEEP)
			for _, player in Players:GetPlayers() do
				BadgeService.evaluate(player)
			end
		end
	end)
end

return BadgeService
