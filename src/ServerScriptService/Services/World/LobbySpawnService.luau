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
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local MatchmakingConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("MatchmakingConfig"))
local Zones = require(Shared:WaitForChild("Zones"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local PlayerReset = require(script.Parent:WaitForChild("PlayerReset"))
local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)
local TeleportGuard = require(script:FindFirstAncestor("Services").Core.TeleportGuard)

local LobbySpawnService = {}

-- How long returnToLobby defers its pivot. Public because Match's teardown must outwait it before
-- destroying the arena the player is still standing in.
LobbySpawnService.PIVOT_DELAY = 0.3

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

-- THE MARKER IS NOT ON THE FLOOR. It is authored ~6 studs above the spawn deck, so the fixed lift that
-- used to be here dropped every arrival several studs onto it -- a plop on a good day, and on a bad one
-- a landing sitting 0.7 studs off settle's FALL_THROUGH_DROP, close enough that the smallest wobble read
-- as "fell through" and bounced them. Measure the drop instead of assuming it.
local FLOOR_PROBE = 200
-- How far a standing character's PIVOT (the HumanoidRootPart) sits above its feet: default HipHeight 2
-- plus half a 2-stud root, and a little clearance so the pivot never arrives inside the deck.
local STAND_HEIGHT = 3.5

-- The authored spawn marker faces away from the lobby, so land players turned around from it.
local SPAWN_YAW = CFrame.Angles(0, math.pi, 0)

-- Cached: the deck under the spawn is Persistent (Workspace.Lobby.Pad), so it is always there to be
-- measured and it never moves. Characters are excluded, or the first person to stand on the pad becomes
-- the floor for everyone who lands after them.
local floorY: number? = nil

local function measureFloorY(spawn: BasePart): number
	local ignore: { Instance } = { spawn }
	for _, p in Players:GetPlayers() do
		if p.Character then
			table.insert(ignore, p.Character)
		end
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	local hit = workspace:Raycast(spawn.Position + Vector3.new(0, 2, 0), Vector3.new(0, -FLOOR_PROBE, 0), params)
	return if hit then hit.Position.Y else spawn.Position.Y
end

-- Where to pivot a character so it STANDS on the lobby spawn: the marker's XZ and facing, at the height
-- the real floor under it turned out to be. nil when there's no spawn at all.
local function lobbyLandingCFrame(): CFrame?
	local spawn = lobbySpawn or findLobbySpawn()
	if not spawn then
		return nil
	end
	if not floorY then
		floorY = measureFloorY(spawn)
	end
	local at = spawn.Position
	return CFrame.new(at.X, (floorY :: number) + STAND_HEIGHT, at.Z) * (spawn.CFrame - at) * SPAWN_YAW
end

-- No-respawn invariant: the client UI caches its ScreenGuis assuming the character loads once and never
-- reloads, so a death that fired Roblox's auto-respawn (CharacterAutoLoads is on) would silently break
-- every HUD. Keep the lobby avatar unkillable so a stray kill part / fall can never respawn it. (Kart
-- gameplay/effects run on the kart, not this avatar, so it has no reason to take damage.)
-- Held per player, because the handler below closes over its Humanoid: a body that is REPLACED rather
-- than destroyed (every RELOAD_AFTER rung is one) keeps its signals, and the closure then roots the
-- whole old character from Lua for the server's life. Retiring the previous one is what bounds this to
-- one character per player.
local aliveConns: { [Player]: RBXScriptConnection } = {}

local function keepAlive(player: Player, character: Model)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return
	end
	humanoid.BreakJointsOnDeath = false
	local prev = aliveConns[player]
	if prev then
		prev:Disconnect()
	end
	aliveConns[player] = humanoid.HealthChanged:Connect(function(health)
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

-- How long returnToLobby waits for a body that a despawn's PlayerRider.restore has already asked for.
-- Generous: a LoadCharacter round-trip is the thing being waited on, and the alternative is landing
-- nobody. Bounded because the transition cover is held for the whole wait.
local CHARACTER_WAIT = 5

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
-- THE ARENA BAND, and it is not a guess. Match arenas load on a slot grid whose nearest row is 50k studs
-- out (MatchManager SLOT_ROWS_Z) and nothing lobby-side is past ~2k: the garage, the training ground and
-- the win showcase all hold the character near the spawn. An order of magnitude of daylight either side,
-- so "past this" reads as "in an arena" with nothing legitimate to confuse it with. Used both to spot an
-- abandoned racer and to tell a player who is staying put from one who is on their way here.
local STRANDED_STUDS = 20000

-- Did the landing hold? Two ways it can fail and they need different tests: the pivot never took
-- (character still where the kart was), or it took onto a floor that had not replicated yet
-- (character at the pad's XZ, sinking through it).
local function landingHeld(character: Model, landing: CFrame): boolean
	local at = character:GetPivot().Position
	return (at - landing.Position).Magnitude <= REASSERT_RADIUS
		and at.Y > landing.Position.Y - FALL_THROUGH_DROP
end

-- One landing attempt. False = don't come back — either the character went away under us ("gone"), or
-- somebody else now owns where this player stands ("claimed").
local function place(player: Player, character: Model, root: BasePart?, landing: CFrame): (boolean, string?)
	if player.Character ~= character or not character.Parent then
		return false, "gone"
	end
	if not ownsPlacement(player) then
		return false, "claimed"
	end
	if root and root.Parent then
		root.AssemblyLinearVelocity = Vector3.zero
	end
	-- The on-foot flight gate cannot tell a body the server is holding from one a client is holding: for
	-- the length of the settle we pivot the character every step and zero its velocity, over a floor that
	-- by definition may not have replicated yet. Left unannounced it corrected joining players every two
	-- seconds and flagged them at three. See FlightGuard.hold.
	Import("FlightGuard").hold(player, SETTLE_WINDOW + 2)
	character:PivotTo(landing)
	return true
end

-- MatchLaunch's "on the way to a reserved server" flag, by name because MatchLaunch is a lazy Import
-- here and this is read on a path that must not pull it in.
local TELEPORT_PENDING_ATTR = "TeleportPending"

-- A LAYER ID THAT OUTLIVED ITS MATCH IS A PLAYER NOBODY CAN SEE. Every other client hides a body whose
-- MatchId names a layer they aren't on (LayerVisibilityController.characterHidden), and the lobby avatar
-- never respawns -- so a stale id is not a flicker, it is invisible for the rest of the session, and only
-- to everyone ELSE: the viewer's own body is exempt, so the player it happens to sees nothing wrong.
--
-- Both clears upstream are conditional -- Match clears only an id it recognises and skips anyone a
-- rematch has taken -- which leaves any OTHER non-empty value (a dead match's id, a training layer whose
-- exit was missed) held by nobody. Standing on the lobby spawn is the proof that no match owns them, so
-- this is the unconditional one. ViewMatchId is deliberately left alone: it decides what THEY see, not
-- what others see of them, and a lobby spectator holds one on purpose.
local function assertVisibleInLobby(player: Player)
	local raw = player:GetAttribute(MatchLayer.KART_ATTR)
	local layer = if typeof(raw) == "string" then raw else ""
	if MatchLayer.isMatch(layer) then
		return -- claimed between the pivot and here; that match owns the attribute now
	end
	if layer ~= "" then
		warn(`[LobbySpawnService] {player.Name} reached the lobby still on layer "{layer}" - clearing it; they were invisible to every other player`)
		player:SetAttribute(MatchLayer.KART_ATTR, "")
	end
	-- The other half of the same hide, and the one that survives a landing: nothing on the way home
	-- clears MatchLaunch's travel flag, so a launch that raised it and then ran in-lobby (or was beaten
	-- by a teleport that never happened) leaves it set for good. Standing on the spawn says otherwise.
	if player:GetAttribute(TELEPORT_PENDING_ATTR) == true then
		warn(`[LobbySpawnService] {player.Name} reached the lobby still flagged as teleporting - clearing it; they were invisible to every other player`)
		player:SetAttribute(TELEPORT_PENDING_ATTR, nil)
	end
end

-- THE POINT OF THE PREFETCH IS THE YIELD. Roblox's streaming guide is explicit: when
-- RequestStreamAroundAsync returns, StreamingMinRadius around the target is present on the client, and
-- the documented teleport is request -> WAIT -> PivotTo. This used to fire it off a task.spawn and pivot
-- a fixed beat later, which threw the one guarantee away and left the arrival to luck. The old reason
-- not to block -- a rider left hanging in mid-air for the length of it -- is answered by holding the
-- body anchored across the wait instead (see landInto).
local PREFETCH_TIMEOUT = 5

local function streamAroundLanding(player: Player, landing: CFrame)
	pcall(function()
		player:RequestStreamAroundAsync(landing.Position, PREFETCH_TIMEOUT)
	end)
end

-- Same request, started early and off-thread by a caller with its own yield to spend first. The
-- blocking one in landInto still runs and is still what the pivot waits on -- it just returns at once
-- when this one already brought the region in.
local function prefetchLanding(player: Player)
	local landing = lobbyLandingCFrame()
	if landing then
		task.spawn(streamAroundLanding, player, landing)
	end
end

-- Landings in flight. The stranding sweep must not adopt one: mid-handover a racer is still 100k studs
-- out holding no match id, which is precisely its stranded signature -- and "rescuing" that means
-- despawning a kart and reloading a character in the middle of a handover that was going fine.
local inFlight: { [Player]: true } = {}

-- Settle watchdog, shared by both landings. Two failures to catch and neither announces itself:
-- spectators pin a mounted driver's HRP locally every frame (RemoteKartView) and a pin that outlives
-- our pivot strands their copy at the seat pose, and a pivot onto a floor that has not replicated drops
-- the player through the world. The second one only shows up on a slow link, so it kept its own player
-- under the lobby while every local test landed fine. Past the window the void watchdog below is the
-- backstop -- it is the only thing between "never settled" and a character destroyed out of the world.
local function settle(player: Player, character: Model, root: BasePart?, landing: CFrame)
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
		local ok, why = place(player, character, root, landing)
		if not ok then
			-- Being claimed AFTER landing is ordinary (a rematch takes them a couple of seconds later);
			-- being claimed while still stranded means nobody ever brings them home, and this used to
			-- end the watchdog without a word.
			if why == "claimed" then
				warn(`[LobbySpawnService] {player.Name} was claimed elsewhere before they reached the lobby`)
			end
			return
		end
	end
	warn(`[LobbySpawnService] {player.Name} never settled on the lobby spawn within {SETTLE_WINDOW}s`)
end

-- ONE LANDING, in the order the streaming guide gives: HOLD the body so physics cannot drop it, WAIT
-- for the destination to actually be on the client, put them down, let go, then confirm it took.
--
-- The release sits before the settle deliberately. Anchored, a character cannot fall, so landingHeld
-- would happily answer "yes" for a landing with nothing under it -- the watchdog has to be watching real
-- physics to be worth anything. And it is repeated unconditionally after, because a landing that throws
-- or gives up must never leave somebody anchored in mid-air: that is the exact soft-lock the rest of
-- this file exists to prevent.
local function landInto(player: Player, character: Model, root: BasePart?, settleFirst: number?)
	if inFlight[player] then
		return
	end
	inFlight[player] = true
	if root and root.Parent then
		root.AssemblyLinearVelocity = Vector3.zero
		root.Anchored = true
	end
	task.spawn(function()
		xpcall(function()
			local landing = lobbyLandingCFrame()
			if not landing then
				warn(`[LobbySpawnService] no lobby spawn; {player.Name} left where they were`)
				return
			end
			streamAroundLanding(player, landing)
			if settleFirst and settleFirst > 0 then
				task.wait(settleFirst)
			end
			local placed = place(player, character, root, landing)
			if root and root.Parent then
				root.Anchored = false
			end
			-- Only on a landing that took: place() refuses for a player training or racing, and those
			-- two own their layer id legitimately.
			if placed then
				assertVisibleInLobby(player)
			end
			-- THE MOVE HAS HAPPENED, so a caller holding the transition screen from before it started
			-- (Match's teardown does) can hand it back to the grounded-gated wipe. Fired here rather than
			-- at the call site because here is the first moment it is TRUE -- released any earlier and the
			-- wipe gates on ground the player has not left yet. A no-op when nothing raised a cover.
			Import("ZoneService").settleCover(player)
			settle(player, character, root, landing)
		end, function(err)
			warn(`[LobbySpawnService] landing failed for {player.Name}: {err}`)
		end)
		if root and root.Parent then
			root.Anchored = false
		end
		inFlight[player] = nil
	end)
end

-- A character that just loaded: the join, and the reload the kart's void watchdog does. It gets the
-- SAME stream request and watchdog as a return from a match, and for a harder reason -- a player
-- arriving home from the tutorial place has streamed nothing yet, so a bare pivot onto the spawn drops
-- them straight through it. That was one teleport into the lobby followed by one into the void.
local function landOnSpawn(player: Player, character: Model)
	if not lobbySpawn or not ownsPlacement(player) then
		return
	end
	task.defer(function()
		if player.Character ~= character or not character.Parent then
			return
		end
		local rootInst = character:FindFirstChild("HumanoidRootPart") or character:WaitForChild("HumanoidRootPart", 5)
		local root = if rootInst and rootInst:IsA("BasePart") then rootInst :: BasePart else nil
		if not (root and character.Parent) then
			return
		end
		landInto(player, character, root, nil)
	end)
end

local function bind(player: Player)
	if lobbySpawn and lobbySpawn:IsA("SpawnLocation") then
		player.RespawnLocation = lobbySpawn
	end
	PlayerConns.track(player, player.CharacterAdded:Connect(function(character)
		keepAlive(player, character)
		landOnSpawn(player, character)
	end))
	if player.Character then
		keepAlive(player, player.Character)
	end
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
	-- The boot screen warms streaming around this on the NEXT join (ReplicatedFirst/LoadingScreen), so a
	-- stale one aims it at an arena that no longer exists. Match clears it inside setLayer(false), which
	-- walks its roster -- and releasePlayer drops the leaver from that roster first, so the one player
	-- who leaves by hand is exactly the one it misses. Cleared here because everyone going home passes
	-- through, and unlike the zone hook this cannot race the stamp that sets it at grid time.
	player:SetAttribute("MatchGridPos", nil)

	local character = player.Character
	local freshBody = false
	if not character then
		-- NOT AN EDGE CASE ANY MORE. A drawn rider's body is stowed for as long as they are in a kart
		-- (PlayerRider), and the despawn that precedes every exit only ASKS for it back -- LoadCharacter
		-- is asynchronous, so `Character` is reliably nil on the frame we arrive here. Wait for it:
		-- everything below needs a body to place, including the settleCover that ends the transition.
		freshBody = true
		-- Both waits are seconds long and neither needs the other's result, so run them together: the
		-- prefetch is a Player call, and the landing it warms is fixed. Serialised, a training exit paid
		-- for the avatar reload and THEN for the lobby streaming in, behind the same cover.
		prefetchLanding(player)
		local deadline = os.clock() + CHARACTER_WAIT
		repeat
			task.wait(0.1)
			character = player.Character
		until character or os.clock() > deadline or not player.Parent
	end

	if not character then
		-- NEVER LEAVE THE SCREEN UP. settleCover is fired by the landing below and there is no landing
		-- without a body, so returning silently here is what pinned the transition cover over the lobby
		-- after a training round-trip -- kart rebuilt, player home, screen still black.
		warn(string.format("[LobbySpawnService] %s came home with no character after %ds — releasing the cover unplaced",
			player.Name, CHARACTER_WAIT))
		Import("ZoneService").settleCover(player)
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
	-- The wait before the pivot earns its keep twice over: the kart unmount/weld teardown from the
	-- caller's despawn settles next frame and a pivot inside that one is stomped, and the zone attributes
	-- cleared above are what start the client's cover fading in, which wants to have landed before the
	-- world moves underneath it. landInto holds the body anchored across both that wait and the streaming
	-- wait, so nobody returns to the lobby pinned and nobody falls on the way.
	-- A body we just waited on was LoadCharacter'd seconds ago: there is no unmount from the caller's
	-- despawn left to be stomped by, and the wait itself already outlasted the cover's fade. Paying the
	-- delay again is the tail every training exit was sitting through.
	landInto(player, character, root, if freshBody then 0 else LobbySpawnService.PIVOT_DELAY)
end

-- THE AREA THIS PLAYER IS ABOUT TO BE LOOKING AT, asked for before they are handed back to it. Which one
-- that is differs by how they left: a spectator never moved (their body stood in the lobby all match
-- while their replication focus sat in the arena, so the lobby around it was evicted and nothing else
-- asks for it back -- they are on no roster, so returnToLobby never runs for them), while a racer is
-- 100k studs out and on their way to the spawn. Prefetching the wrong one of those streams a region
-- nobody ends up standing in, which is the hole they watch themselves drop through.
function LobbySpawnService.prefetchHome(player: Player)
	local landing = lobbyLandingCFrame()
	if not landing then
		return
	end
	local at = landing.Position
	local rootInst = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
	if rootInst and rootInst:IsA("BasePart") then
		local here = (rootInst :: BasePart).Position
		-- Same daylight the stranding sweep runs on: inside it they are lobby-side and staying put.
		if (here - landing.Position).Magnitude <= STRANDED_STUDS then
			at = here
		end
	end
	-- Off-thread: streamAroundLanding yields now, and this is called from MatchStreaming.reconcile, which
	-- runs on the signal that noticed the layer change. Nobody is waiting on the answer -- the landing
	-- does its own yielding prefetch.
	task.spawn(streamAroundLanding, player, CFrame.new(at))
end

-- Did this player end up where the lobby put them? Callers use it to assert their own teardown
-- landed; "no lobby spawn at all" (a reserved match server) is unanswerable, not a failure.
function LobbySpawnService.isHome(player: Player): boolean
	local character = player.Character
	local landing = lobbyLandingCFrame()
	if not character or not character.Parent or not landing then
		return true
	end
	return landingHeld(character, landing)
end

-- THE NO-RESPAWN INVARIANT'S OTHER HALF. keepAlive covers damage, and damage is not how the lobby
-- avatar dies: it dies by leaving the world, where the engine destroys its parts and the reload that
-- follows re-copies every ScreenGui out from under the controllers holding them. Two ways a player gets
-- under the floor with no kart to catch them -- a return pivot that landed on lobby geometry which had
-- not streamed back in (a garage session holds the focus 2000 studs away, so the floor round the spawn
-- is the first thing evicted), and the settle watchdog above giving up after its window. Both end the
-- same way, so the rescue is one sweep rather than a fix per route -- and the sweep is what makes every
-- route home a best-effort one: nothing upstream has to succeed for a player to end up in the lobby.
--
-- Only for players nobody else places: a kart in a match or in training has its own fall watchdog with
-- its own map-relative plane, and two rescues fighting over one falling player is worse than either.
local VOID_CHECK_INTERVAL = 0.5
-- Well clear of FallenPartsDestroyHeight, so the catch happens while there is still a character to move.
local VOID_MARGIN_STUDS = 150

-- THE HORIZONTAL ESCAPE (measured by STRANDED_STUDS, up with the other landing distances), and the
-- reason it needs its own rule: a player a match failed to bring home is standing on solid arena floor,
-- so the plane above never fires and nothing else ever looks. It is also the one stranding with no
-- self-healing route -- shared arenas outlive the match that used them (MatchManager drops one only
-- when no co-located match still shares it), so they simply stay there.

-- ESCALATION. A pivot is a REQUEST, and three things refuse it: a kart mount welded to a body the
-- despawn missed (it reels them straight back), a client holding its own character (it owns that
-- physics, so the server cannot win by asking), and a floor that never streams. Each rung below is
-- more forceful than the last, so "we tried to move them" is never the final outcome — the player
-- always ends up somewhere they can play from.
-- SAY NOTHING ABOUT A RECOVERY THAT WORKS. The arena case costs two sweeps by design -- one to detach,
-- the next to place -- so every ordinary catch used to announce itself, and a match teardown handing
-- back four players printed four warnings for a thing that fixed itself in a second. Past this the
-- recovery is not working, which is the only part worth reading. Comfortably under RELOAD_AFTER, so a
-- stranding still reports well before it escalates.
local ANNOUNCE_AFTER = 2
local RELOAD_AFTER = 6 -- rebuild the character: outlasts any hold on the old one
local REJOIN_AFTER = 25 -- send them back through the front door
local REJOIN_RETRY = 15 -- a refused teleport is not the end of it; the sweep IS the retry loop

-- Named because the two strandings are recovered differently, and a string literal repeated at the
-- comparison is one typo away from silently never matching.
local REASON_VOID = "fell out of the world on foot"
local REASON_ARENA = "was left behind in a match arena"

type Rescue = {
	why: string,
	since: number,
	announced: boolean,
	detached: boolean,
	reloaded: boolean,
	rejoinAt: number,
}

-- Where they are and how long they have been there. Every rung's warning carries it: "could not be
-- placed" with no coordinates is the report we already had, and it is the one that tells you nothing.
local function whereabouts(root: BasePart, landing: CFrame, since: number): string
	local at = root.Position
	return string.format("at (%.0f, %.0f, %.0f), %.0f studs from the lobby spawn, stuck for %.1fs",
		at.X, at.Y, at.Z, (at - landing.Position).Magnitude, os.clock() - since)
end

-- A kart OUTSIDE every match layer is wreckage, and leaving it is not passive: KartService's seat
-- watchdog re-mounts any driver it finds unseated, so a rescue that merely unmounts is undone inside
-- half a second -- and enough retries flag them to the Honeypot as a seat-escape cheat, which is an
-- innocent player marked for a rescue we asked for. Despawning takes them out of `karts` entirely,
-- which is the only thing that ends that fight.
-- Lazy require: KartService pulls in most of the game and this is the rare path.
local function detachFromMatch(player: Player)
	local ok, err = pcall(function()
		local KartService = require(ServerScriptService.Services.KartService.Main) :: any
		local kart = KartService:GetKartModel(player)
		if kart then
			local kartId = tostring(kart:GetAttribute("KartId"))
			warn(`[LobbySpawnService] STRANDED: {player.Name} still held kart {kartId} outside every match layer; despawning it so the seat watchdog cannot re-mount them onto it`)
		end
		-- One call covers both: with a kart it is the full teardown, without one it is still the unmount
		-- and ability/scale reset that a body left welded to a destroyed seat needs.
		KartService:DespawnFor(player)
	end)
	if not ok then
		warn(`[LobbySpawnService] STRANDED: could not despawn {player.Name}'s kart: {err}`)
	end
end

-- One record per stranding, not per catch: a spawn whose floor is still streaming is re-pivoted every
-- tick until it arrives, and a log that repeats at 2Hz buries whatever else was going wrong. Its
-- presence is also what says a rung has already been climbed, so none of them fires twice.
local rescuing: { [Player]: Rescue } = {}

local RESCUE_ERROR_QUIET = 10
local lastRescueError = -math.huge

-- Survivable in a way the no-respawn note above implies it is not: ServerInit flattens StarterGui so
-- every screen is a top-level ScreenGui authored ResetOnSpawn = false, which is what stops a reload
-- re-copying the HUD (and what /reset audits). The kart fall + seat watchdogs already reload mid-race.
-- Off the sweep's thread because LoadCharacter yields, and one slow load must not stall the rescue.
local function reloadCharacter(player: Player)
	task.spawn(function()
		local ok, err = pcall(function()
			player:LoadCharacter()
		end)
		if not ok then
			warn(`[LobbySpawnService] STRANDED: LoadCharacter refused for {player.Name}: {err} -- the rejoin rung is what is left`)
		end
	end)
end

-- THE LAST RUNG. Nothing this server can do has put them anywhere playable, so hand them back to the
-- front door: a rejoin costs a loading screen and returns a working session, which beats a body parked
-- in a dead arena for as long as they are willing to sit there. Gated in case it ever misfires --
-- `~= false`, so it is on unless something turns it off.
local function rejoinHome(player: Player)
	local placeId = MatchmakingConfig.HomePlaceId()
	if MatchmakingConfig.IsStudioSession() then
		warn(`[LobbySpawnService] STRANDED: {player.Name} is unplaceable, but Studio cannot teleport -- they stay put`)
		return
	end
	if workspace:GetAttribute("Kart_StrandRejoin") == false then
		warn(`[LobbySpawnService] STRANDED: {player.Name} is unplaceable and Kart_StrandRejoin is off; leaving them where they are`)
		return
	end
	warn(`[LobbySpawnService] STRANDED: REJOINING {player.Name} into place {placeId} as a last resort. They lose this server (and anything unsaved with it) but come back to a working session.`)
	task.spawn(function()
		Import("Analytics").markTeleport(player) -- a rescue is not a quit
		local ok, err = TeleportGuard.send(placeId, { player }, nil, "LobbySpawnService.rejoinHome (stranded)")
		if not ok then
			Import("Analytics").clearTeleport(player)
			warn(`[LobbySpawnService] STRANDED: rejoin refused for {player.Name}: {err} -- retrying in {REJOIN_RETRY}s while they stay stranded`)
		end
	end)
end

-- Why this player cannot be left where they are, or nil if they can.
local function strandedReason(root: BasePart, landing: CFrame): string?
	if root.Position.Y < workspace.FallenPartsDestroyHeight + VOID_MARGIN_STUDS then
		return REASON_VOID
	end
	if (root.Position - landing.Position).Magnitude > STRANDED_STUDS then
		return REASON_ARENA
	end
	return nil
end

-- A LAYER ID WHOSE MATCH IS GONE IS INVISIBILITY WITH NO EXPIRY. Every other client hides a body whose
-- MatchId names a layer they are not on, the lobby avatar never respawns, and the one self-heal above
-- (assertVisibleInLobby) runs only on a landing that place() refuses for exactly this value -- so a
-- MatchId outliving its match is the single state nothing in the game can clear. Match's own clears are
-- conditional by design (it takes back only an id it recognises, and skips anyone a rematch has taken),
-- which leaves every other id held by nobody.
--
-- MatchManager is the authority: `active` is written before a match claims anyone and dropped only once
-- its teardown has handed them back, so an id it does not list is dead. ViewMatchId gets the same test
-- for the sibling symptom -- that one decides what THEY see, and a dead one is an empty lobby.
local GHOST_EVERY = 4 -- sweep ticks between checks; the reads are cheap but nothing here is urgent
-- Long enough to sit out any handover: a teardown clears the id itself and a rematch writes its own over
-- the top. Only a value nobody has touched for this long is a leftover.
local GHOST_GRACE = 3
-- The travel flag hides a body too, and nothing on the way home clears it. A teleport that is going to
-- happen takes the player out of this server long before this.
local PENDING_GRACE = 45
-- A stowed body is handed back by the despawn on every route out of a kart (PlayerRider), and a player
-- standing in the lobby with none is invisible to everyone, themselves included. Well past a
-- LoadCharacter round-trip, so an ordinary respawn is never adopted.
local BODYLESS_GRACE = 10

local deadLayerSince: { [Player]: number } = {}
local pendingSince: { [Player]: number } = {}
local bodylessSince: { [Player]: number } = {}

-- How long a condition has held. True once it has held past `grace`, and the record is dropped with the
-- answer so each occurrence is fixed once rather than every tick.
local function heldFor(store: { [Player]: number }, player: Player, condition: boolean, grace: number): boolean
	if not condition then
		store[player] = nil
		return false
	end
	local since = store[player]
	if not since then
		store[player] = os.clock()
		return false
	end
	if os.clock() - since < grace then
		return false
	end
	store[player] = nil
	return true
end

local function sweepGhostState()
	local MatchManager = Import("MatchManager")
	-- A KART IS A LEGITIMATE REASON TO HAVE NO BODY, on every layer and not just in a match: a drawn rider
	-- is stowed for any kart with a seat (Spawn), so a trainee and a /cruise rider in the lobby are both
	-- sitting in one with their character destroyed. Reloading it under them would drop them out of their
	-- own kart. Registry is a pure lookup, required here to keep KartService off this file's top.
	local KartRegistry = require(ServerScriptService.Services.KartService.Registry) :: any
	for _, player in Players:GetPlayers() do
		for _, attr in { MatchLayer.KART_ATTR, MatchLayer.VIEW_ATTR } do
			local id = player:GetAttribute(attr)
			local dead = typeof(id) == "string" and MatchLayer.isMatch(id) and not MatchManager:IsLive(id)
			-- One timer for both attributes: they are written together and go stale together.
			if heldFor(deadLayerSince, player, dead, GHOST_GRACE) then
				warn(`[LobbySpawnService] {player.Name} still carries {attr} "{id}" for a match that ended - clearing it; they were invisible to every other player`)
				player:SetAttribute(attr, "")
			end
		end
		if heldFor(pendingSince, player, player:GetAttribute(TELEPORT_PENDING_ATTR) == true, PENDING_GRACE) then
			warn(`[LobbySpawnService] {player.Name} has been flagged as teleporting for {PENDING_GRACE}s and is still here - clearing it; they were invisible to every other player`)
			player:SetAttribute(TELEPORT_PENDING_ATTR, nil)
		end
		local bodyless = player.Character == nil
			and not MatchLayer.isMatch(player:GetAttribute(MatchLayer.KART_ATTR))
			and player:GetAttribute(TELEPORT_PENDING_ATTR) ~= true
			and KartRegistry.instByUserId(player.UserId) == nil
		if heldFor(bodylessSince, player, bodyless, BODYLESS_GRACE) then
			warn(`[LobbySpawnService] {player.Name} is in no match and has had no character for {BODYLESS_GRACE}s - reloading it; a stowed body was never handed back`)
			reloadCharacter(player)
		end
	end
end

local sweepTick = 0

local function watchForStrandedPlayers()
	while true do
		task.wait(VOID_CHECK_INTERVAL)
		sweepTick += 1
		if sweepTick % GHOST_EVERY == 0 then
			pcall(sweepGhostState)
		end
		local landing: CFrame? = nil
		for player in rescuing do
			if not player.Parent then
				rescuing[player] = nil
			end
		end
		for _, player in Players:GetPlayers() do
			-- THE BACKSTOP MUST NOT BE KILLABLE, and per player rather than per tick: an unprotected
			-- throw in here ended the loop for the life of the server -- taking the rescue with it, for
			-- everyone, with nothing said. Rate-limited because a persistent thrower would otherwise
			-- flood the log at 2Hz and bury the strandings this exists to report.
			xpcall(function()
				local character = player.Character
				local rootInst = character and character:FindFirstChild("HumanoidRootPart")
				local root = if rootInst and rootInst:IsA("BasePart") then rootInst :: BasePart else nil
				-- A landing in flight is holding them on purpose (see landInto): mid-handover a racer is
				-- still 100k studs out with no match id, which is this sweep's exact stranded signature.
				if not (character and root) or not ownsPlacement(player) or inFlight[player] then
					rescuing[player] = nil
					return
				end
				landing = landing or lobbyLandingCFrame()
				if not landing then
					return
				end
				local why = strandedReason(root, landing)
				if not why then
					rescuing[player] = nil
					return
				end
				local r = rescuing[player]
				if not r then
					local since = os.clock()
					r = {
						why = why,
						since = since,
						announced = false,
						detached = false,
						reloaded = false,
						rejoinAt = since + REJOIN_AFTER,
					}
					rescuing[player] = r
				elseif r.why ~= why then
					-- Same stranding, new symptom (a stalled landing that has started falling). Keep
					-- `since` -- the escalation clock measures how long they have been stuck, not how long
					-- they have been stuck in one particular way. Only worth saying out loud once the
					-- stranding itself has been, or the change is news about something never reported.
					r.why = why
					if r.announced then
						warn(`[LobbySpawnService] STRANDED: {player.Name} now {why}, {whereabouts(root, landing, r.since)}; still recovering`)
					end
				end
				if not r.announced and os.clock() - r.since >= ANNOUNCE_AFTER then
					r.announced = true
					warn(`[LobbySpawnService] STRANDED: {player.Name} {r.why}, {whereabouts(root, landing, r.since)}; still not placed`)
				end
				-- The arena case only. A lobby-side fall is nobody's wreckage: a /cruise rider goes down
				-- holding a kart that is legitimately theirs, and KartService's own fall watchdog is what
				-- puts THAT back. Nothing 20k studs out belongs to a player who is in no match.
				if r.why == REASON_ARENA and not r.detached then
					r.detached = true
					detachFromMatch(player)
					-- No pivot on this tick: the unmount settles a frame later and one issued inside the
					-- same frame is stomped (Match's teardown sleeps 0.15s for exactly this). The next
					-- sweep is 0.5s out, which is longer than that wait -- so let it place them rather
					-- than blocking the rescue thread here.
					return
				end
				place(player, character :: Model, root, landing)

				local stuckFor = os.clock() - r.since
				if not r.reloaded and stuckFor > RELOAD_AFTER then
					r.reloaded = true
					warn(`[LobbySpawnService] STRANDED: {player.Name} has resisted {RELOAD_AFTER}s of lobby pivots, {whereabouts(root, landing, r.since)}; RELOADING THEIR CHARACTER. That re-copies any ScreenGui still authored ResetOnSpawn = true and orphans the controller holding it -- run /reset on them if a HUD looks dead afterwards.`)
					reloadCharacter(player)
				elseif r.reloaded and os.clock() >= r.rejoinAt then
					r.rejoinAt = os.clock() + REJOIN_RETRY
					warn(`[LobbySpawnService] STRANDED: {player.Name} outlived a character reload and is STILL {r.why}, {whereabouts(root, landing, r.since)}; nothing local can place them`)
					rejoinHome(player)
				end
			end, function(err)
				if os.clock() - lastRescueError > RESCUE_ERROR_QUIET then
					lastRescueError = os.clock()
					warn(`[LobbySpawnService] rescue check failed for {player.Name}: {err}`)
				end
			end)
		end
	end
end

-- For /void, which drops a character under the world to prove the catch above still fires. Exposed
-- rather than duplicated: a test that carries its own copy of the plane passes while the real one moves.
function LobbySpawnService.voidRescueY(): number
	return workspace.FallenPartsDestroyHeight + VOID_MARGIN_STUDS
end

function LobbySpawnService.lobbyLanding(): CFrame?
	return lobbyLandingCFrame()
end

-- Whether the on-foot rescue is the one that would catch this player, or somebody else owns where they
-- stand (a kart in a match or in training has its own fall watchdog on its own map-relative plane).
function LobbySpawnService.ownsPlacement(player: Player): boolean
	return ownsPlacement(player)
end

function LobbySpawnService:Init()
	lobbySpawn = findLobbySpawn()
	if not lobbySpawn then
		warn("[LobbySpawnService] no LobbySpawnLocation/SpawnLocation in Workspace; players land at world origin")
	end
end

function LobbySpawnService:Start()
	Players.PlayerAdded:Connect(bind)
	Players.PlayerRemoving:Connect(function(player)
		local conn = aliveConns[player]
		if conn then
			conn:Disconnect()
		end
		-- EVERY player-keyed table here, not just the connection one. A table with a Player as its KEY
		-- pins that Player, its Character and its 10k-instance PlayerGui for the life of the server, and
		-- nothing about a leaver clears the other two: `inFlight` survives a player who quits mid-landing
		-- (its thread is waiting on a WaitForChild that will never return), `rescuing` survives one who
		-- quits while stranded. Found in Studio's unparented-instance view, which listed retained Player
		-- objects and named this file's line 340 closure as the path holding them.
		aliveConns[player] = nil
		inFlight[player] = nil
		rescuing[player] = nil
		deadLayerSince[player] = nil
		pendingSince[player] = nil
		bodylessSince[player] = nil
	end)
	for _, p in Players:GetPlayers() do
		bind(p)
	end
	task.spawn(watchForStrandedPlayers)
end

return LobbySpawnService
