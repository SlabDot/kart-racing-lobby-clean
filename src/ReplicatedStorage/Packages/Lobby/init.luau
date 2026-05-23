--!nonstrict
-- Lobby: single-require facade for the lobby/matchmaking stack.
--
-- Layout (see ARCHITECTURE.md):
--   Lobby/init.luau              (this file — the only thing consumers require)
--   Lobby/Match/
--     Queue.luau                 server-side N-player queue + countdown + launch
--     Reserve.luau               TeleportService wrapper (ReserveServer + retry)
--     Matchmaking.luau           pad-based variant (stand on pad → reserve → teleport)
--     Party.luau                 invite / accept / leader-teleport-everyone
--   Lobby/Vote.luau              map / mode voting with countdown + UI
--   Lobby/Spectate.luau          dead-player camera follow (server+client gated)
--   Lobby/Cosmetics.luau         registry + equip/preview of accessories
--   Lobby/LeaderboardBoard.luau  persisted top-N OrderedDataStore board
--
-- Typical server boot:
--
-- local Lobby = require(ReplicatedStorage.Packages.Lobby)
--
-- Lobby.init({
--   queues = {
--     Ranked = { maxPlayers = 8, minPlayers = 4, countdownSecs = 15, placeId = 12345 },
--   },
--   party    = true,    -- wire default party remote
--   spectate = true,    -- wire spectate remotes (server side)
--   wireJoinRemote = true,  -- expose a default "Queue" RemoteEvent for clients
-- })
--
-- Lobby.Queue.Joined:Connect(function(name, player, count) ... end)
-- Lobby.Queue.Launched:Connect(function(name, players) ... end)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Self     = Packages.Lobby
local Net      = require(Packages.Net)

local Queue            = require(Self.Match.Queue)
local Reserve          = require(Self.Match.Reserve)
local Matchmaking      = require(Self.Match.Matchmaking)
local Party            = require(Self.Match.Party)
local PartyLobby       = require(Self.PartyLobby)
local Vote             = require(Self.Vote)
local Spectate         = require(Self.Spectate)
local Cosmetics        = require(Self.Cosmetics)
local LeaderboardBoard = require(Self.LeaderboardBoard)

local Lobby = {
	Queue            = Queue,
	Reserve          = Reserve,
	Matchmaking      = Matchmaking,
	Party            = Party,
	PartyLobby       = PartyLobby,
	Vote             = Vote,
	Spectate         = Spectate,
	Cosmetics        = Cosmetics,
	LeaderboardBoard = LeaderboardBoard,
}

local _booted = false

function Lobby.init(cfg)
	cfg = cfg or {}
	local isServer = RunService:IsServer()

	if cfg.queues and isServer then
		for name, qcfg in pairs(cfg.queues) do
			Queue.create(name, qcfg)
		end
	end

	if cfg.party and isServer then
		Party.start()
	end

	if cfg.partyLobby and isServer then
		-- cfg.partyLobby may be `true` or `{ onLaunch = function(members) ... end }`
		local plCfg = type(cfg.partyLobby) == "table" and cfg.partyLobby or {}
		PartyLobby.start(plCfg)
	end

	if cfg.spectate then
		Spectate.start()  -- gates server/client itself
	end

	if cfg.wireJoinRemote and isServer then
		-- Default queue join/leave remote so callers don't roll their own.
		local Remotes = Net.Define("LobbyQueue", { Action = "RE" })
		Remotes.Action.OnServerEvent:Connect(function(player, verb, queueName)
			if typeof(queueName) ~= "string" then return end
			if verb == "join" then Queue.join(queueName, player)
			elseif verb == "leave" then Queue.leave(queueName, player)
			end
		end)
	end

	_booted = true
end

function Lobby.isReady(): boolean
	return _booted
end

-- Convenience: most calls callers want at the top level.
function Lobby.join(queueName: string, player: Player)
	return Queue.join(queueName, player)
end

function Lobby.leave(queueName: string, player: Player)
	return Queue.leave(queueName, player)
end

return Lobby
