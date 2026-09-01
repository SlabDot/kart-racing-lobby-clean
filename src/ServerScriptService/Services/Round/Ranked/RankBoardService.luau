--!strict
--@title: RankBoardService
--[[@description:
	The season leaderboard behind the Ranked screen's second page: one OrderedDataStore per season
	(RankConfig.boardStore), every present player's trophies pushed on save and periodically, the
	global top N fetched on a timer and served to clients off a cached copy.

	The client asks once per open, never per frame -- the remote answers the CACHE, so a hundred
	players opening the panel together costs no DataStore traffic at all.
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserService = game:GetService("UserService")

local Network = require(ReplicatedStorage.Scripts.Network)
local Log = require(ReplicatedStorage.Scripts.Log)
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)
local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local RankBoardService = {}

RankBoardService.REMOTE = "RankedBoard"

export type Row = {
	userId: number,
	trophies: number,
	level: number,
	display: string,
	user: string,
}

local readStore: OrderedDataStore? = nil
local writeStore: OrderedDataStore? = nil
local cached: { Row } = {}
local names: { [number]: { display: string, user: string } } = {}
-- userId -> the packed value this server last got into the store. A profile saves far more often than
-- its trophies change, and an unchanged rewrite still spends write budget.
local lastWritten: { [number]: number } = {}
-- The first fetch of a server's life is the slow one: a sorted read plus up to a hundred name lookups.
-- Until it lands there is no board, and "no board yet" has to reach the screen as something other than
-- an empty one, or an early open reads as "nobody is ranked".
local ready = false
-- The answer is a cached table, but building it per invoke is still work, and a client that asks in a
-- loop is a client that stopped asking on its own schedule.
local askLimit = RateLimit.New(1)

local function pushFor(player: Player)
	local store = writeStore
	if not store or player.UserId <= 0 then
		return -- a negative id is a bot's, never a rank; 0 is Studio's anonymous local player
	end
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return
	end
	local trophies = tonumber(DataService:Get(player, { "Ranked", "Trophies" })) or 0
	local season = tonumber(DataService:Get(player, { "Ranked", "Season" })) or 0
	-- A profile still stamped with an older season holds LAST season's trophies. Ranking those here
	-- would seed the new board with the old one before the player has raced a single placement.
	if season ~= RankConfig.Season or trophies < RankConfig.Board.MinTrophies then
		return
	end
	local level = tonumber(DataService:Get(player, "Level")) or 1
	local value = RankConfig.packBoardValue(trophies, level)
	if lastWritten[player.UserId] == value then
		return
	end
	local key = tostring(player.UserId)
	-- Trophies FALL, so this cannot be the UpdateAsync(max) the monotonic world boards use: a demotion
	-- has to be able to write the rank down.
	if pcall(function()
		store:SetAsync(key, value)
	end) then
		lastWritten[player.UserId] = value
	end
end

-- Display + @usernames for the ids on the board. Present players read off the Player object; the rest
-- are one batched web call, and a name once resolved is kept for the session.
local function cacheNames(ids: { number })
	local missing: { number } = {}
	for _, uid in ids do
		local present = Players:GetPlayerByUserId(uid)
		if present then
			names[uid] = { display = present.DisplayName, user = present.Name }
		elseif not names[uid] then
			table.insert(missing, uid)
		end
	end
	if #missing == 0 then
		return
	end
	local ok, infos = pcall(function()
		return UserService:GetUserInfosByUserIdsAsync(missing)
	end)
	if ok and infos then
		for _, info in infos do
			names[info.Id] = { display = info.DisplayName, user = info.Username }
		end
	end
end

local function fetch()
	local store = readStore
	if not store then
		return
	end
	local ok, pages = pcall(function()
		return store:GetSortedAsync(false, RankConfig.Board.TopN)
	end)
	-- A failed read leaves the last good top N up. Assigned unconditionally, one throttled fetch
	-- emptied the board for a whole refresh cycle.
	if not (ok and pages) then
		return
	end
	local rows: { Row } = {}
	local ids: { number } = {}
	for _, entry in pages:GetCurrentPage() do
		local uid = tonumber(entry.key)
		local trophies, level = RankConfig.unpackBoardValue(entry.value)
		if uid and uid > 0 and trophies >= RankConfig.Board.MinTrophies then
			table.insert(rows, { userId = uid, trophies = trophies, level = level, display = "", user = "" })
			table.insert(ids, uid)
		end
	end
	cacheNames(ids)
	for _, row in rows do
		local n = names[row.userId]
		row.display = if n then n.display else "Racer"
		row.user = if n then n.user else ""
	end
	cached = rows
	ready = true
	Log.printf("[RankBoard] season %d top %d", RankConfig.Season, #rows)
end

-- The cached top N, plus where the asker sits. `place` is nil for a player who is not ON the board,
-- which is what the screen needs to tell "unranked" from "101st".
function RankBoardService.snapshot(player: Player)
	local place: number? = nil
	for i, row in cached do
		if row.userId == player.UserId then
			place = i
			break
		end
	end
	return { season = RankConfig.Season, rows = cached, place = place, ready = ready }
end

function RankBoardService:Init()
	-- Studio READS the live board so a playtest sees the one every player sees, and WRITES to a copy:
	-- DataService already keeps Studio on its own profile store, so those trophies have no business on
	-- a real season's ladder. Same split the world leaderboards use.
	local function open(name: string): OrderedDataStore?
		local ok, store = pcall(function()
			return DataStoreService:GetOrderedDataStore(name)
		end)
		return if ok then store else nil
	end
	local name = RankConfig.boardStore()
	readStore = open(name)
	writeStore = if RunService:IsStudio() then open(name .. "_studio") else readStore
end

function RankBoardService:Start()
	if not RankConfig.Enabled then
		return -- no trophies are moving, so the season board has nothing to read or write
	end
	local DataService = Import("DataService")
	-- Mirrored on the profile's own save rather than PlayerRemoving: DataService ends the session
	-- before a PlayerRemoving listener here could read it, which would leave a leaver's final trophies
	-- unranked until they next came back. OnSave fires before every save, closing one included.
	DataService.ProfileLoaded:Connect(function(player: Player, profile)
		pushFor(player)
		profile.OnSave:Connect(function()
			pushFor(player)
		end)
	end)
	Players.PlayerRemoving:Connect(function(player)
		lastWritten[player.UserId] = nil
	end)

	Network.getRemoteFunction(RankBoardService.REMOTE).OnServerInvoke = function(player: Player)
		-- Cast: the vendored limiter types `source` as a string, and a Player is what it is handed here
		-- and at every other call site. It drops the reference itself when the player leaves.
		if not askLimit:CheckRate(player :: any) then
			return nil -- the caller keeps what it has; nil is not an empty board
		end
		return RankBoardService.snapshot(player)
	end

	task.spawn(function()
		while true do
			fetch()
			task.wait(RankConfig.Board.RefreshSeconds)
		end
	end)
	task.spawn(function()
		while true do
			task.wait(RankConfig.Board.PushSeconds)
			for _, player in Players:GetPlayers() do
				pushFor(player)
			end
		end
	end)
end

return RankBoardService
