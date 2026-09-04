--!strict
--@title: AbilityService
--[[@description:
	Server-side ability validation and cooldown gate.

	Pipeline:
	  client fires AbilityActivateRequest(abilityId) (vanilla RemoteEvent)
	    -> AbilityService validates ownership + equip + cooldown
	    -> on success: AbilityActivateResult(success=true) to driver,
	                   AbilityActivated multicast to all clients
	    -> on failure: AbilityActivateResult(success=false, reason)

	The driver client applies the ability effect to its own kart state
	(driver-authoritative simulation). Spectator clients listen on
	AbilityActivated to play one-shot VFX for the activator.

	Uses vanilla RemoteEvents under ReplicatedStorage.Events (no Zap codegen).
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
local ActionFeed = require(ReplicatedStorage.Scripts.ActionFeed)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)

local AbilityService = {}

-- TWO CLOCKS, NOT ONE. `cooldowns` is the ability's own recharge, owned by casting. `holds` is an
-- external lock — the tutorial teaching one ability at a time by making the other two unavailable.
--
-- They used to be the same number, and that is a bug you can feel: a hold placed over a running
-- cooldown OVERWROTE it, so a 30s lesson lock on an ability you cast 2s ago erased its real 8s
-- recharge, and releasing that lock (a "cooldown" of zero) handed the ability straight back. The
-- card counted 8 → jumped to 30 → decayed → jumped to 30 again as the lesson topped it up → snapped
-- to ready. Nothing was out of sync; the VALUE was incoherent, because two systems were writing one
-- variable with different meanings. TutorialService needed a special case to avoid wiping a cast's
-- cooldown with its own release, which was the design telling us it was wrong.
--
-- Kept apart, each is simple: a hold can never shorten a recharge, a release can never grant a free
-- press, and what gates a press (and what the bar draws) is whichever runs longer — readyAt.
local cooldowns: { [Player]: { [string]: number } } = {}
local holds: { [Player]: { [string]: number } } = {}
-- PAUSED READOUT, not a third gate. While an ability is in use its recharge is booked from the far end
-- of that window, so the bar would spend the window draining the part it hasn't started yet. This says
-- "hold the digits still until here"; the number under it never changes.
local frozen: { [Player]: { [string]: number } } = {}
-- Casts still IN USE (cfg.ActiveSeconds), keyed by ability: { endsAt, cd }. The recharge is already
-- booked from `endsAt`; this is only what reportFinished needs to rebook it from an earlier ending.
local active: { [Player]: { [string]: { castAt: number, endsAt: number, cd: number, share: number } } } = {}
local cooldownScale: { [Player]: number } = {} -- admin cooldown%: 1 = normal, 0 = instant

-- Fired for a REAL player cast only — past every gate in tryActivate, so bots and admin force-casts
-- (forceActivate) never reach it. Subscribed by ItemStatsService for the garage stat sheet.
local castListeners: { (Player, string) -> () } = {}

function AbilityService.onCast(fn: (player: Player, abilityId: string) -> ())
	table.insert(castListeners, fn)
end

-- Per-player throttle on the cosmetic animation relay (anti-spam). This is the ONE remote where a
-- client packet becomes N: every admitted anim is re-fired to each other viewer in the layer, so a
-- full grid all spamming it costs grid x (grid-1) / interval events per second — 880/s at 12 karts on
-- the old 0.15. Abilities are cooldown-gated, and the two anims that ride this (drift-nitro spin, jump
-- flip) can't legitimately land faster than ~1/s, so the wider window costs nothing real and cuts the
-- worst case by 60%.
local ANIM_RELAY_MIN_INTERVAL = 0.4
local animRelayLast: { [Player]: number } = {}

-- A mode may pin one loadout slot for as long as a player is in it (football hands out Jump and lets
-- you pick only the other two; the admin Force event pins the slot it handed out). Registered by that
-- mode rather than looked up here, so nothing on the equip path depends on a mode being installed.
--
-- KEYED, because there is more than one locker and they overlap: a football match running during a
-- Force event had whichever registered last silently replace the other, so one of the two pinned
-- slots became editable again. A slot is locked if ANY holder claims it.
-- Abilities the ranked ban vote took out of the match this player is in, by userId. Set by Match for
-- the length of one race; an empty table here is the normal state of the whole game.
local bannedFor: { [number]: { [string]: boolean } } = {}

-- `ids` nil clears. Repairs the rack on the spot: the ban lands between the vote and the picker, and a
-- player who never opens the picker would otherwise race with what the last match left equipped.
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

local slotLockHooks: { [string]: (Player) -> number? } = {}
function AbilityService.setSlotLockHook(key: string, fn: ((Player) -> number?)?)
	slotLockHooks[key] = fn
end

local function slotLocked(player: Player, slot: number): boolean
	for _, fn in slotLockHooks do
		local ok, locked = pcall(fn, player)
		if ok and locked == slot then
			return true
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

-- THE TUTORIAL RUNS AT FULL PRICE. An admin can scale cooldowns to zero everywhere else, which turns
-- the first race into a different game from the one it is teaching -- lessons hand the bar back before
-- the player has read the cue, and "you used it" is indistinguishable from "it recharged".
local function cooldownFor(player: Player, cfg: any): number
	if player:GetAttribute("InTutorial") == true then
		-- A tutorial-only override wins where one is given (TutorialConfig.AbilityCooldowns). The first
		-- race is paced around having the answer in hand more often than a real race allows — Shield's
		-- live 15s leaves a beginner unable to respond for most of it — and the tutorial holds the bots
		-- off entirely while it is down, so a long cooldown there is also a long quiet stretch.
		-- Scoped to InTutorial, so live balance is untouched.
		local override = TutorialConfig.AbilityCooldowns and TutorialConfig.AbilityCooldowns[cfg.Id]
		if type(override) == "number" and override > 0 then
			return override
		end
		return cfg.BaseCooldown or cfg.Cooldown
	end
	return cfg.Cooldown * getCooldownScale(player)
end

-- Only HALF an in-use window is charged to the caster. An ability declares its true duration (a
-- launcher's armed life, a party's length) and this is the one knob that says how much of it the
-- recharge waits out — at 1 the longest abilities were paying their whole run twice over. Rounded so
-- the bar counts whole seconds, and so the tuning stays readable: 8s of party = 4s of wait.
local ACTIVE_SHARE = 0.5

-- How long this cast stays IN USE before its recharge starts. Scaled with the cooldown so the admin
-- 0% knob still means "castable again immediately", and skipped outright in the tutorial, where the
-- coach's whole pacing assumes the bar comes back on the cooldown it was told.
local function chargeableActive(seconds: number, share: number?): number
	return math.round(seconds * (share or ACTIVE_SHARE))
end

-- An ability may charge its whole in-use window (ActiveShare = 1) where that window IS the ability:
-- BalloonBoost's float is the cast, so its recharge must not run underneath it.
local function activeShareOf(cfg: any): number
	local share = cfg.ActiveShare
	return if type(share) == "number" then math.clamp(share, 0, 1) else ACTIVE_SHARE
end

local function activeSecondsFor(player: Player, cfg: any): number
	local secs = cfg.ActiveSeconds
	if type(secs) ~= "number" or secs <= 0 then return 0 end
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

-- When this ability can next be cast, in os.clock. The ONE answer the gate, the mirror and the HUD
-- all use, so none of them can describe a different slot from the others.
local function readyAt(player: Player, id: string): number
	return math.max(getCooldown(player, id), getHold(player, id))
end

-- Is a LESSON LOCK on this slot? The bar draws a hold as a plain veiled card with no digits: a lock
-- has no honest countdown (the tutorial extends it for as long as the lesson runs), and a number that
-- jumps back up as it is topped up is exactly the "unsynced cooldown" this split exists to kill.
--
-- ANY live hold counts, even one shorter than the recharge underneath it. Comparing the two instead
-- (`hold > cooldown`) made the flag flip mid-lesson: cast an ability with a 24s recharge, and the 30s
-- lock over it read as "held" until the lock decayed past 24, at which point the same locked card
-- started showing a countdown again. Whether the tutorial is holding a slot is not a question about
-- how long the ability takes to recharge.
local function isHeld(player: Player, id: string): boolean
	return getHold(player, id) > os.clock()
end

-- SPECTATOR MIRROR — a lobby spectator receives none of this player's remotes (AbilityActivateResult /
-- AbilityCooldownSet go to the driver alone), so the loadout and its cooldowns ride the KART as
-- attributes, which replicate to anyone the match is streamed to. Server TIME, not os.clock: the
-- reader is another machine. Same channel LapTracker's Place/Lap already use for the Tab board.
local SLOT_ATTR = { "Ability1", "Ability2", "Ability3" }
local SLOT_CD_ATTR = { "Cd1Until", "Cd2Until", "Cd3Until" }
-- nil on every ordinary race: only a tutorial hold ever sets these, so no replication is paid for a
-- flag nothing outside the first race uses.
local SLOT_HOLD_ATTR = { "Cd1Held", "Cd2Held", "Cd3Held" }
-- Server time until which the slot's countdown stands still. A STAMP, not a flag, so it expires on the
-- reader's own clock -- the mirror is written on change, and nothing would be there to re-publish it.
local SLOT_FROZEN_ATTR = { "Cd1Frozen", "Cd2Frozen", "Cd3Frozen" }

local function kartOf(player: Player): Instance?
	return Karts.findByOwner(player.UserId)
end

-- Publish the equipped rack on the kart, so a spectator's ability row can show what the racer is
-- holding. Called at every spawn — the grid (so the cards are up through the countdown, not only from
-- GO) and a mid-race respawn, which builds a WHOLE NEW model and would otherwise strand the watcher on
-- an empty row. The live cooldowns are re-published with it for the same reason: the new kart carries
-- none, while the gate they mirror kept running through the death.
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

-- A bot owns no profile and no cooldown gate, so nothing on the paths above ever reaches its kart --
-- which left a spectator who cycled onto one staring at an empty row. Its rack rides the same slot
-- attributes a player's does, and BotDriver re-stamps the countdowns each time one fires.
-- `cdSeconds[i]` pairs with `ids[i]`; a bot carries a clock per ability, not one for the rack.
function AbilityService.stampBotLoadout(kart: Instance, ids: { string }, cdSeconds: { number }?)
	local serverNow = workspace:GetServerTimeNow()
	for i, attrName in SLOT_ATTR do
		local id = ids[i]
		kart:SetAttribute(attrName, id)
		local remain = if id and cdSeconds then cdSeconds[i] else nil
		kart:SetAttribute(SLOT_CD_ATTR[i],
			if remain and remain > 0 then serverNow + remain else nil)
		-- Bots are never lesson-held; clear the flag rather than leave a stale one on a reused kart.
		kart:SetAttribute(SLOT_HOLD_ATTR[i], nil)
		kart:SetAttribute(SLOT_FROZEN_ATTR[i], nil)
	end
end

-- Write one ability's EFFECTIVE state to the kart. Called by every path that changes either clock, so
-- the mirror cannot describe a slot the gate would answer differently.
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
	-- The slot attributes weren't on this model yet, so the state had nowhere to land — a kart that
	-- takes a cooldown before its loadout is published (a hold placed at the grid, a respawn stamped
	-- after) would carry a rack the mirror never described. Harmless while the mirror was only a
	-- backstop; not harmless now that the bar TRUSTS it, since a missing attribute reads as "ready".
	AbilityService.stampLoadout(player, model)
end

local function setCooldown(player: Player, id: string, untilTime: number)
	local pc = cooldowns[player]
	if not pc then
		pc = {}
		cooldowns[player] = pc
	end
	pc[id] = untilTime
	-- Every path that starts a cooldown comes through here (cast, race-start prime, admin scale), so
	-- the mirror can't drift out of step with the real gate.
	publish(player, id)
end

-- Park the slot's readout until `untilTime` (0 clears it). Display only: the recharge underneath keeps
-- running, and every gate still reads readyAt.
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

-- A lock, independent of the ability's own recharge. `untilTime` of 0 releases it and leaves whatever
-- recharge was running underneath — which is the whole reason the two are separate.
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

-- Hold an ability unavailable, or release it (seconds = 0). The tutorial teaches one at a time by
-- holding the other two: the player sees the ordinary veiled card rather than some bespoke "locked"
-- state, and a press gets the ordinary "cooldown" refusal instead of silence. No new UI.
--
-- RELEASING IS NOT "COOLDOWN ZERO". It drops the lock and leaves the ability's own recharge running,
-- so handing the bar back after a lesson can no longer gift a free press on something cast seconds
-- ago — and the caller no longer has to remember to skip the ability that was just used.
--
-- The kart attributes are the SPECTATOR channel and the bar's source of truth; AbilityCooldownSet is
-- the fast path to the driver's own HUD. Both carry the EFFECTIVE time, so a hold shorter than a
-- running recharge correctly changes nothing. Deliberately unscaled and unclamped: this is a duration
-- the caller chose, not an ability's cooldown.
function AbilityService.holdAbility(player: Player, abilityId: string, seconds: number)
	if type(abilityId) ~= "string" or #abilityId == 0 then
		return
	end
	local dur = math.max(seconds, 0)
	setHold(player, abilityId, os.clock() + dur)
	ensureRemote("AbilityCooldownSet"):FireClient(player, abilityId,
		math.max(readyAt(player, abilityId) - os.clock(), 0), isHeld(player, abilityId))
end

-- Make an ability castable RIGHT NOW: drop its lock and its recharge together. The tutorial's one
-- legitimate use of this is opening a lesson — "press this" has to be true the moment it is said, and
-- at GO primeRaceStart has just put every slot on its real cooldown. Distinct from releasing a hold,
-- which deliberately leaves a recharge running; this is the tutorial explicitly granting the press.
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
	-- Drop any in-use booking too: a finish report landing after this would otherwise re-arm the
	-- recharge the coach just cleared.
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

-- Seconds left on the LESSON LOCK alone, ignoring any recharge running under it. The tutorial tops its
-- holds up as they decay and has to ask about the hold itself: measuring the effective time instead
-- meant a slot whose own recharge was longer than half the hold window never got topped up, so the
-- lock lapsed and the card started drawing a countdown mid-lesson.
function AbilityService.holdLeft(player: Player, abilityId: string): number
	if type(abilityId) ~= "string" or #abilityId == 0 then
		return 0
	end
	return math.max(getHold(player, abilityId) - os.clock(), 0)
end

-- Public: server-side dispatcher. Used by the AbilityActivateRequest
-- handler and by admin debug commands.
-- ActivationContext ("act"): captured at the client press (sanitized below) or a
-- neutral one for force-casts. It only selects which VARIANT/combo an ability
-- runs — never gates security (ownership/equip/cooldown are validated
-- separately) — so client trust here is low-stakes.
local NEUTRAL_ACT = {
	steer = 0, throttle = false, brake = false, drift = false, shift = false,
	airborne = false, grounded = true, justJumped = false, driftTier = 0,
	speed = 0, boosting = false, yaw = 0, velDirAngle = 0, aimTime = 0,
}

-- `aimTime` is the one act field that DOES decide who gets hit: targeting rewinds to it so a cast
-- lands where the caster was aiming rather than where the victim has since got to. It is safe to
-- accept from the client because it only names an instant -- the positions come from the server's
-- own recorded pose history -- and it is clamped here to a window no wider than the one a genuinely
-- laggy player already gets. A client asking for more just gets the oldest pose we kept.
local function clampAimTime(raw: any): number
	local now = workspace:GetServerTimeNow()
	if type(raw) ~= "number" or raw ~= raw or raw <= 0 then
		return now -- absent (HUD paths, bots, force-casts) = resolve live, the old behaviour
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

-- The activator's match layer: their kart's MatchId (covers bots/sim karts with no Player), else
-- their player ViewMatchId, else "" (free-roam = seen by all).
local function layerForOwner(ownerUserId: number): string
	local kart = Karts.findByOwner(ownerUserId)
	if kart then
		return Karts.layer(kart)
	end
	local p = Players:GetPlayerByUserId(ownerUserId)
	return if p then MatchLayer.viewLayer(p) else ""
end

-- AbilityActivated only reaches clients on the activator's EXACT layer, so a cast in match M1 isn't
-- shown to viewers in M2 — nor a free-roam cast (training) to anyone racing.
-- `castId` is the caster's own tag for this press, echoed back so the caster can drop this copy as
-- the echo of the half it already played at the keypress (see AbilityPredict). Everyone else gets
-- nil and plays it as they always did.
local function fireActivated(remote: RemoteEvent, ownerUserId: number, abilityId: string, forcedVictimId: number?, act: any, castId: number?)
	local layer = layerForOwner(ownerUserId)
	for _, p in Players:GetPlayers() do
		if MatchLayer.hears(layer, MatchLayer.viewLayer(p)) then
			remote:FireClient(p, ownerUserId, abilityId, forcedVictimId, act,
				if p.UserId == ownerUserId then castId else nil)
		end
	end
end

-- The battering ram is SERVER-granted. It used to ride a bool in the pose packet, which meant a
-- modified client could pin it true and permanently plow through everyone -- and the victim's client
-- believed it, since the fling is applied victim-side. Only two abilities grant it, both of which
-- already pass through this service's ownership/equip/cooldown gate, so the server knows the exact
-- moment it was earned. It stamps RamUntil (shared server clock) on the kart and victims read that.
-- The caster's own client still predicts locally for feel; see docs/anticheat.md.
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
		-- The server's own copy of the drift state (from the pose stream), not the client's activation
		-- context: it's the same value every spectator is already rendering the kart with.
		local state = KartRegistry.stateByModel(kart)
		if not (state and state.drift) then
			return
		end
	end
	kart:SetAttribute("RamUntil", workspace:GetServerTimeNow() + window.Duration)
end

-- Refusals were invisible from both ends: the server returned a reason, the client dropped it, and the
-- player got a dead key. Log it here, where the reason and the state that produced it are both in hand.
-- The routine gates fire on ordinary presses -- a key held through the countdown is a player being
-- early, not a fault -- so they only speak under Kart_AbilityLog; every other reason is a real
-- "why can't I cast" and always logs. Rate-limited per player+reason.
local ROUTINE_REFUSAL: { [string]: boolean } = { cooldown = true, ["no-target"] = true, parked = true, ["race-over"] = true }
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
	-- Castable while: the player is in the training area (InTraining), OR in an instanced match
	-- (MatchId set). Otherwise blocked (lobby / intermission). Admin forceActivate bypasses this
	-- (doesn't go through tryActivate).
	local matchId = player:GetAttribute("MatchId")
	local inMatch = MatchLayer.isMatch(matchId)
	if player:GetAttribute("InTraining") ~= true and not inMatch then
		return refuse(player, abilityId, "not-racing", 0)
	end
	-- Set by Match when the race ends: MatchId (and so `inMatch`) outlives the racing phase, and a cast
	-- during the podium would dirty the victory shot. The flag names the match that raised it, so a
	-- lock stranded by a match that failed to tear down cannot refuse casts in the player's next race.
	if inMatch and player:GetAttribute("AbilitiesLocked") == matchId then
		return refuse(player, abilityId, "race-over", 0)
	end
	-- The showroom is up. The gate above passes for the whole time it is open from training (Training
	-- outranks Garage, so InTraining never drops), which is how a player browsing the garage was still
	-- casting into the training area behind it. The flag is client-asserted, but the only thing lying
	-- about it buys is casting in training — which they are allowed to do anyway.
	if player:GetAttribute(Zones.GARAGE_ATTR) == true then
		return refuse(player, abilityId, "in-garage", 0)
	end
	-- Locked on the start-line grid (pre-GO countdown): the kart can't move, so it can't cast either.
	-- Parked clears at GO (KartService:SetLockedForRound(false)); training / free-roam karts are never
	-- parked, so this only gates the countdown window.
	local ownKart = Karts.findByOwner(player.UserId)
	if ownKart and ownKart:GetAttribute("Parked") == true then
		-- SELF-HEAL, not refuse, when the race is demonstrably running: a kart that entered the scene
		-- around the GO beat could miss the unlock sweep, and "parked" for a whole race is the worst
		-- ability bug a player can have. The scene's replicated Phase is the ground truth.
		local scene = if inMatch then MatchScene.scene(matchId :: string) else nil
		if scene and scene:GetAttribute("Phase") == "Racing" then
			warn(string.format("[AbilityService] %s parked mid-race (%s) -- unlocking their kart",
				player.Name, tostring(matchId)))
			-- By path, NOT Import("KartService"): "KartService" is a FOLDER and Import indexes modules by
			-- FILE name, so that call threw -- turning this self-heal into the parked-for-the-whole-race
			-- bug it exists to prevent. Same note as TutorialService's require.
			require(ServerScriptService.Services.KartService.Main):SetLockedForRound(ownKart, false)
		else
			return refuse(player, abilityId, "parked", 0)
		end
	end
	if not DataService:GetProfile(player) then
		return refuse(player, abilityId, "no-profile", 0)
	end
	local cfg = AbilityConfigs.get(abilityId)
	if not cfg then
		return refuse(player, abilityId, "unknown-ability", 0)
	end
	-- Parked roster entries refuse outright (stale equips are scrubbed on profile
	-- load, but never trust the client to only ask for enabled ids).
	if cfg.Disabled then
		return refuse(player, abilityId, "disabled", 0)
	end
	local owned = DataService:Get(player, "OwnedAbilities")
	local ownsIt = type(owned) == "table" and table.find(owned, abilityId) ~= nil
	-- Admin-only abilities (Abilities/Admin/*) are OWNERSHIP-gated, not rank-gated. Nothing a player can
	-- do puts one in a profile -- not the shop, not a crate, not the dev top-up -- so the only way to own
	-- one is an admin handing it over (AdminGifts), and that hand-over is the permission. Kept as its own
	-- refusal rather than folded into "not-owned" so the admin reading the log can tell the two apart.
	if cfg.AdminOnly and not ownsIt and not AdminAuth.isAdmin(player) then
		return refuse(player, abilityId, "admin-only", 0)
	end
	-- The stock shelf lends what it carries, so casting is gated on ACCESS rather than ownership. The
	-- AdminOnly bar above stays on ownership: nothing admin-only ever reaches the shelf's pool.
	if not (ownsIt or AbilityService.hasAccess(player, abilityId)) then
		return refuse(player, abilityId, "not-owned", 0)
	end
	-- The ability must be in the player's 3-slot loadout (EquippedAbilities). The legacy single
	-- EquippedAbility only speaks for a profile that predates the array — consulting it alongside
	-- a live array let a stale slot-1 mirror authorise casts the rack no longer held.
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
	-- The aim instant this cast resolves at. CanActivate below and the dispatch further down BOTH
	-- rewind to it: a requireTarget gate judging range against the live world would reject casts the
	-- cast itself would then have landed, which at speed is most of them.
	local aimTime = if type(act) == "table" then tonumber(act.aimTime) else nil
	-- Per-ability activation gate (e.g. Magnetizer needs a target in
	-- front). Runs BEFORE we set cooldown so a no-op cast isn't
	-- punished by an unnecessary lockout.
	if cfg.CanActivate then
		local ok, reason = Karts.withRewind(aimTime, function()
			return cfg.CanActivate(player.UserId)
		end)
		-- A target-less offensive cast is let through so abilities (UFO, Magnetizer, requireTarget
		-- casts, …) are testable solo: it fires and plays VFX, just hits nobody. Genuine can't-cast
		-- reasons (no-kart) still block.
		--
		-- TRAINING counts as well as AbilityDevMode. The training area exists to try your abilities,
		-- and alone in there — or with only dummies, which don't answer an "enemy" target query — every
		-- offensive ability was refused "no-target" and dropped without a word. A match is unaffected:
		-- this only widens where a MISSING TARGET is forgiven, never who can be hit.
		local soloTestBypass = (workspace:GetAttribute("AbilityDevMode") == true
				or player:GetAttribute("InTraining") == true)
			and (reason == nil or reason == "no-target")
		if not ok and not soloTestBypass then
			return refuse(player, abilityId, reason or "no-target", 0)
		end
	end
	local cdDuration = cooldownFor(player, cfg)
	-- THE RECHARGE STARTS WHEN THE ABILITY IS DONE, not when it was pressed. An armed launcher or a
	-- running buff is still being used, and counting the cooldown down underneath it handed the slot
	-- back before the last cast had finished. Booked at the worst case; a ReportsFinish ability that
	-- ends early rebooks it forward (reportFinished).
	local activeDur = activeSecondsFor(player, cfg)
	setCooldown(player, abilityId, now + activeDur + cdDuration)
	-- A window charged in FULL is the ability itself, not a recharge ticking underneath it, so the
	-- readout PARKS on the recharge for as long as it runs: a balloon float that showed 20.5 draining
	-- from the press read as "the cooldown started when I took off".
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
	-- arg3 forcedVictimId stays nil on a self-cast; arg4 carries the activation
	-- context so context-variant/combo abilities pick the same branch everywhere.
	fireActivated(activatedRemote, player.UserId, abilityId, nil, useAct, castId)
	grantRamWindow(player.UserId, cfg)
	ActionFeed.reportCast(player.UserId, abilityId)
	-- Past every gate and past setCooldown, so this is one REAL cast: forceActivate (the admin path)
	-- deliberately never reaches here.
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
	-- The EFFECTIVE wait, so the refusal toast and the HUD ring quote the same number the gate holds.
	return true, nil, activeDur + cdDuration
end

-- "That cast is over." Fired by the caster's own client for a ReportsFinish ability whose real
-- duration only that machine knows (RocketLauncher's rig despawning). Trust is a non-issue: the
-- report can only bring the recharge FORWARD, never past the worst case booked at cast, and never
-- earlier than casting with no active window at all — so lying costs the liar.
function AbilityService.reportFinished(player: Player, abilityId: string)
	local pa = active[player]
	if not pa then return end
	local entry = pa[abilityId]
	if not entry then return end
	pa[abilityId] = nil
	local now = os.clock()
	if now >= entry.endsAt then return end -- the window already ran out; the booked recharge stands
	-- The cast really ran (now - castAt); charge the same share of it the booking charged of the worst
	-- case, so a launcher spent in 4s waits out 2, not the 12 a timeout would have cost.
	local startAt = entry.castAt + chargeableActive(now - entry.castAt, entry.share) * getCooldownScale(player)
	setFrozen(player, abilityId, 0) -- the window ended early; the recharge is running from here, so let it count
	setCooldown(player, abilityId, startAt + entry.cd)
	ensureRemote("AbilityCooldownSet"):FireClient(player, abilityId,
		math.max(readyAt(player, abilityId) - now, 0), isHeld(player, abilityId))
end

-- Public: admin "abuse" dispatcher. Force an ability's effects onto an
-- ARBITRARY target, bypassing ownership / equip / cooldown. The caller is
-- responsible for the admin gate (the AdminActions service, which owns the
-- AdminActionRequest remote and AdminAuth check, is the only caller).
--
-- This deliberately reuses the SAME three activation surfaces a real
-- self-cast uses, so the forced effect is authentic rather than a hollow
-- VFX shell:
--   * AbilityActivated multicast -> every client runs cfg.OnActivated for
--     the target (world VFX + victim-authoritative pushes, e.g. GiantMode's
--     bulldoze watcher treats the target as the giant).
--   * cfg.OnServerActivated -> server-stamped Effects.* on the target's kart
--     (knockback, boost, slow, fling...) which replicate to every sim.
--   * AbilityForceApply -> the TARGET's OWN client runs cfg.Apply against
--     its predicted KartState — the driver-only half (the actual jump
--     impulse, the hitbox shrink/grow, brakes-cut, camera pull). Without
--     this the victim would only see cosmetic VFX and never genuinely jump
--     or shrink. No-ops safely if the target has no kart / no AbilityClient.
--
-- Note we do NOT fire AbilityActivateResult at the target (that path is the
-- self-cast cooldown-bar signal); the dedicated ForceApply remote carries
-- the Apply instead, so the victim's HUD cooldown is untouched.
-- ownerUserId = who is treated as the CASTER. ctx.forcedVictimId (optional) is
-- the explicit victim for offensive shapes — when set, the ability hits that
-- kart directly (see Karts.resolveOffensive) instead of the caster's nearest
-- opponent. AdminActions routes self/trap abilities with owner == victim (ctx
-- nil) and offensive abilities with owner == admin + ctx.forcedVictimId == the
-- chosen player, so "apply ability to X" always lands on X.
export type ForceCtx = { forcedVictimId: number?, act: any? }
-- Admin cooldown%: per-player multiplier on every ability cooldown (0 = instant). Cleared on leave.
function AbilityService.setCooldownScale(player: Player, scale: number)
	cooldownScale[player] = if scale == 1 then nil else math.clamp(scale, 0, 5)
end

-- Drop every live cooldown for this player. Deliberately NOT part of PlayerReset.apply: that runs on
-- every kart spawn, and clearing cooldowns there would turn a respawn into a free reset. PlayerReset
-- calls this only on the transitions where it cannot be farmed — see PlayerReset.onZoneChanged.
function AbilityService.clearCooldowns(player: Player)
	cooldowns[player] = nil
	active[player] = nil
	-- Lesson locks go with them. A hold that outlived the race that placed it would follow the player
	-- into the lobby with no coach left to release it.
	holds[player] = nil
	frozen[player] = nil
end

-- Put every equipped ability on cooldown the instant the race starts (GO), so nobody dumps their
-- strongest ability on the pack before the first corner. The timer runs from GO ("cooldown -> first
-- use"), and since the OP abilities carry the longest Cooldown they stay locked out proportionally
-- longer. Pushed to the driver (AbilityCooldownSet) so the HUD ring shows the opening wait. Match
-- calls this per member at GO; bots get the equivalent grace in BotDriver.release.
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
					-- Effective, not `dur`: a lesson hold may already be sitting on this slot, and the
					-- bar must never be told a shorter time than the gate will enforce.
					sync:FireClient(player, id, math.max(readyAt(player, id) - os.clock(), 0), isHeld(player, id))
				end
			end
		end
	end
end

-- The loadout a player actually RACED with, for the lobby's ThreeAbillitiesDisplay to show afterwards.
-- Stamped at GO alongside primeRaceStart rather than at the finish, so a DNF or a mid-race disconnect
-- still counts as "what you played" -- and only the two race paths call it, which is what keeps
-- training out of it.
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

-- Broadcast a bot's one-shot cosmetic cast animation to every client on its layer (bots have no client
-- to relay it themselves). Mirrors the KartAnimRelay rebroadcast, minus the sender exclusion.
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

	-- Gate like a self-cast UNLESS we already have an explicit victim (then the
	-- range/lock pre-checks are moot). Running CanActivate also populates the
	-- per-ability target lock (Magnetizer/SlimeThrow/FreakyFriday/CutTheBrakes)
	-- so the server effect and every client's VFX agree on the victim instead of
	-- each independently re-picking nearest. pcall so a CanActivate error can't
	-- abort the forced cast; only refuse on an explicit false (e.g. no-target).
	if cfg.CanActivate and not forcedVictimId then
		local pok, canOk, reason = pcall(cfg.CanActivate, ownerUserId)
		if pok and canOk == false then
			return false, reason or "no-target"
		end
	end

	local act = (ctx and ctx.act) or NEUTRAL_ACT
	local activatedRemote = ensureRemote("AbilityActivated")
	fireActivated(activatedRemote, ownerUserId, abilityId, forcedVictimId, act)
	-- Only an owner-centric cast earns the ram: with a forced victim the owner is the admin, not the
	-- kart the ability lands on. Bots reach the ram this way for the first time -- they cast through
	-- here, and the flag they never set by hand is now stamped for them.
	if not forcedVictimId then
		grantRamWindow(ownerUserId, cfg)
	end
	ActionFeed.reportCast(ownerUserId, abilityId) -- covers bots (BotDriver casts through here) and admin force-casts

	if cfg.OnServerActivated then
		local serverCtx = { forcedVictimId = forcedVictimId, act = act }
		local ok, err = pcall(cfg.OnServerActivated, ownerUserId, serverCtx)
		if not ok then
			warn(string.format("[AbilityService] forced OnServerActivated for %s errored: %s",
				abilityId, tostring(err)))
		end
	end

	-- Driver-only Apply (Jump impulse, hitbox scale, ...) only makes sense for
	-- owner-centric (self/trap) casts where owner == victim. Never push it when
	-- there's a forced victim (owner is the admin, not the victim).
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

-- Scrub parked (Disabled) ids out of a freshly loaded profile's loadout so the
-- HUD never renders a slot the activation gate would refuse. OwnedAbilities is
-- left untouched — re-enabling an ability later restores it with zero migration.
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
	-- Legacy single-slot mirror can hold a stale id even when the array is clean.
	local single = DataService:Get(player, "EquippedAbility")
	if type(single) == "string" and AbilityConfigs.isDisabled(single) then
		DataService:Set(player, "EquippedAbility", fallback)
	end
end

-- Abilities are now shop-gated: a fresh profile owns only the starters; everything else is bought
-- via AbilityBuyRequest. The old "grant every ability on load" crutch is gone.
-- Backfilled onto every profile, so this and PriceConfig's 0-cost block must agree: an id priced 0 but
-- missing here is a "free" ability nobody is given, and one here but priced is granted for nothing.
local STARTER_ABILITIES = { "TNTDrop", "NitroBoost", "Shield" }

local function castableId(id: any): boolean
	return type(id) == "string" and #id > 0 and AbilityConfigs.get(id) ~= nil and not AbilityConfigs.isDisabled(id)
end

-- Which mode this player is standing in, for the rules that differ between them. Empty for the lobby
-- and for training, neither of which is a mode.
local function modeOf(player: Player): string?
	local matchId = player:GetAttribute("MatchId")
	if not MatchLayer.isMatch(matchId) then
		return nil
	end
	local scene = MatchScene.scene(matchId :: string)
	local mode = scene and scene:GetAttribute("Mode")
	return if typeof(mode) == "string" then mode else nil
end

-- Does a loan count where this player is right now? Casual racing and training, yes; ranked and the
-- tutorial, no -- StockShopConfig.lendsIn is the one place that rule is written.
local function loanCounts(player: Player): boolean
	return StockShopConfig.lendsIn(modeOf(player), player:GetAttribute("InTutorial") == true)
end

-- THE LOADOUT INVARIANT. It is a fixed-width rack, never a list: every slot holds a castable ability,
-- and no two slots hold the same one while the player owns something else to put there. Breaking it
-- doesn't error anywhere — it renders as cards that refuse to fire, which is what "I only have one
-- ability" actually is.
--
-- Enforced HERE rather than at each writer because the ways to break it don't look alike: a short
-- array (an admin trim, a legacy profile), a hole (a lost ability), or a duplicate (the football
-- pitch's slot lock backfilling with the ability it just displaced). Every one of them collapses to
-- the same symptom, so they get the same repair. Returns the loadout as it stands afterwards.
--
-- The second return names what was TAKEN AWAY and what went in its place, one entry per slot, so the
-- caller that caused the loss can say so. Only a slot the player no longer has any claim to counts --
-- a duplicate moved between slots is bookkeeping, not something to be told about.
function AbilityService.normalizeLoadout(player: Player): ({ string }, { { lost: string, gained: string } })
	if not DataService:GetProfile(player) then
		return {}, {}
	end
	local current = DataService:Get(player, "EquippedAbilities")
	current = if type(current) == "table" then current else {}

	-- What may FILL a hole: owned, alive, and never admin-only. An admin who equipped an admin-only
	-- ability keeps it (the loop below preserves any castable id), but it is not handed out as filler.
	local pool: { string } = {}
	local ownsIt: { [string]: boolean } = {}
	local owned = DataService:Get(player, "OwnedAbilities")
	local reachable = if type(owned) == "table" then table.clone(owned) else {}
	-- What the stock shelf is LENDING right now counts as reachable, so a loaned ability the player
	-- slotted survives this repair. It stops being reachable the moment the shelf turns over, which is
	-- what takes it back out of the rack (StockShopService.refresh calls this for everyone then).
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
	-- A rental is reachable on exactly the same terms, and stops being reachable the moment it runs
	-- out -- which is what takes it back out of the rack (TempAbilityService's sweep calls this).
	if loanCounts(player) then
		for _, id in Import("TempAbilityService").activeIds(player) do
			if not table.find(reachable, id) then
				table.insert(reachable, id)
			end
		end
	end
	for _, id in reachable do
		if castableId(id) and not AbilityService.isBanned(player, id) then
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
		-- Ownership, not just castability: a revoked ability left in its slot renders as a card that
		-- refuses to fire, which reads as a broken HUD rather than as something taken away.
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
		-- the last resort repeats rather than leaving a slot empty: a duplicate card still fires.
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

-- One-time reset: the old build granted every ability free. Strip a legacy profile back to the
-- starters ONCE (marked by AbilityOwnershipResetV1) — owned list + loadout — so purchases persist after.
local function resetOwnershipOnce(player: Player)
	if not DataService:GetProfile(player) then return end
	if DataService:Get(player, "AbilityOwnershipResetV1") == true then return end
	DataService:Set(player, "OwnedAbilities", table.clone(STARTER_ABILITIES))
	DataService:Set(player, "EquippedAbilities", table.clone(STARTER_ABILITIES))
	DataService:Set(player, "EquippedAbility", "Jump")
	DataService:Set(player, "AbilityOwnershipResetV1", true)
end

-- Additive counterpart to the reset above, which only ever runs once: a profile created before the
-- starter set changed has its flag set already, so it would never receive a newly-free ability.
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

-- Testing crutch: while AbilityDevMode is on, top up OwnedAbilities with every
-- player-facing ability so the whole roster is castable without buying. Only adds
-- ids (never strips purchases); flip off workspace.AbilityDevMode to stop granting.
-- ADMINS ONLY: the flag is server-wide (/unlock flips it), and these Sets are permanent — without
-- this check every player who joined that server kept the whole paid roster forever.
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

-- MAY USE, which is not the same question as owns. The rotating stock shelf LENDS what it carries for
-- the length of its cycle, so an ability on it can be slotted and cast by anyone; nothing is written to
-- the profile, so it stays fully priced and buyable while it is on loan and simply stops working when
-- the shelf turns over (StockShopService.refresh repairs the rack then).
--
-- Every gate that asks "can this player put this ability on a kart" goes through here. Ownership
-- itself -- what a buy path, the catalogue or an analytics grant asks -- stays ownsAbility.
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

-- Grant an ability outright, for the paths that don't spend Volts (a Robux product, a bundle, an
-- admin grant). True if it was newly granted. Deliberately does NOT touch the loadout: the Volts buy
-- doesn't either, and slotting is the loadout panel's call.
function AbilityService.GrantAbility(player: Player, abilityId: string, source: string?): boolean
	if AbilityConfigs.isDisabled(abilityId) then
		return false
	end
	-- The one `source` that may put an admin-only ability into a profile, the same shape GrantModelSkin
	-- uses for a duel prize: every other caller (crate roll, product, gamepass, dev top-up) is generic and
	-- would otherwise hand Abilities/Admin/* out, so the refusal lives here rather than in each of them.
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
		-- Unless it is only there on loan (an event grant): the grant is what they are paying to keep,
		-- so settling the loan IS the grant. Anything else takes the purchase and hands nothing over.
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

-- Take one back (the admin gift panel's only caller). normalizeLoadout is what makes it land rather
-- than just unrecording it: the rack keeps a slot filled with something they still own.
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

-- The Volts purchase, callable rather than inlined in its remote handler: the stock shelf sells the
-- same abilities at the same price and must not carry a second copy of these rules. The reply is the
-- caller's to send -- each entry point answers on its own remote.
function AbilityService.BuyWithVolts(player: Player, abilityId: string): (boolean, string)
	if AbilityConfigs.isDisabled(abilityId) or AbilityConfigs.isAdminOnly(abilityId) then
		return false, "unavailable"
	end
	if not DataService:GetProfile(player) then
		return false, "no-profile"
	end
	local owned = DataService:Get(player, "OwnedAbilities")
	if type(owned) ~= "table" then owned = {} end
	-- An ability held on ADMIN LOAN is in the owned list without having been bought (a Disco Party
	-- grant, a forced pick), and the event pins it to the shelf precisely so the people who do NOT own
	-- it can buy it. Refusing them as already-owned made that shelf unsellable for the whole event.
	local loaned = Import("AdminLoan").holds(player, "OwnedAbilities", abilityId)
	-- Owning it is no longer a refusal: the second one is bought as a TOKEN -- a spare copy in the
	-- inventory to gift or trade. Which is why the shelf is worth watching once you own what is on it.
	local spare = table.find(owned, abilityId) ~= nil and not loaned
	local price = AbilityShopConfig.priceOf(abilityId)
	if price <= 0 then
		return false, "not-for-sale" -- priced means sellable; see KartShopService.buySkin
	end
	local volts = tonumber(DataService:Get(player, "Coins")) or 0
	if volts < price then
		return false, "not-enough-volts"
	end
	-- Every Volts door onto an ability goes through here, so the rotation is enforced here rather than
	-- at one caller: the stock shop keys its buy by shelf slot and can't be off-shelf, but the garage's
	-- ability tab sells the same catalogue by id and would otherwise ignore the shelf entirely. Lazy,
	-- like KartShopService's kart-shelf check, for the same sibling-service reason.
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
		shopReply(player, "buy", ok, abilityId, if ok then nil else reason)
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
