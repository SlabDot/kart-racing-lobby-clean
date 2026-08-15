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

-- TrainingService owns placement for players in the training area; Match owns it for players in an
-- instanced match (so an on-death respawn lands back on the track, not here). Asked on the way IN, and
-- again by the landing below every time it is about to move somebody: a return to the lobby schedules
-- writes that land up to six seconds later, and a player who has entered training in the meantime was
-- being pivoted off the kart they had just been mounted on.
local function ownsPlacement(player: Player): boolean
	if player:GetAttribute(Zones.TRAINING_ATTR) then
		return false
	end
	return not MatchLayer.isMatch(player:GetAttribute(MatchLayer.KART_ATTR))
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
		if not ownsPlacement(player) then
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

-- How long after the landing the settle watchdog keeps looking, and how often it looks.
local SETTLE_WINDOW = 6
local SETTLE_STEP = 0.25
-- A pivot that did NOT take leaves the character back where the kart was -- training is ~1900 studs
-- from the lobby spawn, a match arena ~100k. Inside this radius the landing worked and any drift is
-- the player WALKING, so re-pivoting them is a second teleport they didn't ask for.
local REASSERT_RADIUS = 250
-- ...but a landing that beat the stream in fails the OTHER way: right XZ, no floor, falling. That
-- reads as "inside the radius" to the check above, which is why the radius alone left players under
-- the lobby. Small, because the first check runs a quarter second after the pivot and a character in
-- free fall has only made it ~6 studs by then.
local FALL_THROUGH_DROP = 5

-- Did the landing hold? Two ways it can fail and they need different tests: the pivot never took
-- (character still where the kart was), or it took onto a floor that had not replicated yet
-- (character at the pad's XZ, sinking through it).
local function landingHeld(character: Model, landing: CFrame): boolean
	local at = character:GetPivot().Position
	return (at - landing.Position).Magnitude <= REASSERT_RADIUS
		and at.Y > landing.Position.Y - FALL_THROUGH_DROP
end

-- One landing attempt. False = don't come back — either the character went away under us, or somebody
-- else now owns where this player stands.
local function place(player: Player, character: Model, root: BasePart?, landing: CFrame): boolean
	if player.Character ~= character or not character.Parent then
		return false
	end
	if not ownsPlacement(player) then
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

	-- Started BEFORE the pivot, not after it: this is what makes the lobby floor exist to be landed on,
	-- and the garage is the case that needs it -- a showroom session holds a replication focus 2000
	-- studs away (GarageStreaming), so the lobby around the spawn is the first thing the client's
	-- streaming budget evicts and the last thing back. It still runs off-thread rather than gating the
	-- pivot: it can yield for seconds, and a rider left hanging over a despawned kart for that long is
	-- what other clients render as a body frozen in mid-air. The settle watchdog below is what covers a
	-- landing that beats it home.
	task.spawn(function()
		local landing = lobbyLandingCFrame()
		if landing then
			pcall(function()
				player:RequestStreamAroundAsync(landing.Position, 3)
			end)
		end
	end)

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
		-- Settle watchdog. Two failures to catch and neither announces itself: spectators pin a mounted
		-- driver's HRP locally every frame (RemoteKartView) and a pin that outlives our pivot strands
		-- their copy at the seat pose, and a pivot onto a floor that has not replicated drops the player
		-- through the world. The second one only shows up on a slow link, so it kept its own player
		-- under the lobby while every local test landed fine.
		local elapsed = 0
		while elapsed < SETTLE_WINDOW do
			task.wait(SETTLE_STEP)
			elapsed += SETTLE_STEP
			if player.Character ~= character or not character.Parent then
				return
			end
			-- The FIRST held check ends the watchdog for good. That is what keeps it from fighting a
			-- player who lands fine and then walks somewhere lower: only someone who has been off the
			-- pad continuously since the pivot is still being watched a second later.
			if landingHeld(character, landing) then
				return
			end
			if not place(player, character, root, landing) then
				return
			end
		end
		warn(`[LobbySpawnService] {player.Name} never settled on the lobby spawn within {SETTLE_WINDOW}s`)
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
