--!nonstrict
-- Lobby/PartyLobby: leader-driven party lobby with size choice + countdown.
--
-- Rules:
--   * First player to "host" becomes party leader.
--   * Leader picks lobby size in [1, MAX_SIZE]. Default MAX_SIZE = 4.
--   * On host: 30s countdown begins (NORMAL_SECS).
--   * Leader has Start button: instant-launches at any time.
--   * If member count reaches the chosen size, countdown clamps to 5s (FULL_SECS).
--   * Server-only authoritative state, replicated to clients via the "PartyLobby"
--     Net namespace (Action RemoteEvent + State RemoteEvent broadcast + GetState RF).
--
-- Listeners can also subscribe to Signals server-side (see below).
--
-- PartyLobby.start({ onLaunch = function(members) ... end })
-- PartyLobby.host(player, size?)         -> id, err?
-- PartyLobby.join(player, id)            -> ok, err?
-- PartyLobby.leave(player)
-- PartyLobby.setSize(leader, size)       -- only leader
-- PartyLobby.startNow(leader)            -- only leader
-- PartyLobby.kick(leader, member)        -- only leader
-- PartyLobby.get(player)                 -> { id, leader, members, size, phase, secsLeft }
-- PartyLobby.list()                      -> { state, ... }

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Net      = require(Packages.Net)
local Signal   = require(Packages.Signal)

assert(RunService:IsServer(), "Lobby.PartyLobby is server-only")

local MAX_SIZE     = 4
local MIN_SIZE     = 1
local NORMAL_SECS  = 30
local FULL_SECS    = 5

local PartyLobby = {}
PartyLobby.Created        = Signal.new()  -- (id, leader)
PartyLobby.MemberJoined   = Signal.new()  -- (id, player)
PartyLobby.MemberLeft     = Signal.new()  -- (id, player)
PartyLobby.SizeChanged    = Signal.new()  -- (id, size)
PartyLobby.LeaderChanged  = Signal.new()  -- (id, leader)
PartyLobby.CountdownTick  = Signal.new()  -- (id, secsLeft)
PartyLobby.Launched       = Signal.new()  -- (id, members)
PartyLobby.Destroyed      = Signal.new()  -- (id)

local lobbies   = {}  -- [id] = state
local lobbyOf   = {}  -- [player] = id
local nextId    = 0
local _onLaunch = nil
local _started  = false
local _conns    = {}

local Remotes  -- defined in start()

local function newId(): string
	nextId += 1
	return "lb" .. nextId
end

local function snapshot(L)
	local members = {}
	for _, p in ipairs(L.members) do table.insert(members, p) end
	local secsLeft = nil
	if L.phase == "counting" and L.endsAt then
		secsLeft = math.max(0, math.ceil(L.endsAt - os.clock()))
	end
	return {
		id       = L.id,
		leader   = L.leader,
		members  = members,
		size     = L.size,
		phase    = L.phase,
		secsLeft = secsLeft,
	}
end

local function broadcast(L)
	if not Remotes then return end
	local snap = snapshot(L)
	for _, m in ipairs(L.members) do
		Remotes.State:FireClient(m, snap)
	end
end

local function destroy(L)
	if L.phase == "destroyed" then return end
	L.phase = "destroyed"
	lobbies[L.id] = nil
	for _, m in ipairs(L.members) do
		if lobbyOf[m] == L.id then lobbyOf[m] = nil end
		if Remotes then Remotes.State:FireClient(m, nil) end
	end
	PartyLobby.Destroyed:Fire(L.id)
end

local maybeShortenForFull

local function startCountdown(L)
	L.phase  = "counting"
	L.endsAt = os.clock() + NORMAL_SECS
	maybeShortenForFull(L)

	L.thread = task.spawn(function()
		while L.phase == "counting" do
			local left = math.max(0, math.ceil(L.endsAt - os.clock()))
			PartyLobby.CountdownTick:Fire(L.id, left)
			broadcast(L)
			if left <= 0 then break end
			task.wait(1)
		end
		if L.phase ~= "counting" then return end
		-- launch
		L.phase = "launching"
		broadcast(L)
		local membersSnap = {}
		for _, p in ipairs(L.members) do table.insert(membersSnap, p) end
		PartyLobby.Launched:Fire(L.id, membersSnap)
		if _onLaunch then
			local ok, err = pcall(_onLaunch, membersSnap)
			if not ok then warn("[PartyLobby] onLaunch error: " .. tostring(err)) end
		end
		destroy(L)
	end)
end

maybeShortenForFull = function(L)
	if L.phase ~= "counting" then return end
	if #L.members < L.size then return end
	local fastEnd = os.clock() + FULL_SECS
	if fastEnd < L.endsAt then
		L.endsAt = fastEnd
	end
end

function PartyLobby.host(player: Player, size: number?): (string?, string?)
	if player.Parent ~= Players then return nil, "player not in server" end
	if lobbyOf[player] then return nil, "already in a lobby" end
	local s = math.clamp(math.floor(size or MAX_SIZE), MIN_SIZE, MAX_SIZE)
	local id = newId()
	local L = {
		id      = id,
		leader  = player,
		members = { player },
		size    = s,
		phase   = "waiting",
		endsAt  = nil,
		thread  = nil,
	}
	lobbies[id]    = L
	lobbyOf[player] = id
	PartyLobby.Created:Fire(id, player)
	PartyLobby.MemberJoined:Fire(id, player)
	startCountdown(L)
	broadcast(L)
	return id
end

function PartyLobby.join(player: Player, id: string): (boolean, string?)
	if player.Parent ~= Players then return false, "player not in server" end
	if lobbyOf[player] then return false, "already in a lobby" end
	local L = lobbies[id]; if not L then return false, "unknown lobby" end
	if L.phase ~= "waiting" and L.phase ~= "counting" then return false, "lobby not joinable" end
	if #L.members >= L.size then return false, "lobby full" end
	table.insert(L.members, player)
	lobbyOf[player] = id
	PartyLobby.MemberJoined:Fire(id, player)
	maybeShortenForFull(L)
	broadcast(L)
	return true
end

function PartyLobby.leave(player: Player)
	local id = lobbyOf[player]; if not id then return end
	local L = lobbies[id]; if not L then lobbyOf[player] = nil; return end
	for i, m in ipairs(L.members) do
		if m == player then table.remove(L.members, i); break end
	end
	lobbyOf[player] = nil
	if Remotes then Remotes.State:FireClient(player, nil) end
	PartyLobby.MemberLeft:Fire(id, player)

	if #L.members == 0 then
		if L.thread then pcall(task.cancel, L.thread) end
		destroy(L)
		return
	end

	if L.leader == player then
		L.leader = L.members[1]
		PartyLobby.LeaderChanged:Fire(id, L.leader)
	end
	broadcast(L)
end

function PartyLobby.setSize(leader: Player, size: number): (boolean, string?)
	local id = lobbyOf[leader]; if not id then return false, "not in a lobby" end
	local L = lobbies[id]
	if L.leader ~= leader then return false, "not leader" end
	if L.phase == "launching" or L.phase == "destroyed" then return false, "too late" end
	local s = math.clamp(math.floor(size), MIN_SIZE, MAX_SIZE)
	if s < #L.members then return false, "size below current member count" end
	L.size = s
	PartyLobby.SizeChanged:Fire(id, s)
	maybeShortenForFull(L)
	broadcast(L)
	return true
end

function PartyLobby.startNow(leader: Player): (boolean, string?)
	local id = lobbyOf[leader]; if not id then return false, "not in a lobby" end
	local L = lobbies[id]
	if L.leader ~= leader then return false, "not leader" end
	if L.phase ~= "counting" and L.phase ~= "waiting" then return false, "too late" end
	L.endsAt = os.clock()
	if L.phase == "waiting" then startCountdown(L) end
	return true
end

function PartyLobby.kick(leader: Player, member: Player): (boolean, string?)
	local id = lobbyOf[leader]; if not id then return false, "not in a lobby" end
	local L = lobbies[id]
	if L.leader ~= leader then return false, "not leader" end
	if leader == member then return false, "cannot kick self" end
	if lobbyOf[member] ~= id then return false, "not in this lobby" end
	PartyLobby.leave(member)
	return true
end

function PartyLobby.get(player: Player)
	local id = lobbyOf[player]; if not id then return nil end
	local L = lobbies[id]; if not L then return nil end
	return snapshot(L)
end

function PartyLobby.list()
	local out = {}
	for _, L in pairs(lobbies) do table.insert(out, snapshot(L)) end
	return out
end

function PartyLobby.start(cfg)
	if _started then return end
	_started = true
	cfg = cfg or {}
	_onLaunch = cfg.onLaunch

	Remotes = Net.Define("PartyLobby", {
		Action   = "RE",  -- client → server
		State    = "RE",  -- server → client (snapshot or nil)
		Lobbies  = "RF",  -- client requests open-lobby list
		GetState = "RF",  -- client requests its own current state
	})

	Remotes.Lobbies.OnServerInvoke = function()
		local out = {}
		for _, L in pairs(lobbies) do
			if L.phase == "waiting" or L.phase == "counting" then
				table.insert(out, {
					id      = L.id,
					leader  = L.leader and L.leader.Name or "?",
					count   = #L.members,
					size    = L.size,
					phase   = L.phase,
				})
			end
		end
		return out
	end

	Remotes.GetState.OnServerInvoke = function(player)
		local id = lobbyOf[player]; if not id then return nil end
		return snapshot(lobbies[id])
	end

	table.insert(_conns, Remotes.Action.OnServerEvent:Connect(function(player, verb, a)
		if verb == "host" then
			local size = (typeof(a) == "number") and a or nil
			PartyLobby.host(player, size)
		elseif verb == "join" and typeof(a) == "string" then
			PartyLobby.join(player, a)
		elseif verb == "leave" then
			PartyLobby.leave(player)
		elseif verb == "setSize" and typeof(a) == "number" then
			PartyLobby.setSize(player, a)
		elseif verb == "start" then
			PartyLobby.startNow(player)
		elseif verb == "kick" and typeof(a) == "Instance" and a:IsA("Player") then
			PartyLobby.kick(player, a)
		end
	end))

	table.insert(_conns, Players.PlayerRemoving:Connect(function(p)
		PartyLobby.leave(p)
	end))
end

function PartyLobby.stop()
	for _, c in ipairs(_conns) do c:Disconnect() end
	table.clear(_conns)
	for _, L in pairs(lobbies) do destroy(L) end
	_started = false
end

PartyLobby.MAX_SIZE    = MAX_SIZE
PartyLobby.MIN_SIZE    = MIN_SIZE
PartyLobby.NORMAL_SECS = NORMAL_SECS
PartyLobby.FULL_SECS   = FULL_SECS

return PartyLobby
