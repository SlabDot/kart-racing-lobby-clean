--!strict
--@title: CharacterResetController
--[[@description:
	Client half of PlayerReset. Ability visuals — Giant/Mini scale, cloak transparency, emitter
	enables — are applied per-client, so the server can't undo them; it broadcasts ResetCharacterFX
	with a userId and each client restores its own view of that player via BodyRestore.

	Runs for EVERY player, not just the local one: the effect you need cleared is usually one someone
	else's ability put on you, and every client rendered it independently.

	Also reaps the Lobby scene's transient VFX on a zone change. Match scenes are swept wholesale by
	MatchScene.destroyScene, but it deliberately refuses to destroy the Lobby scene — so an ability
	rig whose own teardown was interrupted (a kart despawned mid-cast in training) has nothing to
	collect it, and they accumulate for the session.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Scripts = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Scripts:WaitForChild("Network"))
local MatchScene = require(Scripts:WaitForChild("MatchScene"))
local Zones = require(Scripts:WaitForChild("Zones"))
local Util = Scripts:WaitForChild("Abilities"):WaitForChild("Util")
local BodyRestore = require(Util:WaitForChild("BodyRestore"))
local Karts = require(Util:WaitForChild("Karts"))
local PlayerState = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("PlayerState"))

local CharacterResetController = {}

local RESET_REMOTE = "ResetCharacterFX"

local function resetUser(userId: any)
	if typeof(userId) ~= "number" then
		return
	end
	local player = Players:GetPlayerByUserId(userId)
	if player and player.Character then
		BodyRestore.restore(player.Character)
	end
	local kart = Karts.findByOwner(userId)
	if kart then
		BodyRestore.restore(kart)
	end
end

-- Lobby and training players share this folder (both have an empty MatchId), so a sweep can cut short
-- another player's still-running ability rig — seconds of it, not a frame. Cosmetic only, and bounded
-- because Changed fires solely on a real zone transition, but don't call this from anywhere that runs
-- while settled in a zone.
local function sweepLobbyVfx()
	local folder = MatchScene.subFolder(MatchScene.LOBBY_SCENE, "VFX")
	if not folder then
		return
	end
	for _, child in folder:GetChildren() do
		child:Destroy()
	end
end

function CharacterResetController:Init()
	Network.OnClientEvent(RESET_REMOTE):Connect(resetUser)
	-- Karting boundary only: Queue flips every time someone steps on or off a matchmaking pad, and
	-- sweeping on that would cut other players' ability rigs short constantly.
	PlayerState.Changed:Connect(function(zone, previous)
		if Zones.isKarting(zone) ~= Zones.isKarting(previous) then
			sweepLobbyVfx()
		end
	end)
end

return CharacterResetController
