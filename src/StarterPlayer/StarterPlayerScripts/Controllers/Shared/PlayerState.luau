--@title: PlayerState
--[[@description:
	Single source of truth for the LOCAL player's game zone — Lobby / Training / Match — derived from
	the server-authoritative player attributes (InTraining, MatchId). Lifecycle-free; require on
	demand. Any client feature gates on it instead of re-reading attributes:

	  PlayerState.get()            -- current zone (PlayerState.Zone.*)
	  PlayerState.isLobby()        -- + isTraining() / isMatch()
	  PlayerState.Changed          -- signal, fires (newZone, oldZone) on a transition
	  PlayerState.observe(fn)      -- fn(zone) now + on every change; returns a disconnect fn

	UIController drives the lobby-chrome contexts off this; PlayerProfileController gates its
	lobby-only view-profile on it. Add zones here (not in each feature) if the game grows more.
]]

local Players = game:GetService("Players")

local PlayerState = {}

PlayerState.Zone = table.freeze({
	Lobby = "Lobby",
	Training = "Training",
	Match = "Match",
})

local player = Players.LocalPlayer

local changed = Instance.new("BindableEvent")
PlayerState.Changed = changed.Event

local current: string = PlayerState.Zone.Lobby

local function compute(): string
	if player:GetAttribute("InTraining") == true then
		return PlayerState.Zone.Training
	end
	local matchId = player:GetAttribute("MatchId")
	if typeof(matchId) == "string" and matchId ~= "" then
		return PlayerState.Zone.Match
	end
	return PlayerState.Zone.Lobby
end

local function refresh()
	local zone = compute()
	if zone ~= current then
		local previous = current
		current = zone
		changed:Fire(zone, previous)
	end
end

function PlayerState.get(): string
	return current
end

function PlayerState.isLobby(): boolean
	return current == PlayerState.Zone.Lobby
end

function PlayerState.isTraining(): boolean
	return current == PlayerState.Zone.Training
end

function PlayerState.isMatch(): boolean
	return current == PlayerState.Zone.Match
end

-- Fire `fn` with the current zone immediately, then on every change. Returns a disconnect fn.
function PlayerState.observe(fn: (zone: string) -> ()): () -> ()
	local conn = PlayerState.Changed:Connect(fn)
	fn(current)
	return function()
		conn:Disconnect()
	end
end

player:GetAttributeChangedSignal("InTraining"):Connect(refresh)
player:GetAttributeChangedSignal("MatchId"):Connect(refresh)
current = compute()

return PlayerState
