--!strict
--@title: FlightGuard
--[[@description:
	On-foot flight gate (see docs/anticheat.md). A character is network-owned by its own player at all
	times, so a modified client can hover or fly anywhere it is on foot — the lobby, the garage, the
	pits, training. None of the kart gates reach it: they all reason about a kart's pose stream, and
	someone walking has no kart.

	The one thing the server can assert about a walking body is that it must FALL, because gravity is
	the server's own number. "Airborne and never descending" is therefore a physical impossibility
	rather than a guess, which is what keeps this free of the speed/position heuristics that punish
	laggy players. The last grounded pose is held per player and they are put back on it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RoleConfig = require(ReplicatedStorage.Config.RoleConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local FlightGuard = {}

local ENABLED_ATTR = "AntiCheat_Flight"
local POLL = 0.25
-- Airborne this long without ever descending. Gravity is 175, so a jump's whole arc -- launch, apex,
-- and the moment it passes DESCEND_RATE downward -- is about 0.4s. Deliberately far past that: this is
-- a party racer, and being grabbed once while doing nothing wrong costs more than a hover we tolerate.
local HOVER_SECONDS = 20
-- Downward speed that counts as genuinely falling and re-arms the timer. A free fall passes it within
-- 0.15s of apex. Nothing being HELD up ever reaches it, and a slow "descent" under it is still flight.
local DESCEND_RATE = 25
-- Corrections in one session before the player is written to ExploitFlags. Set high on purpose: a
-- false flag on a real player is far more expensive than a cheater taking longer to catch, and the
-- corrections themselves already neutralise the flight whether or not anyone is ever flagged.
local FLAG_AT = 50
-- A correction only counts toward the flag when the body actually WENT somewhere. A client whose
-- character the engine paused outside its streamed area (low-memory phones) replicates a frozen,
-- airborne pose from right where it stood — the hover signature, corrected in place every poll,
-- which is how honest players were reaching the honeypot. Hovering that never covers ground gains
-- nothing; flight that does is what the flag is for.
local FLAG_DISPLACEMENT = 200
-- A player with no grounded pose to return to is re-corrected on every poll, so the line is spaced
-- out: the correction count it carries already says how many there were between two of them.
local WARN_GAP = 10
-- A body that has not touched ground since it spawned may simply be waiting on the world rather than
-- flying: LobbySpawnService holds a fresh character on the lobby pad with its velocity zeroed while
-- the floor streams in, and a player arriving from a match server has streamed nothing at all. Both
-- read here exactly like a hover, and both were being corrected and FLAGGED within seconds -- real
-- players tripping the honeypot for joining on a slow link.
-- Past this the wait is no longer an explanation: streaming has long since settled, so airborne-since-
-- spawn really is the impossibility the rest of this module trades on. Longer than the six seconds
-- LobbySpawnService will hold someone, so the honest case never reaches it.
local UNGROUNDED_GRACE = 15
-- Staff fly for a living (admin actions, walking a map). Nothing at this rank or above is corrected.
local EXEMPT_RANK = RoleConfig.rank("Developer")

-- States where a character legitimately does not fall and the humanoid, not physics, is holding it.
local HELD_STATES: { [Enum.HumanoidStateType]: boolean } = {
	[Enum.HumanoidStateType.Climbing] = true,
	[Enum.HumanoidStateType.Swimming] = true,
	[Enum.HumanoidStateType.Dead] = true,
}

type Entry = {
	grounded: CFrame?, -- last pose seen with a floor under it; where a correction puts them back
	airborneFor: number,
	corrections: number, -- survives respawns, or dying would be a free strike reset
	flagged: boolean,
	lastWarn: number,
	groundlessSince: number, -- when `grounded` was last cleared; the UNGROUNDED_GRACE clock
	heldUntil: number, -- the server is placing this body; see FlightGuard.hold
}

local entries: { [Player]: Entry } = {}

local function entryFor(player: Player): Entry
	local entry = entries[player]
	if not entry then
		entry = {
			grounded = nil, airborneFor = 0, corrections = 0, flagged = false, lastWarn = -math.huge,
			groundlessSince = os.clock(), heldUntil = 0,
		}
		entries[player] = entry
	end
	return entry
end

local function exempt(player: Player): boolean
	local role = player:GetAttribute("Role")
	return RoleConfig.rank(if type(role) == "string" then role else nil) >= EXEMPT_RANK
end

local function correct(player: Player, entry: Entry, character: Model, root: BasePart)
	entry.airborneFor = 0
	local anchor = entry.grounded
	-- NO ANCHOR MEANS NO EVIDENCE, not evidence of guilt. FLAG_DISPLACEMENT exists so hovering that
	-- never covers ground cannot reach the honeypot -- but `not anchor` skipped straight past it, and a
	-- player who has never registered a floor (paused outside their streamed area, or still inside a
	-- placement hold) has no anchor by definition. They were corrected in place every poll and flagged
	-- within a second: live telemetry shows corrections climbing 1 -> 21 with "no grounded pose to
	-- return to" on every line, and 16 players flagged onfoot-flight off the back of it.
	-- Still corrected (the velocity zeroing below is what stops a hover); simply not counted.
	if anchor and (root.Position - anchor.Position).Magnitude > FLAG_DISPLACEMENT then
		entry.corrections += 1
	end
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
	-- No anchor yet means they outlasted UNGROUNDED_GRACE without ever touching ground. Zeroing the
	-- velocity is all that is left, and the next poll re-corrects.
	local home = entry.grounded
	if home then
		character:PivotTo(home)
	end

	if os.clock() - entry.lastWarn >= WARN_GAP then
		entry.lastWarn = os.clock()
		warn(string.format("[FlightGuard] %s held %.1fs of airborne without falling — %s (correction #%d)",
			player.Name, HOVER_SECONDS, if home then "returned to their last grounded pose" else "no grounded pose to return to",
			entry.corrections))
	end

	if not entry.flagged and entry.corrections >= FLAG_AT then
		entry.flagged = true
		Import("Honeypot").flag(player, "onfoot-flight",
			string.format("%d flight corrections on foot", entry.corrections))
	end
end

-- Called by whoever is PLACING a character: for the length of the hold the guard neither judges nor
-- corrects, and it forgets the pose it would have returned them to. Both halves matter. A server pivot
-- holds a body over a floor that has not replicated yet, which is indistinguishable from a hover; and
-- the anchor it holds at that moment belongs to wherever the player came FROM, so a correction during
-- a return from a match would have teleported them back into the arena they just left.
function FlightGuard.hold(player: Player, seconds: number)
	local entry = entryFor(player)
	entry.grounded = nil
	entry.groundlessSince = os.clock()
	entry.airborneFor = 0
	entry.heldUntil = math.max(entry.heldUntil, os.clock() + seconds)
end

local function step(player: Player, dt: number)
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not (character and root and humanoid) or humanoid.Health <= 0 then
		return
	end
	local entry = entryFor(player)

	-- Something the SERVER anchored is carrying them: a kart seat, the gunner mount welded onto an
	-- anchored Body, a moving platform. One test covers every one of them, and a client cannot anchor
	-- its way out of the guard — Anchored does not replicate upward.
	local assemblyRoot = root.AssemblyRootPart
	if (assemblyRoot and assemblyRoot.Anchored) or humanoid.SeatPart or HELD_STATES[humanoid:GetState()] then
		entry.airborneFor = 0
		return
	end

	if humanoid.FloorMaterial ~= Enum.Material.Air then
		entry.grounded = root.CFrame
		entry.airborneFor = 0
		return
	end
	-- A hold suspends JUDGEMENT, not the floor test above it: landing during the hold is exactly the
	-- outcome the placement wanted, and it is the anchor every later correction depends on.
	if os.clock() < entry.heldUntil then
		entry.airborneFor = 0
		return
	end
	if root.AssemblyLinearVelocity.Y <= -DESCEND_RATE then
		entry.airborneFor = 0 -- falling, which is the only honest way to be in the air
		return
	end

	entry.airborneFor += dt
	if entry.airborneFor < HOVER_SECONDS or exempt(player) then
		return
	end
	if not entry.grounded and os.clock() - entry.groundlessSince < UNGROUNDED_GRACE then
		entry.airborneFor = 0
		return
	end
	correct(player, entry, character, root)
end

function FlightGuard:Start()
	Players.PlayerRemoving:Connect(function(player)
		entries[player] = nil
	end)
	-- A respawn is a new body with no history: the old grounded pose belongs to wherever they died,
	-- and putting a fresh character back on it would be the guard doing the teleporting. Corrections
	-- deliberately stay.
	local function bind(player: Player)
		PlayerConns.track(player, player.CharacterAdded:Connect(function()
			local entry = entryFor(player)
			entry.grounded = nil
			entry.groundlessSince = os.clock()
			entry.airborneFor = 0
		end))
	end
	for _, player in Players:GetPlayers() do
		bind(player)
	end
	Players.PlayerAdded:Connect(bind)

	task.spawn(function()
		while true do
			local dt = task.wait(POLL)
			if workspace:GetAttribute(ENABLED_ATTR) ~= false then
				for _, player in Players:GetPlayers() do
					step(player, dt)
				end
			end
		end
	end)
end

return FlightGuard
