--@title: ServerInit
--@author: wharkk
--@date: 04/22/26
--[[@description:
    Server entry point. Hands ServerScriptService.Services to the
    ModuleLoader which requires every child, calls :Init() on each,
    then :Start() on each (two sequential phases).

    Add new services by dropping a ModuleScript under
    ServerScriptService.Services, add :Init()/:Start() 
    and you're good to go!
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local RunService = game:GetService("RunService")

local ModuleLoader = require(ReplicatedStorage.ModuleLoader)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)

-- The round/map/match services only matter on a reserved match server in the configured match
-- place. The lobby place (MatchmakingConfig not pointed here) skips Init/Start for anything
-- attributed MatchOnly — they stay require()-able (so AbilityService:LapService and
-- LobbyQueueService:MatchService still work), they just never run their round loops here.
-- Mirrors MatchService:ShouldRunRaceLoop.
-- A match server is ONLY a reserved instance the lobby queue teleported a party into (PrivateServerId
-- set, no owner). A NORMAL join — the public lobby OR any Studio session — is the lobby/hub and is never
-- auto-placed into a match; matches are tested in-lobby via /matchmaking, and the reserved-server flow
-- only runs on a published live place (Studio can't ReserveServer).
local reservedMatch = not RunService:IsStudio() and game.PrivateServerId ~= "" and game.PrivateServerOwnerId == 0
local isMatchServer = MatchmakingConfig.IsMatchPlace() and reservedMatch
-- A reserved server we DIDN'T recognise as the match place is a PlaceId misconfiguration: a party was
-- teleported here, every MatchOnly service is about to be skipped, and the round loop will never
-- start. Without this the players just arrive in an empty world and nothing is logged on either end.
if reservedMatch and not MatchmakingConfig.IsMatchPlace() then
	warn(string.format("[ServerInit] reserved server on place %d, but MatchmakingConfig.MatchPlaceId is %s — the round loop will NOT run here. Point MatchPlaceId at this place.",
		game.PlaceId, tostring(MatchmakingConfig.MatchPlaceId)))
end
if not isMatchServer then
	for _, m in ServerScriptService.Services:GetDescendants() do
		if m:IsA("ModuleScript") and m:GetAttribute("MatchOnly") then
			m:SetAttribute("IgnoreLoader", true)
		end
	end
end

ModuleLoader.Start(ServerScriptService.Services)