--@title: DataService
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Server-side persistent player data on ProfileStore + Replica. Loads a
	Profile session per player, mirrors profile.Data to the owning client via
	Replica, and routes Get/Set/Increment/Update writes through it. Schema in
	the sibling DataTemplate; Leaderstats-listed fields mirror into a
	leaderstats Folder. Fires ProfileLoaded / ProfileReleased signals.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts

local ProfileStore = require(script.ProfileStore)
local Replica = require(script.ReplicaServer)
local DataTemplate = require(script.DataTemplate)
local Leaderstats = require(script.Leaderstats)
local Signal = require(Shared.Signal)

local function pathArray(path: {any} | string): {any}
	if type(path) == "string" then return { path } end
	return path
end

local function getByPath(root: any, path: {any}): any
	local t = root
	for i = 1, #path do
		if type(t) ~= "table" then return nil end
		t = t[path[i]]
		if t == nil then return nil end
	end
	return t
end

local function setByPath(root: any, path: {any}, value: any)
	local t = root
	for i = 1, #path - 1 do
		if type(t[path[i]]) ~= "table" then
			t[path[i]] = {}
		end
		t = t[path[i]]
	end
	t[path[#path]] = value
end

local function deepCopy(value: any): any
	if type(value) ~= "table" then return value end
	local out = {}
	for k, v in value do
		out[k] = deepCopy(v)
	end
	return out
end

local function typeToValueClass(v: any): string?
	local t = type(v)
	if t == "number" then return "NumberValue" end
	if t == "string" then return "StringValue" end
	if t == "boolean" then return "BoolValue" end
	return nil
end

-- Leaderstats entries are "Key" or { key, display } (display = board label when
-- it differs from the data key, e.g. Coins shown as "Volts").
local function leaderstatKeyDisplay(entry: any): (string, string)
	if type(entry) == "table" then
		return entry.key, entry.display or entry.key
	end
	return entry, entry
end

local leaderstatDisplayByKey: { [string]: string } = {}
for _, entry in Leaderstats do
	local key, display = leaderstatKeyDisplay(entry)
	leaderstatDisplayByKey[key] = display
end

local function buildLeaderstats(player: Player, profile: any)
	if #Leaderstats == 0 then return end
	if player:FindFirstChild("leaderstats") then return end

	local folder = Instance.new("Folder")
	folder.Name = "leaderstats"

	for _, entry in Leaderstats do
		local key, display = leaderstatKeyDisplay(entry)
		local v = profile.Data[key]
		local className = typeToValueClass(v)
		if not className then
			warn(`[DataService] Leaderstat "{key}" has unsupported type {typeof(v)}`)
			continue
		end
		local stat = Instance.new(className) :: any
		stat.Name = display
		stat.Value = v
		stat.Parent = folder
	end

	folder.Parent = player
end

-- Profile fields published as PLAYER ATTRIBUTES rather than leaderstats: every client can read them
-- for every player (overhead plate, queue cards, boards) without a remote, and without handing the
-- engine a stat to render in its own chrome — the leaderstats list is empty now, deliberately.
local PUBLIC_ATTRS = { "Level", "WinStreak" }

-- The boot's data-ready signal. This used to be "did a leaderstats folder appear", which stopped
-- working the moment that list went empty — and an empty list is deliberate (see Leaderstats.luau).
-- Set LAST, after the profile is in `profiles` and its fields are published, so a client that sees it
-- can read everything it gates on.
local READY_ATTR = "DataReady"

local function syncPublicAttrs(player: Player, profile: any)
	for _, key in PUBLIC_ATTRS do
		player:SetAttribute(key, profile.Data[key])
	end
end

local function updatePublicAttr(player: Player, path: {any}, value: any)
	if #path ~= 1 then return end
	if table.find(PUBLIC_ATTRS, path[1]) then
		player:SetAttribute(path[1], value)
	end
end

local function updateLeaderstat(player: Player, path: {any}, value: any)
	if #path ~= 1 then return end
	local display = leaderstatDisplayByKey[path[1]]
	if not display then return end
	local leaderstats = player:FindFirstChild("leaderstats")
	if not leaderstats then return end
	local stat = leaderstats:FindFirstChild(display)
	if stat and stat:IsA("ValueBase") then
		(stat :: any).Value = value
	end
end

local DataService = {}
DataService.ProfileLoaded = Signal.New()
DataService.ProfileReleased = Signal.New()

local playerStore: any = nil
local playerDataToken: any = nil
local profiles: { [Player]: any } = {}
local replicas: { [Player]: any } = {}

-- CROSS-SERVER PROFILE MESSAGING. One place builds the DataStore key, so a sender and a session can
-- never disagree about it.
local function profileKey(userId: number): string
	return `Player_{userId}`
end

-- kind -> handler. A message is `{ kind = "...", ... }`; anything else is dropped as malformed.
local messageHandlers: { [string]: (Player, any) -> () } = {}

local function destroyReplica(player: Player)
	local replica = replicas[player]
	if replica then
		replica:Destroy()
	end
	replicas[player] = nil
end

local function subscribeReplicaToPlayer(player: Player, replica: any)
	if Replica.ReadyPlayers[player] then
		replica:Subscribe(player)
		return
	end
	local conn: any = nil
	conn = Replica.NewReadyPlayer:Connect(function(readyPlayer: Player)
		if readyPlayer ~= player then return end
		if conn then
			conn:Disconnect()
			conn = nil
		end
		if replica:IsActive() and player.Parent == Players then
			replica:Subscribe(player)
		end
	end)
	replica.Maid:Add(function()
		if conn then
			conn:Disconnect()
			conn = nil
		end
	end)
end

local function onPlayerAdded(player: Player)
	local profile = playerStore:StartSessionAsync(profileKey(player.UserId), {
		Cancel = function()
			return player.Parent ~= Players
		end,
	})

	if profile == nil then
		warn(`[DataService] Failed to load profile for {player.Name}`)
		player:Kick("A data error occurred. Please rejoin.")
		return
	end

	profile:AddUserId(player.UserId)
	profile:Reconcile()

	profile.OnSessionEnd:Connect(function()
		destroyReplica(player)
		profiles[player] = nil
		DataService.ProfileReleased:Fire(player)
		if player.Parent == Players then
			player:Kick("A data error occurred. Please rejoin.")
		end
	end)

	if player.Parent ~= Players then
		profile:EndSession()
		return
	end

	profiles[player] = profile
	buildLeaderstats(player, profile)
	syncPublicAttrs(player, profile)

	local replica = Replica.New({
		Token = playerDataToken,
		Tags = { UserId = player.UserId },
		Data = profile.Data,
	})
	subscribeReplicaToPlayer(player, replica)
	replicas[player] = replica
	player:SetAttribute(READY_ATTR, true)
	replica.Maid:Add(function()
		if replicas[player] == replica then
			replicas[player] = nil
		end
	end)

	-- Registered AFTER the replica, so a handler can write through DataService the moment it fires.
	-- `processed()` is the ACK: call it and ProfileStore drops the message, skip it and the message is
	-- redelivered on the next session. So it is called only when a handler actually ran without
	-- erroring -- an unknown kind (a message sent by a newer build) is deliberately left unacked so a
	-- later deploy still delivers it, rather than being silently eaten now.
	profile:MessageHandler(function(message: any, processed: () -> ())
		if type(message) ~= "table" or type(message.kind) ~= "string" then
			warn(`[DataService] malformed profile message for {player.Name}; dropping`)
			processed()
			return
		end
		local handler = messageHandlers[message.kind]
		if not handler then
			warn(`[DataService] no handler for profile message {message.kind}; leaving it queued`)
			return
		end
		local ok, err = pcall(handler, player, message)
		if ok then
			processed()
		else
			warn(`[DataService] handler for {message.kind} errored, message stays queued: {err}`)
		end
	end)

	DataService.ProfileLoaded:Fire(player, profile)
end

local function onPlayerRemoving(player: Player)
	local profile = profiles[player]
	if profile then
		profile:EndSession()
	end
end

-- Handle a kind of profile message. Register at Init, before anyone can send one -- a message that
-- arrives with no handler stays queued rather than being delivered to nothing.
function DataService:OnMessage(kind: string, handler: (Player, any) -> ())
	if messageHandlers[kind] then
		warn(`[DataService] OnMessage({kind}) registered twice; the later handler wins`)
	end
	messageHandlers[kind] = handler
end

-- Send `message` to a user's PROFILE, wherever they are: this server, another server, or offline. It
-- is queued on the profile and delivered when a session next holds it, so unlike a remote or
-- MessagingService it survives the recipient being away. YIELDS, and returns false if the write
-- failed -- a caller that owes something must treat false as "not delivered" and retry.
--
-- `message` must be JSON-acceptable and carry a `kind` matching an OnMessage registration.
function DataService:SendMessage(userId: number, message: any): boolean
	if type(message) ~= "table" or type(message.kind) ~= "string" then
		warn("[DataService] SendMessage needs a table with a string `kind`")
		return false
	end
	if not playerStore then
		return false
	end
	local ok, result = pcall(function()
		return playerStore:MessageAsync(profileKey(userId), message)
	end)
	if not ok then
		warn(`[DataService] SendMessage to {userId} failed: {result}`)
		return false
	end
	return result == true
end

function DataService:Init()
	playerDataToken = Replica.Token("PlayerData")
	playerStore = ProfileStore.New(if RunService:IsStudio() then "Test" else "Final", DataTemplate)
end

function DataService:Start()
	for _, p in Players:GetPlayers() do
		task.spawn(onPlayerAdded, p)
	end
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(onPlayerRemoving)

	game:BindToClose(function()
		for _, profile in profiles do
			task.spawn(function()
				profile:EndSession()
			end)
		end
		-- BindToClose must YIELD until the final saves land — returning early lets
		-- the shutdown cut EndSession's async DataStore writes short and lose the
		-- last session's progress. OnSessionEnd clears profiles[player], so wait
		-- for the table to drain (bounded under Roblox's ~30s shutdown budget).
		local deadline = os.clock() + 25
		while next(profiles) ~= nil and os.clock() < deadline do
			task.wait(0.2)
		end
	end)
end

-- The starting profile, for code that must render SOMETHING for a player whose data it can't read
-- (a leaderboard entry with no saved profile). Read-only: it is the live template every profile is
-- reconciled against, so writing to it rewrites everyone's defaults.
function DataService:Defaults(): any
	return DataTemplate
end

-- Reset a LIVE profile back to DataTemplate, top-level key by top-level key, so every write goes out
-- over the replica and the client rebuilds from defaults without rejoining. Keys named in `keep` are
-- left untouched (purchases, staff rank — see the admin /wipe).
--
-- Deliberately not ProfileStore:RemoveAsync: the session that owns the key is still running and would
-- save the old table straight back over the hole.
function DataService:Wipe(player: Player, keep: { [string]: true }?): boolean
	local profile = profiles[player]
	if not profile then return false end
	local fresh = deepCopy(DataTemplate)
	for key in profile.Data do
		if fresh[key] == nil and not (keep and keep[key]) then
			self:Set(player, { key }, nil)
		end
	end
	for key, value in fresh do
		if not (keep and keep[key]) then
			self:Set(player, { key }, value)
		end
	end
	syncPublicAttrs(player, profile)
	return true
end

function DataService:GetProfile(player: Player): any
	return profiles[player]
end

-- Read-only snapshot of a player who is NOT in this server (a leaderboard entry whose profile card
-- someone opened). YIELDS on a DataStore round-trip, and starts no session — the owning server keeps
-- writing underneath it, so treat the result as a stale copy and never write it back. nil = no such
-- profile, or the read failed.
-- Returns (data, reachable). The SECOND value separates "this account has never played" from "the
-- DataStore did not answer" -- both of which come back as nil data, and only one of which means a
-- zeroed card is the truth. Callers that only take the first return are unaffected.
function DataService:PeekAsync(userId: number): (any?, boolean)
	local ok, profile = pcall(function()
		return playerStore:GetAsync(`Player_{userId}`)
	end)
	return (if ok and profile then profile.Data else nil), ok
end

-- Walks a profile's saved versions NEWEST-FIRST (DataStore keeps 30 days) and overwrites the live
-- key with the first one `accept` approves. View-mode SetAsync removes any session lock, so a player
-- online at the time goes through ProfileStore's standard overwrite path (session ends, they rejoin
-- onto the restored data). Returns false when no version within the window is acceptable. YIELDS.
function DataService:RollbackAsync(userId: number, accept: (data: any) -> boolean): boolean
	local query = playerStore:VersionQuery(profileKey(userId), Enum.SortDirection.Descending)
	while true do
		local profile = query:NextAsync()
		if not profile then
			return false
		end
		if type(profile.Data) == "table" and accept(profile.Data) then
			profile:SetAsync()
			return true
		end
	end
end

function DataService:Get(player: Player, path: {any} | string): any
	local profile = profiles[player]
	if not profile then return nil end
	return getByPath(profile.Data, pathArray(path))
end

function DataService:Set(player: Player, path: {any} | string, value: any)
	local profile = profiles[player]
	if not profile then return end
	local p = pathArray(path)
	local replica = replicas[player]
	if replica then
		replica:Set(p, value)
	else
		setByPath(profile.Data, p, value)
	end
	updateLeaderstat(player, p, value)
	updatePublicAttr(player, p, value)
end

function DataService:Increment(player: Player, path: {any} | string, amount: number)
	local profile = profiles[player]
	if not profile then return end
	local p = pathArray(path)
	local current = getByPath(profile.Data, p)
	local new = (tonumber(current) or 0) + amount
	local replica = replicas[player]
	if replica then
		replica:Set(p, new)
	else
		setByPath(profile.Data, p, new)
	end
	updateLeaderstat(player, p, new)
	updatePublicAttr(player, p, new)
end

function DataService:Update(player: Player, path: {any} | string, updater: (any) -> any)
	local profile = profiles[player]
	if not profile then return end
	local p = pathArray(path)
	local new = updater(getByPath(profile.Data, p))
	local replica = replicas[player]
	if replica then
		replica:Set(p, new)
	else
		setByPath(profile.Data, p, new)
	end
	updateLeaderstat(player, p, new)
	updatePublicAttr(player, p, new)
end

return DataService
