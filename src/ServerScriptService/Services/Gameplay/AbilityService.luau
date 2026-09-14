--!strict
--@title: AbilityService
--[[@description:
	Server-side ability validation and cooldown gate. The driver client applies the effect to its own
	kart state; the server only decides whether the cast happens and broadcasts AbilityActivated.
]]

local Players = game:GetService("Players")
local ServerScriptService = game:GetService("ServerScriptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local AdminAuth = Import("AdminAuth")
local QuestService = Import("QuestService")
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local AbilityShopConfig = require(ReplicatedStorage.Config.AbilityShopConfig)
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)
local CatalogKinds = require(ReplicatedStorage.Config.CatalogKinds)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local Analytics = Import("Analytics")
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)
local Network = require(ReplicatedStorage.Scripts.Network)
local AbilitySlotConfig = require(ReplicatedStorage.Scripts.Abilities.Util.AbilitySlotConfig)
local KartAnim = require(ReplicatedStorage.Scripts.Kart.KartAnim)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Zones = require(ReplicatedStorage.Scripts.Zones)
local StockShopConfig = require(ReplicatedStorage.Config.StockShopConfig)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local KartHealthConfig = require(ReplicatedStorage.Config.KartHealthConfig)
local ActionFeed = require(ReplicatedStorage.Scripts.ActionFeed)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)

local AbilityService = {}

-- TWO CLOCKS, NOT ONE: `cooldowns` is the ability's own recharge, `holds` an external lock (the
-- tutorial). Merged, a hold overwrites a running recharge and its release grants a free press.
local cooldowns: { [Player]: { [string]: number } } = {}
local holds: { [Player]: { [string]: number } } = {}
-- PAUSED READOUT, not a third gate: holds the digits still; the recharge under it keeps running.
local frozen: { [Player]: { [string]: number } } = {}
-- Casts still IN USE; the recharge is already booked from `endsAt`, this only lets reportFinished
-- rebook it from an earlier ending.
local active: { [Player]: { [string]: { castAt: number, endsAt: number, cd: number, share: number } } } = {}
local cooldownScale: { [Player]: number } = {} -- admin cooldown%: 1 = normal, 0 = instant

-- Fired for a REAL player cast only — bots and forceActivate never reach it.
local castListeners: { (Player, string) -> () } = {}

function AbilityService.onCast(fn: (player: Player, abilityId: string) -> ())
	table.insert(castListeners, fn)
end

-- The ONE remote where a client packet becomes N (re-fired to every other viewer in the layer), so a
-- full grid spamming it costs grid x (grid-1) / interval events per second. Keep this window wide.
local ANIM_RELAY_MIN_INTERVAL = 0.4
local animRelayLast: { [Player]: number } = {}

-- Set by Match for the length of one race; empty is the normal state of the whole game.
local bannedFor: { [number]: { [string]: boolean } } = {}

-- Repairs the rack on the spot: a player who never opens the picker would otherwise race with what
-- the last match left equipped.
function AbilityService.setBans(player: Player, ids: { string }?)
	if not ids or #ids == 0 then
		bannedFor[player.UserId] = nil
		return
	end
	local set: { [string]: boolean } = {}
	for _, id in ids do
		set[id] = true
	end
	bannedFor[player.UserId] = set
	AbilityService.normalizeLoadout(player)
end

function AbilityService.isBanned(player: Player, abilityId: string): boolean
	local set = bannedFor[player.UserId]
	return set ~= nil and set[abilityId] == true
end

-- KEYED: lockers overlap (a football match during a Force event), and a slot is locked if ANY of them
-- claims it. A single holder had whichever registered last silently replace the other.
-- A hook answers with ONE slot, or a list of them: the tutorial withholds every slot it has not
-- reached yet, which is two of three in the first round.
type SlotLock = (Player) -> (number | { number })?
local slotLockHooks: { [string]: SlotLock } = {}
function AbilityService.setSlotLockHook(key: string, fn: SlotLock?)
	slotLockHooks[key] = fn
end

local function slotLocked(player: Player, slot: number): boolean
	for _, fn in slotLockHooks do
		local ok, locked = pcall(fn, player)
		if ok then
			if locked == slot then
				return true
			elseif type(locked) == "table" and table.find(locked, slot) then
				return true
			end
		end
	end
	return false
end

local function ensureRemote(name: string): RemoteEvent
	return Network.getRemoteEvent(name)
end

local function getCooldownScale(player: Player): number
	return cooldownScale[player] or 1
end

-- THE TUTORIAL RUNS AT FULL PRICE: the admin cooldown scale is deliberately not applied to it, or
-- "you used it" becomes indistinguishable from "it recharged".
local function cooldownFor(player: Player, cfg: any): number
	if player:GetAttribute("InTutorial") == true then
		local override = TutorialConfig.AbilityCooldowns and TutorialConfig.AbilityCooldowns[cfg.Id]
		if type(override) == "number" and override > 0 then
			return override
		end
		return cfg.BaseCooldown or cfg.Cooldown
	end
	return cfg.Cooldown * getCooldownScale(player)
end

-- How much of an ability's declared in-use window its recharge waits out; at 1 the longest abilities
-- pay their whole run twice over.
local ACTIVE_SHARE = 0.5

local function chargeableActive(seconds: number, share: number?): number
	return math.round(seconds * (share or ACTIVE_SHARE))
end

-- ActiveShare = 1 where the window IS the ability (BalloonBoost's float), so the recharge must not
-- run underneath it.
local function activeShareOf(cfg: any): number
	local share = cfg.ActiveShare
	return if type(share) == "number" then math.clamp(share, 0, 1) else ACTIVE_SHARE
end

local function activeSecondsFor(player: Player, cfg: any): number
	local secs = cfg.ActiveSeconds
	if type(secs) ~= "number" or secs <= 0 then return 0 end
	-- The tutorial's pacing assumes the bar comes back on the cooldown the coach quoted.
	if player:GetAttribute("InTutorial") == true then return 0 end
	return chargeableActive(secs, activeShareOf(cfg)) * getCooldownScale(player)
end

local function getCooldown(player: Player, id: string): number
	local pc = cooldowns[player]
	if not pc then return 0 end
	return pc[id] or 0
end

local function getHold(player: Player, id: string): number
	local ph = holds[player]
	if not ph then return 0 end
	return ph[id] or 0
end

local function getFrozen(player: Player, id: string): number
	local pf = frozen[player]
	if not pf then return 0 end
	return pf[id] or 0
end

-- The ONE answer the gate, the mirror and the HUD all use, so none can describe a different slot.
local function readyAt(player: Player, id: string): number
	return math.max(getCooldown(player, id), getHold(player, id))
end

-- ANY live hold counts, even one shorter than the recharge underneath it: comparing the two
-- (`hold > cooldown`) makes the flag flip mid-lesson and the locked card start drawing a countdown.
local function isHeld(player: Player, id: string): boolean
	return getHold(player, id) > os.clock()
end

-- SPECTATOR MIRROR — a spectator receives none of the driver's remotes, so the loadout and cooldowns
-- ride the KART as attributes. Server TIME, not os.clock: the reader is another machine.
local SLOT_ATTR = { "Ability1", "Ability2", "Ability3" }
local SLOT_CD_ATTR = { "Cd1Until", "Cd2Until", "Cd3Until" }
local SLOT_HOLD_ATTR = { "Cd1Held", "Cd2Held", "Cd3Held" }
-- A STAMP, not a flag, so it expires on the reader's own clock: the mirror is only written on change.
local SLOT_FROZEN_ATTR = { "Cd1Frozen", "Cd2Frozen", "Cd3Frozen" }

local function kartOf(player: Player): Instance?
	return Karts.findByOwner(player.UserId)
end

-- Call at EVERY spawn: a mid-race respawn builds a whole new model, which carries none of the
-- cooldowns the gate it mirrors kept running through the death.
function AbilityService.stampLoadout(player: Player, kart: Instance?)
	local model = kart or kartOf(player)
	if not model then
		return
	end
	local loadout = DataService:Get(player, "EquippedAbilities")
	local now = os.clock()
	for i, attrName in SLOT_ATTR do
		local raw = if type(loadout) == "table" then loadout[i] else nil
		local id = if type(raw) == "string" and #raw > 0 then raw else nil
		model:SetAttribute(attrName, id)
		local remain = if id then readyAt(player, id) - now else 0
		model:SetAttribute(SLOT_CD_ATTR[i], if remain > 0 then workspace:GetServerTimeNow() + remain else nil)
		model:SetAttribute(SLOT_HOLD_ATTR[i], if id and isHeld(player, id) then true else nil)
		local freeze = if id then getFrozen(player, id) - now else 0
		model:SetAttribute(SLOT_FROZEN_ATTR[i], if freeze > 0 then workspace:GetServerTimeNow() + freeze else nil)
	end
end

-- A bot owns no profile and no cooldown gate, so BotDriver stamps the same slot attributes by hand.
-- `cdSeconds[i]` pairs with `ids[i]`; a bot carries a clock per ability, not one for the rack.
function AbilityService.stampBotLoadout(kart: Instance, ids: { string }, cdSeconds: { number }?)
	local serverNow = workspace:GetServerTimeNow()
	for i, attrName in SLOT_ATTR do
		local id = ids[i]
		kart:SetAttribute(attrName, id)
		local remain = if id and cdSeconds then cdSeconds[i] else nil
		kart:SetAttribute(SLOT_CD_ATTR[i],
			if remain and remain > 0 then serverNow + remain else nil)
		-- Clear rather than skip: the kart may be a reused one carrying a stale flag.
		kart:SetAttribute(SLOT_HOLD_ATTR[i], nil)
		kart:SetAttribute(SLOT_FROZEN_ATTR[i], nil)
	end
end

-- Call from every path that changes either clock, or the mirror describes a slot the gate would not.
local function publish(player: Player, id: string)
	local model = kartOf(player)
	if not model then
		return
	end
	local remain = readyAt(player, id) - os.clock()
	local endsAt = if remain > 0 then workspace:GetServerTimeNow() + remain else nil
	local held = if isHeld(player, id) then true else nil
	local freeze = getFrozen(player, id) - os.clock()
	local frozenUntil = if freeze > 0 then workspace:GetServerTimeNow() + freeze else nil
	local wrote = false
	for i, attrName in SLOT_ATTR do
		if model:GetAttribute(attrName) == id then
			model:SetAttribute(SLOT_CD_ATTR[i], endsAt)
			model:SetAttribute(SLOT_HOLD_ATTR[i], held)
			model:SetAttribute(SLOT_FROZEN_ATTR[i], frozenUntil)
			wrote = true
		end
	end
	if wrote or not DataService:Get(player, "EquippedAbilities") then
		return
	end
	-- No slot attributes yet, so the state had nowhere to land — and a missing attribute reads as
	-- "ready" to a bar that trusts this mirror.
	AbilityService.stampLoadout(player, model)
end

local function setCooldown(player: Player, id: string, untilTime: number)
	local pc = cooldowns[player]
	if not pc then
		pc = {}
		cooldowns[player] = pc
	end
	pc[id] = untilTime
	publish(player, id)
end

-- Display only (0 clears): the recharge underneath keeps running and every gate still reads readyAt.
local function setFrozen(player: Player, id: string, untilTime: number)
	local pf = frozen[player]
	if untilTime <= os.clock() then
		if pf then
			pf[id] = nil
		end
	else
		if not pf then
			pf = {}
			frozen[player] = pf
		end
		pf[id] = untilTime
	end
	publish(player, id)
end

-- `untilTime` of 0 releases the lock and leaves whatever recharge was running underneath.
local function setHold(player: Player, id: string, untilTime: number)
	local ph = holds[player]
	if untilTime <= os.clock() then
		if ph then
			ph[id] = nil
		end
	else
		if not ph then
			ph = {}
			holds[player] = ph
		end
		ph[id] = untilTime
	end
	publish(player, id)
end

-- Hold an ability unavailable, or release it (seconds = 0) — RELEASING IS NOT "cooldown zero": it
-- leaves the ability's own recharge running. Deliberately unscaled: a duration the caller chose.
function AbilityService.holdAbility(player: Player, abilityId: string, seconds: number)
	if type(abilityId) ~= "string" or #abilityId == 0 then
		return
	end
	local dur = math.max(seconds, 0)
	setHold(player, abilityId, os.clock() + dur)
	ensureRemote("AbilityCooldownSet"):FireClient(player, abilityId,
		math.max(readyAt(player, abilityId) - os.clock(), 0), isHeld(player, abilityId))
end

-- Castable RIGHT NOW: lock and recharge dropped together. Distinct from releasing a hold, which
-- deliberately leaves a recharge running; this explicitly grants the press.
function AbilityService.readyAbility(player: Player, abilityId: string)
	if type(abilityId) ~= "string" or #abilityId == 0 then
		return
	end
	local pc = cooldowns[player]
	if pc then
		pc[abilityId] = nil
	end
	local ph = holds[player]
	if ph then
		ph[abilityId] = nil
	end
	-- A finish report landing after this would otherwise re-arm the recharge just cleared.
	local pa = active[player]
	if pa then
		pa[abilityId] = nil
	end
	local pf = frozen[player]
	if pf then
		pf[abilityId] = nil
	end
	publish(player, abilityId)
	ensureRemote("AbilityCooldownSet"):FireClient(player, abilityId, 0, false)
end

-- The LOCK alone, ignoring any recharge under it: the tutorial tops holds up as they decay, and
-- measuring the effective time instead leaves a long-recharge slot never topped up.
function AbilityService.holdLeft(player: Player, abilityId: string): number
	if type(abilityId) ~= "string" or #abilityId == 0 then
		return 0
	end
	return math.max(getHold(player, abilityId) - os.clock(), 0)
end

-- The activation context only selects which VARIANT/combo an ability runs; it never gates security,
-- so client trust here is low-stakes.
local NEUTRAL_ACT = {
	steer = 0, throttle = false, brake = false, drift = false, shift = false,
	airborne = false, grounded = true, justJumped = false, driftTier = 0,
	speed = 0, boosting = false, yaw = 0, velDirAngle = 0, aimTime = 0,
}

-- `aimTime` is the one act field that decides who gets hit (targeting rewinds to it). Client-safe
-- because it only names an instant into the server's own pose history, clamped to MAX_REWIND.
local function clampAimTime(raw: any): number
	local now = workspace:GetServerTimeNow()
	if type(raw) ~= "number" or raw ~= raw or raw <= 0 then
		return now -- absent (HUD paths, bots, force-casts) = resolve live
	end
	return math.clamp(raw, now - KartRegistry.MAX_REWIND, now)
end

local function sanitizeAct(raw: any)
	if type(raw) ~= "table" then return NEUTRAL_ACT end
	local function num(v: any): number
		return if type(v) == "number" and v == v then v else 0
	end
	return {
		aimTime = clampAimTime(raw.aimTime),
		steer = math.clamp(num(raw.steer), -1, 1),
		throttle = raw.throttle == true,
		brake = raw.brake == true,
		drift = raw.drift == true,
		shift = raw.shift == true,
		airborne = raw.airborne == true,
		grounded = raw.grounded == true,
		justJumped = raw.justJumped == true,
		driftTier = math.clamp(math.floor(num(raw.driftTier)), 0, 5),
		speed = math.clamp(num(raw.speed), 0, 1000),
		boosting = raw.boosting == true,
		yaw = num(raw.yaw),
		velDirAngle = num(raw.velDirAngle),
	}
end

-- Kart MatchId first, so bots and sim karts with no Player resolve; "" = free-roam, seen by all.
local function layerForOwner(ownerUserId: number): string
	local kart = Karts.findByOwner(ownerUserId)
	if kart then
		return Karts.layer(kart)
	end
	local p = Players:GetPlayerByUserId(ownerUserId)
	return if p then MatchLayer.viewLayer(p) else ""
end

-- Layer-scoped: a cast in M1 is never shown to viewers in M2. `castId` is echoed to the caster ALONE
-- so it can drop this copy as the echo of what it already played at the keypress (AbilityPredict).
local function fireActivated(remote: RemoteEvent, ownerUserId: number, abilityId: string, forcedVictimId: number?, act: any, castId: number?)
	local layer = layerForOwner(ownerUserId)
	for _, p in Players:GetPlayers() do
		if MatchLayer.hears(layer, MatchLayer.viewLayer(p)) then
			remote:FireClient(p, ownerUserId, abilityId, forcedVictimId, act,
				if p.UserId == ownerUserId then castId else nil)
		end
	end
end

-- The ram must stay SERVER-granted (RamUntil on the kart): the fling is applied victim-side, so a
-- client-asserted flag lets a modified client plow through everyone. See docs/anticheat.md.
local function grantRamWindow(ownerUserId: number, cfg: any)
	local window = cfg.RamWindow
	if not window then
		return
	end
	local kart = Karts.findByOwner(ownerUserId)
	if not kart then
		return
	end
	if window.RequiresDrift then
		-- The server's own copy of the drift state, not the client's activation context.
		local state = KartRegistry.stateByModel(kart)
		if not (state and state.drift) then
			return
		end
	end
	kart:SetAttribute("RamUntil", workspace:GetServerTimeNow() + window.Duration)
end

-- Routine gates fire on ordinary presses, so they only speak under Kart_AbilityLog; every other
-- reason is a real "why can't I cast" and always logs. Rate-limited per player+reason.
local ROUTINE_REFUSAL: { [string]: boolean } = { cooldown = true, ["no-target"] = true, parked = true, ["race-over"] = true,
	wrecked = true }
local REFUSAL_LOG_GAP = 2
local lastRefusal: { [string]: number } = {}

local function refuse(player: Player, abilityId: string, why: string, cd: number?): (boolean, string, number)
	if not ROUTINE_REFUSAL[why] or workspace:GetAttribute("Kart_AbilityLog") == true then
		local key = player.UserId .. "|" .. why
		local now = os.clock()
		if now - (lastRefusal[key] or -math.huge) >= REFUSAL_LOG_GAP then
			lastRefusal[key] = now
			local kart = Karts.findByOwner(player.UserId)
			warn(string.format(
				"[AbilityService] %s cannot cast %s: %s | Zone=%s MatchId=%s InTraining=%s Locked=%s Parked=%s",
				player.Name, tostring(abilityId), why,
				tostring(player:GetAttribute("Zone")), tostring(player:GetAttribute("MatchId")),
				tostring(player:GetAttribute("InTraining")), tostring(player:GetAttribute("AbilitiesLocked")),
				tostring(kart and kart:GetAttribute("Parked"))))
		end
	end
	return false, why, cd or 0
end

function AbilityService.tryActivate(player: Player, abilityId: string, act: any?, castId: number?): (boolean, string?, number)
	local matchId = player:GetAttribute("MatchId")
	local inMatch = MatchLayer.isMatch(matchId)
	if player:GetAttribute("InTraining") ~= true and not inMatch then
		return refuse(player, abilityId, "not-racing", 0)
	end
	-- The flag names the match that raised it, so a lock stranded by a match that failed to tear down
	-- cannot refuse casts in the player's next race.
	if inMatch and player:GetAttribute("AbilitiesLocked") == matchId then
		return refuse(player, abilityId, "race-over", 0)
	end
	-- Training outranks Garage, so InTraining never drops while the showroom is open and the gate
	-- above still passes. Client-asserted, but lying only buys casting in training.
	if player:GetAttribute(Zones.GARAGE_ATTR) == true then
		return refuse(player, abilityId, "in-garage", 0)
	end
	-- Parked clears at GO; training / free-roam karts are never parked, so this only gates the
	-- pre-GO countdown window.
	local ownKart = Karts.findByOwner(player.UserId)
	if ownKart and ownKart:GetAttribute("Parked") == true then
		-- SELF-HEAL when the race is demonstrably running: a kart entering the scene around the GO beat
		-- can miss the unlock sweep, and "parked" for a whole race is unrecoverable.
		local scene = if inMatch then MatchScene.scene(matchId :: string) else nil
		if scene and scene:GetAttribute("Phase") == "Racing" then
			warn(string.format("[AbilityService] %s parked mid-race (%s) -- unlocking their kart",
				player.Name, tostring(matchId)))
			-- By path, NOT Import("KartService"): that name is a FOLDER and Import indexes by FILE name.
			require(ServerScriptService.Services.KartService.Main):SetLockedForRound(ownKart, false)
		else
			return refuse(player, abilityId, "parked", 0)
		end
	end
	-- CastGate refuses the same window client-side, so a press during a wreck is never predicted.
	if ownKart and KartHealthConfig.wreckCastBlocked(ownKart, workspace:GetServerTimeNow()) then
		return refuse(player, abilityId, "wrecked", 0)
	end
	if not DataService:GetProfile(player) then
		return refuse(player, abilityId, "no-profile", 0)
	end
	local cfg = AbilityConfigs.get(abilityId)
	if not cfg then
		return refuse(player, abilityId, "unknown-ability", 0)
	end
	if cfg.Disabled then
		return refuse(player, abilityId, "disabled", 0)
	end
	local owned = DataService:Get(player, "OwnedAbilities")
	local ownsIt = type(owned) == "table" and table.find(owned, abilityId) ~= nil
	-- Admin-only abilities are OWNERSHIP-gated, not rank-gated: only an admin gift puts one in a
	-- profile, and that hand-over is the permission.
	if cfg.AdminOnly and not ownsIt and not AdminAuth.isAdmin(player) then
		return refuse(player, abilityId, "admin-only", 0)
	end
	-- The stock shelf LENDS what it carries, so casting is gated on access rather than ownership.
	if not (ownsIt or AbilityService.hasAccess(player, abilityId)) then
		return refuse(player, abilityId, "not-owned", 0)
	end
	-- The legacy single EquippedAbility only speaks for a profile that predates the array: consulted
	-- alongside a live array, a stale slot-1 mirror authorises casts the rack no longer holds.
	local loadout = DataService:Get(player, "EquippedAbilities")
	local equipped = if type(loadout) == "table"
		then table.find(loadout, abilityId) ~= nil
		else DataService:Get(player, "EquippedAbility") == abilityId
	if not equipped then
		return refuse(player, abilityId, "not-equipped", 0)
	end
	local now = os.clock()
	local cdUntil = readyAt(player, abilityId)
	if cdUntil > now then
		return refuse(player, abilityId, "cooldown", cdUntil - now)
	end
	-- CanActivate and the dispatch below must BOTH rewind to this: a range gate judged against the
	-- live world rejects casts the cast itself would have landed.
	local aimTime = if type(act) == "table" then tonumber(act.aimTime) else nil
	-- Runs BEFORE setCooldown so a no-op cast isn't punished with a lockout.
	if cfg.CanActivate then
		local ok, reason = Karts.withRewind(aimTime, function()
			return cfg.CanActivate(player.UserId)
		end)
		-- A target-less offensive cast is let through so abilities are testable solo (it fires and hits
		-- nobody). Widens only where a MISSING TARGET is forgiven, never who can be hit.
		local soloTestBypass = (workspace:GetAttribute("AbilityDevMode") == true
				or player:GetAttribute("InTraining") == true)
			and (reason == nil or reason == "no-target")
		if not ok and not soloTestBypass then
			return refuse(player, abilityId, reason or "no-target", 0)
		end
	end
	local cdDuration = cooldownFor(player, cfg)
	-- THE RECHARGE STARTS WHEN THE ABILITY IS DONE, not when it was pressed. Booked at the worst case;
	-- a ReportsFinish ability that ends early rebooks it forward (reportFinished).
	local activeDur = activeSecondsFor(player, cfg)
	setCooldown(player, abilityId, now + activeDur + cdDuration)
	if activeDur > 0 and activeShareOf(cfg) >= 1 then
		setFrozen(player, abilityId, now + activeDur)
	end
	if activeDur > 0 and cfg.ReportsFinish then
		local pa = active[player]
		if not pa then
			pa = {}
			active[player] = pa
		end
		pa[abilityId] = { castAt = now, endsAt = now + activeDur, cd = cdDuration, share = activeShareOf(cfg) }
	end
	local useAct = act or NEUTRAL_ACT
	local activatedRemote = ensureRemote("AbilityActivated")
	fireActivated(activatedRemote, player.UserId, abilityId, nil, useAct, castId)
	grantRamWindow(player.UserId, cfg)
	ActionFeed.reportCast(player.UserId, abilityId)
	QuestService.AddProgress(player, "abilities", 1)
	for _, fn in castListeners do
		task.spawn(fn, player, abilityId)
	end
	if cfg.OnServerActivated then
		local ok, err = pcall(cfg.OnServerActivated, player.UserId, { act = useAct })
		if not ok then
			warn(string.format("[AbilityService] OnServerActivated for %s errored: %s", abilityId, tostring(err)))
		end
	end
	-- The EFFECTIVE wait, so the refusal toast and the HUD ring quote the number the gate holds.
	return true, nil, activeDur + cdDuration
end

-- Fired by the caster's own client for a ReportsFinish ability whose real duration only that machine
-- knows. Trust is a non-issue: a report can only bring the recharge forward, so lying costs the liar.
function AbilityService.reportFinished(player: Player, abilityId: string)
	local pa = active[player]
	if not pa then return end
	local entry = pa[abilityId]
	if not entry then return end
	pa[abilityId] = nil
	local now = os.clock()
	if now >= entry.endsAt then return end -- the window already ran out; the booked recharge stands
	-- Charge the same share of what the cast really ran that the booking charged of the worst case.
	local startAt = entry.castAt + chargeableActive(now - entry.castAt, entry.share) * getCooldownScale(player)
	setFrozen(player, abilityId, 0) -- the recharge is running from here, so let the readout count
	setCooldown(player, abilityId, startAt + entry.cd)
	ensureRemote("AbilityCooldownSet"):FireClient(player, abilityId,
		math.max(readyAt(player, abilityId) - now, 0), isHeld(player, abilityId))
end

-- forceActivate's context. `ownerUserId` is who is treated as the CASTER; `forcedVictimId` names an
-- explicit victim for offensive shapes, so "apply ability to X" always lands on X. The admin gate is
-- the caller's (AdminActions), not this service's.
export type ForceCtx = { forcedVictimId: number?, act: any? }
-- 0 = instant. Cleared on leave.
function AbilityService.setCooldownScale(player: Player, scale: number)
	cooldownScale[player] = if scale == 1 then nil else math.clamp(scale, 0, 5)
end

-- Deliberately NOT part of PlayerReset.apply: that runs on every kart spawn, which would turn a
-- respawn into a free cooldown reset. See PlayerReset.onZoneChanged.
function AbilityService.clearCooldowns(player: Player)
	cooldowns[player] = nil
	active[player] = nil
	-- A hold that outlived the race that placed it has no coach left to release it.
	holds[player] = nil
	frozen[player] = nil
end

-- Put every equipped ability on cooldown at GO, so nobody dumps their strongest on the pack before
-- the first corner. Match calls this per member; bots get the equivalent grace in BotDriver.release.
function AbilityService.primeRaceStart(player: Player)
	local loadout = DataService:Get(player, "EquippedAbilities")
	if type(loadout) ~= "table" then
		return
	end
	local now = os.clock()
	local sync = ensureRemote("AbilityCooldownSet")
	local primed: { [string]: boolean } = {}
	for _, id in loadout do
		if type(id) == "string" and not primed[id] then
			primed[id] = true
			local cfg = AbilityConfigs.get(id)
			if cfg and not cfg.Disabled then
				local dur = cooldownFor(player, cfg)
				if dur > 0 then
					setCooldown(player, id, now + dur)
					-- Effective, not `dur`: a hold may sit on this slot, and the bar must never be told a
					-- shorter time than the gate will enforce.
					sync:FireClient(player, id, math.max(readyAt(player, id) - os.clock(), 0), isHeld(player, id))
				end
			end
		end
	end
end

-- Stamped at GO rather than at the finish, so a DNF or mid-race disconnect still counts as "what you
-- played". Only the two race paths call it, which is what keeps training out of it.
function AbilityService.recordRaceLoadout(player: Player)
	local loadout = DataService:Get(player, "EquippedAbilities")
	if type(loadout) ~= "table" or #loadout == 0 then
		return
	end
	DataService:Set(player, "LastMatchAbilities", table.clone(loadout))
end

-- A clientless owner (a server-driven bot) has no AbilityClient to run cfg.Apply, so BotDriver
-- registers a hook here to run the driver-half against the bot's server sim instead.
local botApplyHook: ((number, string, any) -> ())? = nil
function AbilityService.setBotApplyHook(fn: (number, string, any) -> ())
	botApplyHook = fn
end

-- Mirrors the KartAnimRelay rebroadcast, minus the sender exclusion: a bot has no client of its own.
function AbilityService.broadcastBotAnim(ownerId: number, anim: any)
	local clean = KartAnim.sanitize(anim)
	if not clean then
		return
	end
	local relay = ensureRemote("KartAnimRelay")
	local layer = layerForOwner(ownerId)
	for _, p in Players:GetPlayers() do
		if MatchLayer.hears(layer, MatchLayer.viewLayer(p)) then
			relay:FireClient(p, ownerId, clean)
		end
	end
end

function AbilityService.forceActivate(ownerUserId: number, abilityId: string, ctx: ForceCtx?): (boolean, string?)
	local cfg = AbilityConfigs.get(abilityId)
	if not cfg then
		return false, "unknown-ability"
	end
	local forcedVictimId = ctx and ctx.forcedVictimId

	-- Running CanActivate also populates the per-ability target lock, so the server effect and every
	-- client's VFX agree on one victim instead of each re-picking nearest.
	if cfg.CanActivate and not forcedVictimId then
		local pok, canOk, reason = pcall(cfg.CanActivate, ownerUserId)
		if pok and canOk == false then
			return false, reason or "no-target"
		end
	end

	local act = (ctx and ctx.act) or NEUTRAL_ACT
	local activatedRemote = ensureRemote("AbilityActivated")
	fireActivated(activatedRemote, ownerUserId, abilityId, forcedVictimId, act)
	-- With a forced victim the owner is the admin, not the kart the ability lands on.
	if not forcedVictimId then
		grantRamWindow(ownerUserId, cfg)
	end
	ActionFeed.reportCast(ownerUserId, abilityId) -- bots cast through here too

	if cfg.OnServerActivated then
		local serverCtx = { forcedVictimId = forcedVictimId, act = act }
		local ok, err = pcall(cfg.OnServerActivated, ownerUserId, serverCtx)
		if not ok then
			warn(string.format("[AbilityService] forced OnServerActivated for %s errored: %s",
				abilityId, tostring(err)))
		end
	end

	-- Driver-only Apply only makes sense where owner == victim.
	if cfg.Apply and not forcedVictimId then
		local target = Players:GetPlayerByUserId(ownerUserId)
		if target then
			ensureRemote("AbilityForceApply"):FireClient(target, abilityId)
		elseif botApplyHook then
			botApplyHook(ownerUserId, abilityId, act) -- clientless bot: run the driver-half on its server sim
		end
	end

	return true, nil
end

-- OwnedAbilities is deliberately left untouched: re-enabling an ability later needs no migration.
local function scrubLoadout(player: Player)
	local fallback = "Jump"
	local owned = DataService:Get(player, "OwnedAbilities")
	if type(owned) == "table" then
		for _, id in owned do
			if type(id) == "string" and not AbilityConfigs.isDisabled(id) and not AbilityConfigs.isAdminOnly(id) then
				fallback = id
				break
			end
		end
	end
	local loadout = DataService:Get(player, "EquippedAbilities")
	if type(loadout) == "table" then
		local clean = table.clone(loadout)
		local changed = false
		for i, id in clean do
			if type(id) ~= "string" or AbilityConfigs.isDisabled(id) then
				clean[i] = fallback
				changed = true
			end
		end
		if changed then
			DataService:Set(player, "EquippedAbilities", clean)
			DataService:Set(player, "EquippedAbility", clean[1])
		end
	end
	local single = DataService:Get(player, "EquippedAbility")
	if type(single) == "string" and AbilityConfigs.isDisabled(single) then
		DataService:Set(player, "EquippedAbility", fallback)
	end
end

-- Must agree with PriceConfig's 0-cost block: an id priced 0 but missing here is a "free" ability
-- nobody is given, and one here but priced is granted for nothing.
local STARTER_ABILITIES = { "TNTDrop", "NitroBoost", "Shield" }

local function castableId(id: any): boolean
	return type(id) == "string" and #id > 0 and AbilityConfigs.get(id) ~= nil and not AbilityConfigs.isDisabled(id)
end

-- nil for the lobby and for training, neither of which is a mode.
local function modeOf(player: Player): string?
	local matchId = player:GetAttribute("MatchId")
	if not MatchLayer.isMatch(matchId) then
		return nil
	end
	local scene = MatchScene.scene(matchId :: string)
	local mode = scene and scene:GetAttribute("Mode")
	return if typeof(mode) == "string" then mode else nil
end

-- StockShopConfig.lendsIn is the one place the "where does a loan count" rule is written.
local function loanCounts(player: Player): boolean
	return StockShopConfig.lendsIn(modeOf(player), player:GetAttribute("InTutorial") == true)
end

-- THE LOADOUT INVARIANT: a fixed-width rack, never a list — every slot holds a castable ability and
-- no two hold the same one. Breaking it never errors; it renders as cards that refuse to fire.
function AbilityService.normalizeLoadout(player: Player): ({ string }, { { lost: string, gained: string } })
	if not DataService:GetProfile(player) then
		return {}, {}
	end
	local current = DataService:Get(player, "EquippedAbilities")
	current = if type(current) == "table" then current else {}
	-- A saved rack (Jump in slot 1) would skip the lessons: round 1 only opens slot 1, and it must be Nitro.
	local inTutorial = player:GetAttribute("InTutorial") == true
	if inTutorial then
		current = table.clone(TutorialConfig.RecommendedAbilities)
	end

	-- What may FILL a hole: owned, alive, never admin-only. An already-equipped admin-only ability is
	-- preserved below; it is just never handed out as filler.
	local pool: { string } = {}
	local ownsIt: { [string]: boolean } = {}
	local owned = DataService:Get(player, "OwnedAbilities")
	local reachable = if type(owned) == "table" then table.clone(owned) else {}
	-- A loaned ability counts as reachable until the shelf turns over, which is what takes it back out
	-- of the rack (StockShopService.refresh calls this for everyone then).
	local okLoan, loaned = pcall(function()
		return Import("StockShopService").loanedIds(player)
	end)
	if not loanCounts(player) then
		okLoan = false -- ranked / tutorial racks are repaired from what the player OWNS, nothing else
	end
	if okLoan and type(loaned) == "table" then
		for _, id in loaned do
			if not table.find(reachable, id) then
				table.insert(reachable, id)
			end
		end
	end
	-- A rental is reachable on the same terms until it runs out (TempAbilityService's sweep calls this).
	if loanCounts(player) then
		for _, id in Import("TempAbilityService").activeIds(player) do
			if not table.find(reachable, id) then
				table.insert(reachable, id)
			end
		end
	end
	for _, id in reachable do
		if castableId(id) and not AbilityService.isBanned(player, id)
			and (not inTutorial or table.find(TutorialConfig.AllowedAbilities, id)) then
			ownsIt[id] = true
			if not AbilityConfigs.isAdminOnly(id) and not table.find(pool, id) then
				table.insert(pool, id)
			end
		end
	end
	for _, id in STARTER_ABILITIES do
		if castableId(id) and not AbilityService.isBanned(player, id) and not table.find(pool, id) then
			ownsIt[id] = true
			table.insert(pool, id) -- grantStarters means these are owned; belt and braces for a torn profile
		end
	end

	local width = AbilitySlotConfig.clampCount(#current)
	local built: { string } = {}
	local taken: { [string]: boolean } = {}
	local lost: { [number]: string } = {}
	local swaps: { { lost: string, gained: string } } = {}
	for i = 1, width do
		local id = current[i]
		-- Ownership, not just castability: a revoked ability left in its slot is a card that refuses
		-- to fire, which reads as a broken HUD rather than as something taken away.
		if castableId(id) and ownsIt[id] and not taken[id] then
			built[i] = id
			taken[id] = true
		elseif type(id) == "string" and #id > 0 and not ownsIt[id] then
			lost[i] = id
		end
	end
	local cursor = 1
	for i = 1, width do
		if built[i] then
			continue
		end
		while cursor <= #pool and taken[pool[cursor]] do
			cursor += 1
		end
		-- Owning fewer distinct abilities than the rack is wide is legitimate (admins widen past 3), so
		-- the last resort repeats rather than leaving a slot empty.
		local pick = pool[cursor] or pool[1] or STARTER_ABILITIES[1]
		built[i] = pick
		taken[pick] = true
		if lost[i] and lost[i] ~= pick then
			table.insert(swaps, { lost = lost[i], gained = pick })
		end
	end

	local changed = #built ~= #current
	for i = 1, width do
		changed = changed or built[i] ~= current[i]
	end
	if changed then
		DataService:Set(player, "EquippedAbilities", built)
		AbilityService.stampLoadout(player) -- a repair mid-race must reach the spectator mirror too
	end
	if DataService:Get(player, "EquippedAbility") ~= built[1] then
		DataService:Set(player, "EquippedAbility", built[1])
	end
	return built, swaps
end

-- ONCE per profile (AbilityOwnershipResetV1): strips a legacy profile that was granted everything
-- free back to the starters, so purchases made after it persist.
local function resetOwnershipOnce(player: Player)
	if not DataService:GetProfile(player) then return end
	if DataService:Get(player, "AbilityOwnershipResetV1") == true then return end
	DataService:Set(player, "OwnedAbilities", table.clone(STARTER_ABILITIES))
	DataService:Set(player, "EquippedAbilities", table.clone(STARTER_ABILITIES))
	DataService:Set(player, "EquippedAbility", "Jump")
	DataService:Set(player, "AbilityOwnershipResetV1", true)
end

-- Additive counterpart to the once-only reset: a profile whose flag is already set would otherwise
-- never receive an ability that became free later.
local function grantStarters(player: Player)
	if not DataService:GetProfile(player) then return end
	local owned = DataService:Get(player, "OwnedAbilities")
	if type(owned) ~= "table" then owned = {} end
	local copy = table.clone(owned)
	local added = false
	for _, id in STARTER_ABILITIES do
		if not table.find(copy, id) then
			table.insert(copy, id)
			added = true
		end
	end
	if added then
		DataService:Set(player, "OwnedAbilities", copy)
	end
end

-- ADMINS ONLY: AbilityDevMode is server-wide (/unlock flips it) and these Sets are permanent, so
-- without the isAdmin check every player on that server keeps the whole paid roster forever.
local function grantAllForTesting(player: Player)
	if workspace:GetAttribute("AbilityDevMode") ~= true then return end
	if not AdminAuth.isAdmin(player) then return end
	if not DataService:GetProfile(player) then return end
	local owned = DataService:Get(player, "OwnedAbilities")
	if type(owned) ~= "table" then owned = {} end
	local copy = table.clone(owned)
	local added = false
	for _, id in AbilityConfigs.playerIds() do
		if not table.find(copy, id) then
			table.insert(copy, id)
			added = true
		end
	end
	if added then
		DataService:Set(player, "OwnedAbilities", copy)
	end
end

function AbilityService.ownsAbility(player: Player, abilityId: string): boolean
	local owned = DataService:Get(player, "OwnedAbilities")
	return type(owned) == "table" and table.find(owned, abilityId) ~= nil
end

-- MAY USE, not owns: every gate asking "can this go on a kart" comes here, while a buy path, the
-- catalogue or an analytics grant must stay on ownsAbility. Nothing here writes the profile.
function AbilityService.hasAccess(player: Player, abilityId: string): boolean
	if AbilityService.ownsAbility(player, abilityId) then
		return true
	end
	if not loanCounts(player) then
		return false -- ranked / tutorial: a rented ability is not a loadout here
	end
	if Import("TempAbilityService").has(player, abilityId) then
		return true -- a 15m/30m/1h rental redeemed out of the inventory
	end
	local ok, loaned = pcall(function()
		return Import("StockShopService").isLoaned(player, abilityId)
	end)
	return ok and loaned == true
end

-- For the paths that don't spend Volts (Robux product, bundle, admin grant). Deliberately does NOT
-- touch the loadout: slotting is the loadout panel's call.
function AbilityService.GrantAbility(player: Player, abilityId: string, source: string?): boolean
	if AbilityConfigs.isDisabled(abilityId) then
		return false
	end
	-- The only `source` that may put an admin-only ability into a profile; every other caller is
	-- generic and would otherwise hand Abilities/Admin/* out.
	if AbilityConfigs.isAdminOnly(abilityId) and source ~= AnalyticsConfig.RewardSource.Admin then
		return false
	end
	if not DataService:GetProfile(player) then
		return false
	end
	local owned = DataService:Get(player, "OwnedAbilities")
	if type(owned) ~= "table" then
		owned = {}
	end
	if table.find(owned, abilityId) then
		-- Unless it is only there on loan: settling the loan IS the grant, or the purchase takes the
		-- payment and hands nothing over.
		if not Import("AdminLoan").settle(player, "OwnedAbilities", abilityId) then
			return false
		end
		Analytics.reward(player, AnalyticsConfig.RewardKind.Ability, abilityId, source or AnalyticsConfig.RewardSource.Purchase)
		return true
	end
	local copy = table.clone(owned)
	table.insert(copy, abilityId)
	DataService:Set(player, "OwnedAbilities", copy)
	Analytics.reward(player, AnalyticsConfig.RewardKind.Ability, abilityId, source or AnalyticsConfig.RewardSource.Purchase)
	return true
end

-- normalizeLoadout is what makes this land rather than just unrecording it.
function AbilityService.RevokeAbility(player: Player, abilityId: string): boolean
	if not DataService:GetProfile(player) then
		return false
	end
	local kept, removed = CatalogKinds.listWithout(DataService:Get(player, "OwnedAbilities"), "Abilities", abilityId)
	if not removed then
		return false
	end
	DataService:Set(player, "OwnedAbilities", kept)
	Analytics.resource(player, AnalyticsConfig.RewardKind.Ability, abilityId, -1, AnalyticsConfig.RewardSource.Admin)
	AbilityService.normalizeLoadout(player)
	return true
end

-- Callable rather than inlined in its remote handler: the stock shelf sells the same abilities at the
-- same price and must not carry a second copy of these rules. Each entry point sends its own reply.
function AbilityService.BuyWithVolts(player: Player, abilityId: string): (boolean, string)
	if AbilityConfigs.isDisabled(abilityId) or AbilityConfigs.isAdminOnly(abilityId) then
		return false, "unavailable"
	end
	if not DataService:GetProfile(player) then
		return false, "no-profile"
	end
	local owned = DataService:Get(player, "OwnedAbilities")
	if type(owned) ~= "table" then owned = {} end
	-- An ADMIN LOAN sits in the owned list without having been bought, and refusing it as already-owned
	-- makes the event shelf unsellable to exactly the people it was pinned there for.
	local loaned = Import("AdminLoan").holds(player, "OwnedAbilities", abilityId)
	-- Owning it is not a refusal: a second copy is bought as a TOKEN to gift or trade.
	local spare = table.find(owned, abilityId) ~= nil and not loaned
	local price = AbilityShopConfig.priceOf(abilityId)
	if price <= 0 then
		return false, "not-for-sale" -- priced means sellable; see KartShopService.buySkin
	end
	local volts = tonumber(DataService:Get(player, "Coins")) or 0
	if volts < price then
		return false, "not-enough-volts"
	end
	-- Enforced here rather than at one caller: the garage's ability tab sells the same catalogue by id
	-- and would otherwise ignore the shelf entirely. Lazy Import to break the sibling-service cycle.
	if not Import("StockShopService").canBuy(player, abilityId) then
		return false, "not-on-shelf"
	end
	Analytics.funnel(player, "Purchase", "PromptShown", {
		currency = AnalyticsConfig.CURRENCY_SOFT,
		itemKind = "ability",
		itemId = abilityId,
	})
	DataService:Increment(player, "Coins", -price)
	Analytics.spentVolts(player, price, AnalyticsConfig.Transaction.AbilityPurchase, abilityId)
	if spare then
		-- The mint is what they paid for, so a full backpack is a refund rather than a lost purchase.
		if not Import("InventoryService"):AddToken(player, "Abilities", abilityId, AnalyticsConfig.RewardSource.Purchase) then
			DataService:Increment(player, "Coins", price)
			return false, "inventory-full"
		end
		Analytics.funnel(player, "Purchase", "PaymentFinished")
		Analytics.funnel(player, "Purchase", "ItemGranted")
		return true, "token"
	end
	-- Paid for: the loan is settled rather than closed, so the ownership already standing becomes
	-- theirs and the event's own revoke leaves it alone when the party ends.
	if loaned then
		Import("AdminLoan").settle(player, "OwnedAbilities", abilityId)
	else
		local copy = table.clone(owned)
		table.insert(copy, abilityId)
		DataService:Set(player, "OwnedAbilities", copy)
	end
	Analytics.funnel(player, "Purchase", "PaymentFinished")
	Analytics.funnel(player, "Purchase", "ItemGranted")
	Analytics.reward(player, AnalyticsConfig.RewardKind.Ability, abilityId, AnalyticsConfig.RewardSource.Purchase)
	-- A first buy goes straight onto the kart. Buying an ability and then having to find the rack to
	-- use it is the step everyone misses; the spare copies above deliberately do not do this.
	AbilityService.autoEquip(player, abilityId)
	return true, "ok"
end

-- Put a newly obtained ability in the player's hand: slot 1 (Q) unless it is already racked. Only the
-- FIRST copy of a thing does this -- see BuyWithVolts.
function AbilityService.autoEquip(player: Player, abilityId: string): boolean
	if not DataService:GetProfile(player) or not castableId(abilityId) then
		return false
	end
	if AbilityService.isBanned(player, abilityId) or AbilityConfigs.isAdminOnly(abilityId) then
		return false
	end
	local current = DataService:Get(player, "EquippedAbilities")
	current = if type(current) == "table" then table.clone(current) else {}
	if table.find(current, abilityId) then
		return false
	end
	current[1] = abilityId
	DataService:Set(player, "EquippedAbilities", current)
	DataService:Set(player, "EquippedAbility", abilityId)
	AbilityService.normalizeLoadout(player)
	AbilityService.stampLoadout(player)
	return true
end

function AbilityService:Init()
end

function AbilityService:Start()
	DataService.ProfileLoaded:Connect(function(player)
		resetOwnershipOnce(player) -- before scrub so the loadout settles on owned starters
		grantStarters(player)
		grantAllForTesting(player)
		scrubLoadout(player)
		AbilityService.normalizeLoadout(player) -- repairs a profile already saved with a collapsed rack
	end)
	-- LEAVING A MATCH is when a rack held together by a loan gets settled up. The stock shelf can
	-- expire an ability mid-race, and StockShopService deliberately does NOT repair a driver's rack
	-- then -- the card keeps its slot and stops firing rather than being swapped between corners. This
	-- is the other half: the moment the race is behind them, the dead slot is filled from what they
	-- actually own, so the next start line is not where they find out.
	local function watchZone(player: Player)
		PlayerConns.track(player, player:GetAttributeChangedSignal(Zones.ATTR):Connect(function()
			if player:GetAttribute(Zones.ATTR) ~= Zones.Zone.Match then
				AbilityService.normalizeLoadout(player)
			end
		end))
	end
	Players.PlayerAdded:Connect(watchZone)
	for _, player in Players:GetPlayers() do
		watchZone(player)
	end

	-- Every kart model a player gets, whoever built it: a rebuild through KartService:SpawnFor (training,
	-- a wreck respawned in place) carried no slot mirror, so the bar read ready over a running cooldown.
	local function stampNewKart(model: Model)
		local uid = model:GetAttribute("OwnerUserId")
		local player = if typeof(uid) == "number" then Players:GetPlayerByUserId(uid) else nil
		if player and model.Parent then
			AbilityService.stampLoadout(player, model)
		end
	end
	MatchScene.observeKarts(function(model: Model)
		task.defer(stampNewKart, model)
		-- Destroying the kart disconnects this; OwnerUserId can land after the model is parented.
		model:GetAttributeChangedSignal("OwnerUserId"):Connect(function()
			stampNewKart(model)
		end)
	end, function() end)

	-- Catch-up: profiles that finished loading before this service started.
	for _, player in Players:GetPlayers() do
		if DataService:GetProfile(player) then
			resetOwnershipOnce(player)
			grantStarters(player)
			grantAllForTesting(player)
			scrubLoadout(player)
		end
	end
	local requestRemote = ensureRemote("AbilityActivateRequest")
	local resultRemote = ensureRemote("AbilityActivateResult")
	ensureRemote("AbilityActivated")
	ensureRemote("AbilityCooldownSet") -- server-pushed start-line cooldown (primeRaceStart); exists before HUDs bind
	local finishedRemote = ensureRemote("AbilityFinished")
	local devEquip = ensureRemote("AbilityDevSetEquipped")
	ActionFeed.serve() -- accepts victim-side hit reports for the match action feed

	-- The server cooldown already refuses a spammed cast, but it refuses it WITH a FireClient — so an
	-- unlimited request stream turned this into a reflection amplifier. Drop silently past a rate no
	-- keypress or button tap reaches; the client's own cooldown means a legitimate cast is far rarer.
	local activateLimit = RateLimit.New(10)

	requestRemote.OnServerEvent:Connect(function(player, abilityId, rawAct, rawCastId)
		if not activateLimit:CheckRate(player) then
			return
		end
		-- Opaque to the server: it is the caster's own sequence number, echoed untouched. Bounded only
		-- so a hostile client can't post an unbounded value back into everyone's argument stream.
		local castId = tonumber(rawCastId)
		castId = if castId and castId == castId and castId >= 0 and castId < 1e9 then math.floor(castId) else nil
		if type(abilityId) ~= "string" or #abilityId == 0 then
			resultRemote:FireClient(player, false, "", "BadId", 0, castId)
			return
		end
		local ok, reason, cdRemain = AbilityService.tryActivate(player, abilityId, sanitizeAct(rawAct), castId)
		-- The REFUSED id rides back too. Without it a predicted press had nothing to unwind against:
		-- the caster learned only that "something" was refused, and the slot it had veiled at the
		-- keypress stayed veiled for the ability's full cooldown.
		resultRemote:FireClient(player,
			ok,
			abilityId,
			if ok then "Ok" else (reason or "Failed"),
			cdRemain or 0,
			castId)
	end)

	local finishLimit = RateLimit.New(6)
	finishedRemote.OnServerEvent:Connect(function(player, abilityId)
		if type(abilityId) ~= "string" or #abilityId == 0 then return end
		if not finishLimit:CheckRate(player) then return end
		AbilityService.reportFinished(player, abilityId)
	end)

	-- Dev-mode equip endpoint. The HUD's dev panel uses this to swap
	-- the player's EquippedAbility without going through the chat-based
	-- admin commands. Auto-grants the ability if the player doesn't own
	-- it yet so a fresh profile can try every ability immediately.
	-- OFF, for the same reason KartDevMode is: the ability roster is SOLD — by the garage and by the
	-- rotating shelf in StockShopService — and the dev top-up below grants every ability and every
	-- ability skin on join, which leaves that shelf with nothing to sell. It defaulted to true while
	-- the roster was being prototyped and was still true in the live place, so the whole ability
	-- economy was being given away. /unlock turns it back on for a session, /lock turns it off.
	if workspace:GetAttribute("AbilityDevMode") == nil then
		workspace:SetAttribute("AbilityDevMode", false)
	end
	devEquip.OnServerEvent:Connect(function(player, abilityId, slot)
		if workspace:GetAttribute("AbilityDevMode") ~= true then return end
		-- The flag alone gated a remote that GRANTS abilities, and it defaults to true: any client
		-- could fire this and take the whole 400-900 Volt shop for free. isAdmin passes in Studio,
		-- so local testing is unaffected. (KartService's debug coin remote uses the same idea.)
		if not AdminAuth.isAdmin(player) then return end
		if type(abilityId) ~= "string" or AbilityConfigs.isDisabled(abilityId) then return end
		-- Don't let the dev-equip menu grant/equip an admin-only ability to a
		-- non-admin (the K menu hides them, but re-check here — never trust the client).
		if AbilityConfigs.isAdminOnly(abilityId) and not AdminAuth.isAdmin(player) then return end
		if not DataService:GetProfile(player) then return end
		local owned = DataService:Get(player, "OwnedAbilities")
		if type(owned) ~= "table" then owned = {} end
		if not table.find(owned, abilityId) then
			local copy = table.clone(owned)
			table.insert(copy, abilityId)
			DataService:Set(player, "OwnedAbilities", copy)
		end
		-- Assign to a loadout slot (1..3); no/invalid slot = slot 1 (legacy equip).
		-- Always rebuild a clean 3-slot array so a short/legacy profile is normalised.
		local idx = if type(slot) == "number" then math.clamp(math.floor(slot), 1, 3) else 1
		local existing = DataService:Get(player, "EquippedAbilities")
		local single = DataService:Get(player, "EquippedAbility")
		local fallback = if type(single) == "string" and #single > 0 then single else abilityId
		-- Same unique-fill as AbilityEquipRequest: never the legacy single into more than one hole.
		local newLoadout = {}
		local seen: { [string]: boolean } = {}
		for i = 1, 3 do
			local cur = if type(existing) == "table" then existing[i] else nil
			if type(cur) == "string" and #cur > 0 and not seen[cur] then
				newLoadout[i] = cur
				seen[cur] = true
			else
				newLoadout[i] = ""
			end
		end
		for i = 1, 3 do
			if newLoadout[i] == "" and not seen[fallback] then
				newLoadout[i] = fallback
				seen[fallback] = true
			end
		end
		for i = 1, 3 do
			if i ~= idx and newLoadout[i] == abilityId then
				newLoadout[i] = ""
			end
		end
		newLoadout[idx] = abilityId
		DataService:Set(player, "EquippedAbilities", newLoadout)
		-- Keep the legacy single mirror = slot 1 for any single-ability reader.
		DataService:Set(player, "EquippedAbility", newLoadout[1])
		AbilityService.normalizeLoadout(player)
		AbilityService.stampLoadout(player)
	end)

	-- Player-facing ability shop: buy with Volts (the Coins field) + equip into a
	-- loadout slot. Unlike the dev-equip endpoint above this is NOT gated by
	-- AbilityDevMode — it's the production path. Result event answers both.
	local shopResult = ensureRemote("AbilityShopResult")
	local function shopReply(player: Player, action: string, ok: boolean, abilityId: string, reason: string?)
		shopResult:FireClient(player, action, ok, abilityId, reason or "")
	end

	-- Per second: buying moves Volts, equipping is loadout fiddling.
	local buyLimit = RateLimit.New(3)
	-- Was 8 (one per 125ms), which the SELECTION SCREEN trips on its own: it advances a tab ~70ms
	-- after each pick, so filling three slots at speed — or changing your mind on one — sends faster
	-- than this allowed. A dropped equip is silent on both ends (no reply, and the picker paints the
	-- tile optimistically), so the pick simply did not happen and the player finds out in the race and
	-- picks again. Equipping is a profile write, not a broadcast; 20 still bounds abuse.
	local equipLimit = RateLimit.New(20)

	ensureRemote("AbilityBuyRequest").OnServerEvent:Connect(function(player, abilityId)
		if type(abilityId) ~= "string" or not buyLimit:CheckRate(player) then return end
		local ok, reason = AbilityService.BuyWithVolts(player, abilityId)
		shopReply(player, "buy", ok, abilityId, reason)
	end)

	ensureRemote("AbilityEquipRequest").OnServerEvent:Connect(function(player, abilityId, slot)
		if type(abilityId) ~= "string" then return end
		if not equipLimit:CheckRate(player) then
			-- Named, because the failure it produces ("my pick didn't take") is otherwise invisible from
			-- both sides: the client already painted the tile and no reply contradicts it.
			warn(string.format("[AbilityService] dropped %s's equip of %s: too fast", player.Name, abilityId))
			return
		end
		if AbilityConfigs.isDisabled(abilityId) then
			return shopReply(player, "equip", false, abilityId, "unavailable")
		end
		if not DataService:GetProfile(player) then
			return shopReply(player, "equip", false, abilityId, "no-profile")
		end
		-- No separate admin-only bar: the ownership check below IS it. Only an admin gift can put one of
		-- those in a profile, and refusing to slot what was deliberately handed over would make the gift
		-- visible in the garage and uncastable everywhere else. Same rule as tryActivate.
		if not AbilityService.hasAccess(player, abilityId) then
			return shopReply(player, "equip", false, abilityId, "not-owned")
		end
		-- A tutorial race runs on a fixed three (TutorialConfig.AllowedAbilities). The picker already
		-- offers only those, so this is the case where it was bypassed — a returning account with a
		-- full catalogue firing the remote directly.
		if player:GetAttribute("InTutorial") == true
			and not table.find(TutorialConfig.AllowedAbilities, abilityId) then
			return shopReply(player, "equip", false, abilityId, "tutorial-locked")
		end
		if AbilityService.isBanned(player, abilityId) then
			return shopReply(player, "equip", false, abilityId, "banned")
		end
		-- Preserve the player's current loadout WIDTH (admins can widen past 3);
		-- clamp the requested slot into it and backfill any holes with slot 1's id.
		local existing = DataService:Get(player, "EquippedAbilities")
		local width = math.clamp(
			if type(existing) == "table" then #existing else 0,
			AbilitySlotConfig.DEFAULT_SLOTS,
			AbilitySlotConfig.MAX_SLOTS)
		local idx = if type(slot) == "number" then math.clamp(math.floor(slot), 1, width) else 1
		if slotLocked(player, idx) then
			return shopReply(player, "equip", false, abilityId, "slot-locked")
		end
		local single = DataService:Get(player, "EquippedAbility")
		local fallback = if type(single) == "string" and #single > 0 then single else abilityId
		-- Keep each surviving id in its own slot, once. The old fill dropped the legacy single into
		-- EVERY hole, so a sparse rack came out {old, pick, old} and normalizeLoadout later swapped
		-- one duplicate for an ability the player never chose.
		local newLoadout = {}
		local seen: { [string]: boolean } = {}
		for i = 1, width do
			local cur = if type(existing) == "table" then existing[i] else nil
			if type(cur) == "string" and #cur > 0 and not seen[cur] then
				newLoadout[i] = cur
				seen[cur] = true
			else
				newLoadout[i] = ""
			end
		end
		for i = 1, width do
			if newLoadout[i] == "" and not seen[fallback] then
				newLoadout[i] = fallback
				seen[fallback] = true
			end
		end
		-- Unique abilities: no ability may occupy two slots. If the requested one already
		-- sits in another slot, swap it with whatever is in the target slot (keeps every
		-- slot filled and avoids duplicates).
		local displaced = newLoadout[idx]
		for i = 1, width do
			if i ~= idx and newLoadout[i] == abilityId then
				newLoadout[i] = displaced
			end
		end
		newLoadout[idx] = abilityId
		DataService:Set(player, "EquippedAbilities", newLoadout)
		DataService:Set(player, "EquippedAbility", newLoadout[1])
		-- Any "" hole left above is filled by the ONE repair path (owned pool, deterministic),
		-- which also re-mirrors the legacy key.
		AbilityService.normalizeLoadout(player)
		-- The kart is already on the grid while Selection is still open, so the spawn-time stamp is the
		-- rack you arrived with; without this a spectator watches the loadout you replaced.
		AbilityService.stampLoadout(player)
		shopReply(player, "equip", true, abilityId)
	end)

	-- Ensure the force-apply channel exists early so a victim's AbilityClient
	-- can bind it on first getRemote. forceActivate (driven by the admin
	-- AdminActions service, which owns the admin gate) fires it to push the
	-- driver-only cfg.Apply onto a forced target.
	ensureRemote("AbilityForceApply")

	-- KartAnimRelay: the driver relays a one-shot cosmetic ability animation
	-- (drift-nitro spin, jump trick-flip, balloon tilt) it staged via
	-- KartAnim.stage. We clamp it and rebroadcast to everyone ELSE, whose
	-- RemoteKartView stamps it onto their synthetic kart state so the
	-- already-attached ChassisTilt plays the identical animation. Cosmetic only:
	-- owner-trusted (clamped) + lightly throttled, never touches gameplay state.
	local animRelay = ensureRemote("KartAnimRelay")
	animRelay.OnServerEvent:Connect(function(player, anim)
		local now = os.clock()
		local last = animRelayLast[player]
		if last and now - last < ANIM_RELAY_MIN_INTERVAL then return end
		local clean = KartAnim.sanitize(anim)
		if not clean then return end
		animRelayLast[player] = now
		local ownerId = player.UserId
		local layer = layerForOwner(ownerId)
		for _, other in Players:GetPlayers() do
			if other ~= player and MatchLayer.hears(layer, MatchLayer.viewLayer(other)) then
				animRelay:FireClient(other, ownerId, clean)
			end
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		cooldowns[player] = nil
		active[player] = nil
		holds[player] = nil
		frozen[player] = nil
		cooldownScale[player] = nil
		animRelayLast[player] = nil
		bannedFor[player.UserId] = nil
	end)
end

return AbilityService
