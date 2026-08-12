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
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Zones = require(Shared:WaitForChild("Zones"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local PlayerReset = require(script.Parent:WaitForChild("PlayerReset"))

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

-- The authored spawn marker faces away from the lobby, so land players turned around from it.
local SPAWN_YAW = CFrame.Angles(0, math.pi, 0)

-- Where to pivot a character to land on the lobby spawn: the marker's CFrame lifted by LOBBY_LIFT.
-- nil when there's no spawn at all.
local function lobbyLandingCFrame(): CFrame?
	local spawn = lobbySpawn or findLobbySpawn()
	if not spawn then
		return nil
	end
	return (spawn.CFrame * SPAWN_YAW) + Vector3.new(0, LOBBY_LIFT, 0)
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
		if player:GetAttribute(Zones.TRAINING_ATTR) then
			return
		end
		local matchId = player:GetAttribute(MatchLayer.KART_ATTR)
		if MatchLayer.isMatch(matchId) then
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

-- Seconds between the landing pivot and each re-assert of it.
local REASSERT_DELAYS = { 0.4, 0.8 }
-- A re-assert is only for a pivot that did NOT take, and one that didn't leaves the character back
-- where the kart was -- training is ~1900 studs from the lobby spawn, a match arena ~100k. Inside
-- this radius the landing worked and any drift is the player WALKING, so re-pivoting them is a
-- second teleport they didn't ask for. 35 studs/s over the 1.3s window is ~46 studs, well clear.
local REASSERT_RADIUS = 250

-- One landing attempt. False = the character went away under us (the caller stops re-asserting).
local function place(player: Player, character: Model, root: BasePart?, landing: CFrame): boolean
	if player.Character ~= character or not character.Parent then
		return false
	end
	if root and root.Parent then
		root.AssemblyLinearVelocity = Vector3.zero
	end
	character:PivotTo(landing)
	return true
end

-- Ability attributes stamped on the CHARACTER (not the kart, which is destroyed on despawn):
-- In-place reset back to the lobby, shared by every training/match -> lobby path. Deliberately does NOT
-- reload the character: it loads once on join and never respawns in normal play, so the client UI
-- controllers cache their ScreenGuis by instance -- a LoadCharacter would re-copy those GUIs out from
-- under them and break every one. Instead we undo the character-attached carryover in place: unseat,
-- stop leftover ability/emote animations, clear ability state via PlayerReset, zero momentum, then
-- pivot onto the lobby spawn. Callers should have despawned the player's kart first.
function LobbySpawnService.returnToLobby(player: Player)
	if not player.Parent then
		return
	end
	-- Written unconditionally and always to "" (never nil): ZoneService and MatchLayer both read these
	-- as strings, and a mix of nil and "" made "am I in a match" answer differently by call site.
	player:SetAttribute(Zones.TRAINING_ATTR, nil)
	player:SetAttribute(Zones.GARAGE_ATTR, nil)
	player:SetAttribute(Zones.QUEUE_ATTR, nil)
	player:SetAttribute(MatchLayer.KART_ATTR, "")
	player:SetAttribute(MatchLayer.VIEW_ATTR, "")
	-- Match raises this for the podium and clears it over its OWN roster at teardown, so a player who
	-- left the win screen early (already off that roster) kept it for the rest of the session and every
	-- later cast — lobby, training, next race — was silently refused as "race-over".
	player:SetAttribute("AbilitiesLocked", nil)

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

	PlayerReset.apply(player)

	local rootInst = character:FindFirstChild("HumanoidRootPart")
	local root = if rootInst and rootInst:IsA("BasePart") then rootInst :: BasePart else nil
	if root then
		root.AssemblyLinearVelocity = Vector3.zero
	end

	-- Deferred for two reasons now. The kart unmount/weld teardown from the caller's despawn settles
	-- next frame, and pivoting in the same one gets stomped (character stays in training/match). And
	-- the zone attributes were cleared above, which is what starts the client's cover fading in --
	-- this gives that fade time to land before the world changes underneath it.
	task.delay(0.3, function()
		local landing = lobbyLandingCFrame()
		if not landing then
			warn("[LobbySpawnService] no lobby spawn; " .. player.Name .. " left where the kart was")
			return
		end
		if not place(player, character, root, landing) then
			return
		end
		-- Roblox's documented teleport pattern: prefetch the destination, then pivot. A match return is
		-- a ~100k-stud jump out of an arena that is streaming out behind us, so without this the client
		-- can arrive before the lobby floor does and fall. Best-effort by contract, not a guarantee --
		-- Workspace.StreamingIntegrityMode is what actually holds the character while it lands. The
		-- pivot above already ran: the prefetch can yield for seconds, and a rider left hanging over a
		-- despawned kart for that long is what other clients render as a body frozen in mid-air.
		pcall(function()
			player:RequestStreamAroundAsync(landing.Position, 3)
		end)
		-- Re-assert: spectators pin a mounted driver's HRP locally every frame (RemoteKartView), and a
		-- pin that outlives our pivot leaves their copy stranded at the seat pose with no further
		-- replication to correct it -- the leaver is standing still, so nothing else moves them again.
		for _, gap in REASSERT_DELAYS do
			task.wait(gap)
			if player.Character ~= character or not character.Parent then
				return
			end
			if (character:GetPivot().Position - landing.Position).Magnitude <= REASSERT_RADIUS then
				return -- the landing took; any drift from here is the player walking off the pad
			end
			if not place(player, character, root, landing) then
				return
			end
		end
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
