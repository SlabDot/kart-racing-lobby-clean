--!strict
--@title: LobbySpawnService
--[[@description:
	Owns where players spawn in the lobby/hub. Points each player's RespawnLocation at the
	lobby spawn and pivots freshly-added characters onto it, so people land in the lobby
	instead of the world origin. Standalone + always-on: RoundService used to do this but now
	only runs on reserved match servers, and spawning isn't KartService's job. Training
	placement is left to TrainingService (skipped here while a player is InTraining).
]]

local Players = game:GetService("Players")

local LobbySpawnService = {}

local SPAWN_NAMES = { "LobbySpawnLocation", "SpawnLocation" }
local lobbySpawn: BasePart? = nil

local function findLobbySpawn(): BasePart?
	for _, name in SPAWN_NAMES do
		local inst = workspace:FindFirstChild(name, true)
		if inst and inst:IsA("BasePart") then
			return inst
		end
	end
	return nil
end

local function bind(player: Player)
	if lobbySpawn and lobbySpawn:IsA("SpawnLocation") then
		player.RespawnLocation = lobbySpawn
	end
	player.CharacterAdded:Connect(function(character)
		if not lobbySpawn then
			return
		end
		-- TrainingService owns placement for players in the training area; Match owns it for
		-- players in an instanced match (so an on-death respawn lands back on the track, not here).
		if player:GetAttribute("InTraining") then
			return
		end
		local matchId = player:GetAttribute("MatchId")
		if typeof(matchId) == "string" and matchId ~= "" then
			return
		end
		task.defer(function()
			if player.Character ~= character or not character.Parent then
				return
			end
			local root = character:FindFirstChild("HumanoidRootPart") or character:WaitForChild("HumanoidRootPart", 5)
			if root and character.Parent then
				character:PivotTo((lobbySpawn :: BasePart).CFrame + Vector3.new(0, 4, 0))
			end
		end)
	end)
end

function LobbySpawnService:Init()
	lobbySpawn = findLobbySpawn()
	if not lobbySpawn then
		warn("[LobbySpawnService] no LobbySpawnLocation/SpawnLocation in Workspace; players land at world origin")
	end
end

function LobbySpawnService:Start()
	Players.PlayerAdded:Connect(bind)
	for _, p in Players:GetPlayers() do
		bind(p)
	end
end

return LobbySpawnService
