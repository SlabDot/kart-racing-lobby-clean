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

-- Small lift off the spawn marker so the pivot clears the pad's surface. The marker is authored just
-- above the lobby floor, so a modest offset is all that's needed (a larger one can overshoot onto a
-- low ceiling).
local LOBBY_LIFT = 1

-- Where to pivot a character to land on the lobby spawn: the marker's CFrame lifted by LOBBY_LIFT.
-- nil when there's no spawn at all.
local function lobbyLandingCFrame(): CFrame?
	local spawn = lobbySpawn or findLobbySpawn()
	if not spawn then
		return nil
	end
	return spawn.CFrame + Vector3.new(0, LOBBY_LIFT, 0)
end

-- No-respawn invariant: the client UI caches its ScreenGuis assuming the character loads once and never
-- reloads, so a death that fired Roblox's auto-respawn (CharacterAutoLoads is on) would silently break
-- every HUD. Keep the lobby avatar unkillable so a stray kill part / fall can never respawn it. (Kart
-- gameplay/effects run on the kart, not this avatar, so it has no reason to take damage.)
local function keepAlive(character: Model)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return
	end
	humanoid.BreakJointsOnDeath = false
	humanoid.HealthChanged:Connect(function(health)
		if health < humanoid.MaxHealth then
			humanoid.Health = humanoid.MaxHealth
		end
	end)
end

local function bind(player: Player)
	if lobbySpawn and lobbySpawn:IsA("SpawnLocation") then
		player.RespawnLocation = lobbySpawn
	end
	player.CharacterAdded:Connect(function(character)
		keepAlive(character)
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
			local landing = lobbyLandingCFrame()
			if root and character.Parent and landing then
				character:PivotTo(landing)
			end
		end)
	end)
	if player.Character then
		keepAlive(player.Character)
	end
end

-- Ability attributes stamped on the CHARACTER (not the kart, which is destroyed on despawn):
-- Scale util's persisted originals and Invisibility's per-part original transparency. Cleared
-- here so a player who leaves mid-Mini/Giant or mid-cloak doesn't carry it into the lobby.
local SCALE_ORIG_ATTR = "Kart_OrigScale"
local SCALE_TOKEN_ATTR = "Kart_ScaleToken"
local INVIS_ORIG_ATTR = "Invisibility_Orig"

-- In-place reset back to the lobby, shared by every training/match -> lobby path. Deliberately does NOT
-- reload the character: it loads once on join and never respawns in normal play, so the client UI
-- controllers cache their ScreenGuis by instance -- a LoadCharacter would re-copy those GUIs out from
-- under them and break every one. Instead we undo the character-attached carryover in place: unseat,
-- stop leftover ability/emote animations, restore Mini/Giant scale + cloak transparency, zero momentum,
-- then pivot onto the lobby spawn. Callers should have despawned the player's kart first.
function LobbySpawnService.returnToLobby(player: Player)
	if not player.Parent then
		return
	end
	player:SetAttribute("InTraining", nil)
	if player:GetAttribute("MatchId") ~= nil then
		player:SetAttribute("MatchId", "")
	end
	if player:GetAttribute("ViewMatchId") ~= nil then
		player:SetAttribute("ViewMatchId", "")
	end

	local character = player.Character
	if not character then
		return
	end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.Sit = false
		-- Stop any ability/emote track still playing on the rider so it doesn't loop in the lobby.
		local animator = humanoid:FindFirstChildOfClass("Animator")
		if animator then
			for _, track in animator:GetPlayingAnimationTracks() do
				track:Stop(0)
			end
		end
	end

	-- Restore a stuck Mini/Giant scale (the ability's own restore may have been superseded).
	local origScale = character:GetAttribute(SCALE_ORIG_ATTR)
	if typeof(origScale) == "number" then
		pcall(function()
			character:ScaleTo(origScale)
		end)
		character:SetAttribute(SCALE_ORIG_ATTR, nil)
		character:SetAttribute(SCALE_TOKEN_ATTR, nil)
	end

	-- Restore any cloak fade left on the rider.
	for _, d in character:GetDescendants() do
		local orig = d:GetAttribute(INVIS_ORIG_ATTR)
		if typeof(orig) == "number" then
			if d:IsA("BasePart") or d:IsA("Decal") then
				(d :: any).Transparency = orig
			end
			d:SetAttribute(INVIS_ORIG_ATTR, nil)
		end
	end

	local root = character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		root.AssemblyLinearVelocity = Vector3.zero
	end

	-- Defer the pivot a frame: the kart unmount/weld teardown from the caller's despawn settles
	-- next frame, and pivoting in the same one gets stomped (character stays in training/match).
	task.delay(0.1, function()
		if player.Character ~= character or not character.Parent then
			return
		end
		local landing = lobbyLandingCFrame()
		if not landing then
			return
		end
		if root and root.Parent then
			root.AssemblyLinearVelocity = Vector3.zero
		end
		character:PivotTo(landing)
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
