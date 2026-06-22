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

-- The round/map/match services only matter on a reserved match server. On the hub/lobby (and
-- in Studio without a race loop) skip Init/Start for anything attributed MatchOnly — they stay
-- require()-able (so AbilityService:LapService and LobbyQueueService:MatchService still work),
-- they just don't run their round loops here. Mirrors MatchService:ShouldRunRaceLoop.
local isStudio = RunService:IsStudio()
local studioRace = workspace:GetAttribute("StudioRaceLoop") == true
local reservedMatch = not isStudio and game.PrivateServerId ~= "" and game.PrivateServerOwnerId == 0
local isMatchServer = reservedMatch or (isStudio and studioRace)
if not isMatchServer then
	for _, m in ServerScriptService.Services:GetDescendants() do
		if m:IsA("ModuleScript") and m:GetAttribute("MatchOnly") then
			m:SetAttribute("IgnoreLoader", true)
		end
	end
end

ModuleLoader.Start(ServerScriptService.Services)