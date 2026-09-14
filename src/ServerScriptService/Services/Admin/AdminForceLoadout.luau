--!strict
--@title: AdminForceLoadout
--[[@description:
	The timed "everyone drives X" event: one kart and/or one ability forced on every player of every
	live server until the clock runs out, then handed back to whatever each player really had.

	Carried the way VoltDropService carries its global drop -- Broadcast to the servers running when
	it is armed, plus a DataStore record read ONCE at boot so a server that starts mid-event catches
	up. There is no poll after that: the deadline travels with the record, so a server that misses
	the stop message still expires on its own.

	The kart half is AdminVehicleSwap's job (ownership bypass, pose-preserving respawn, restore); this
	module only decides WHO gets swapped and WHEN they get handed back. The ability half is here
	because nothing else needed it: same shape -- remember the rack, temp-grant the forced id, put it
	in slot 1, undo all three on restore.

	The forced ability is ADDED, not substituted: it takes the LAST slot (the third, by default) and
	the player keeps the two they chose. Slot 1 used to be taken instead, which reads as having your
	loadout replaced rather than as being handed something -- and it took the slot most players have
	their main on. Every slot is not an option either: AbilitySlotConfig floors a rack at 3 and
	normalizeLoadout drops duplicates, so "all three are Rocket" is not a state the invariant holds.

	While the event runs that slot is LOCKED (AbilityService's keyed slot-lock hook) and so is the
	kart, so the thing being handed out cannot be immediately swapped back out in the garage or in
	training. Both locks lift with the event.
]]

local DataStoreService = game:GetService("DataStoreService")
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local SlotConfig = require(ReplicatedStorage.Scripts.Abilities.Util.AbilitySlotConfig)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local Network = require(ReplicatedStorage.Scripts.Network)

local Import = require(script:FindFirstAncestor("Services").Import)
local AdminVehicleSwap = require(script.Parent.AdminVehicleSwap)
local AdminLoan = require(script.Parent.AdminLoan)

local AdminForceLoadout = {}

local TOPIC = "AdminForceLoadout"
local STORE = "AdminForceLoadout_v1"
local KEY = "live"
local DEFAULT_MINUTES = 5
local MAX_MINUTES = 120

-- Replicated state for anything that wants to SHOW the running event. Named on workspace for the
-- same reason VoltDropConfig.Event.Attr is: every client already has it, with no remote and no
-- join-time handshake. The lobby's corner badge (EventBadgeController) is the reader.
AdminForceLoadout.WHAT_ATTR = "ForceLoadout"
AdminForceLoadout.ENDS_ATTR = "ForceLoadoutEnds"
AdminForceLoadout.BY_ATTR = "ForceLoadoutBy"
-- WHAT_ATTR is `describe()` -- two ids joined by " + " -- which is a LABEL, not something to parse. The
-- halves are published separately so a badge can pick the right icon without splitting a string.
AdminForceLoadout.KART_ATTR = "ForceLoadoutKart"
AdminForceLoadout.ABILITY_ATTR = "ForceLoadoutAbility"
-- "Another surface is announcing this one." The Disco Party runs through this module, so without it the
-- disco badge and the force badge would both be up, describing the same event in different words.
AdminForceLoadout.QUIET_ATTR = "ForceLoadoutQuiet"
local WHAT_ATTR, ENDS_ATTR, BY_ATTR =
	AdminForceLoadout.WHAT_ATTR, AdminForceLoadout.ENDS_ATTR, AdminForceLoadout.BY_ATTR
local KART_ATTR, ABILITY_ATTR, QUIET_ATTR =
	AdminForceLoadout.KART_ATTR, AdminForceLoadout.ABILITY_ATTR, AdminForceLoadout.QUIET_ATTR

export type Event = {
	kart: string?,
	ability: string?,
	endsAt: number,
	by: string?,
	-- Set by a caller that announces the event ITSELF. The Disco Party is a forced ability with its own
	-- name and its own two lines; without this it also said "Admin event -- everyone is on DiscoFever",
	-- which is the same news told twice, in the wrong words the second time.
	quiet: boolean?,
}

export type Deps = {
	DataService: {
		Get: (self: any, player: Player, path: any) -> any,
		Set: (self: any, player: Player, path: any, value: any) -> (),
		GetProfile: (self: any, player: Player) -> any,
	},
}

-- What each player really had before the event touched their rack. The kart's equivalent lives in
-- AdminVehicleSwap; keeping the two apart means /reset can undo one without the other.
type Record = {
	rack: { string },
	mirror: string?,
	tempGranted: string?,
}

local deps: Deps? = nil
local event: Event? = nil
local records: { [number]: Record } = {}

function AdminForceLoadout.configure(d: Deps)
	deps = d
end

-- A player whose kart swaps under them with no explanation reads it as a bug. Sent with no sender at
-- all (AnnounceBanner's third shape) -- the event is the game talking, not an admin.
local function announce(text: string)
	Network:FireAllClients("AdminAnnounce", nil, text, nil)
end

local function forceAbility(player: Player, abilityId: string, by: string?): boolean
	local d = deps
	if not d or not d.DataService:GetProfile(player) then
		return false
	end

	-- Remember the ORIGINAL rack once: a second force before a restore must not save the previously
	-- forced id as the thing to hand back.
	local rec = records[player.UserId]
	if not rec then
		local rack = d.DataService:Get(player, "EquippedAbilities")
		local mirror = d.DataService:Get(player, "EquippedAbility")
		rec = {
			rack = if type(rack) == "table" then table.clone(rack) else {},
			mirror = if type(mirror) == "string" then mirror else nil,
			tempGranted = nil,
		}
		records[player.UserId] = rec
	end

	-- Through AdminLoan, not by hand: the grant is written to the PROFILE first, so a server that
	-- dies before the timer runs out leaves a record the next session can hand back rather than a
	-- free ability nobody can explain.
	if rec.tempGranted and rec.tempGranted ~= abilityId then
		AdminLoan.close(player, "OwnedAbilities", rec.tempGranted)
		rec.tempGranted = nil
	end
	if AdminLoan.open(player, "OwnedAbilities", abilityId, by) then
		rec.tempGranted = abilityId
	end

	local rack = d.DataService:Get(player, "EquippedAbilities")
	rack = if type(rack) == "table" then table.clone(rack) else {}
	-- The LAST slot, and the rack is floored at DEFAULT_SLOTS first so a torn or short profile still
	-- has one to take. Their own picks in slots 1..n-1 are left exactly where they were.
	local width = SlotConfig.clampCount(math.max(#rack, SlotConfig.DEFAULT_SLOTS))
	rack[width] = abilityId
	-- A duplicate is what normalizeLoadout exists to remove, and it would remove THIS one: if they
	-- already had it in an earlier slot, that slot gives way instead.
	for i = 1, width - 1 do
		if rack[i] == abilityId then
			rack[i] = nil
		end
	end
	d.DataService:Set(player, "EquippedAbilities", rack)
	-- `EquippedAbility` is the legacy single and mirrors SLOT ONE, which is still theirs. Writing the
	-- forced id there is what made this read as a loadout replacement; normalizeLoadout keeps the
	-- mirror pointing at whatever slot one ends up holding.
	local AbilityService = Import("AbilityService")
	AbilityService.normalizeLoadout(player)
	-- Stamped explicitly: normalizeLoadout only stamps when IT changed something, and the rack was
	-- already written above -- so a player mid-race would have kept the old slot attributes, which is
	-- what the HUD and every spectator read the cards from.
	AbilityService.stampLoadout(player)
	return true
end

-- Which slot the running event pinned, or nil. Read by AbilityService's equip gate, so the ability
-- handed out cannot be swapped straight back out in the garage while the event is still running.
function AdminForceLoadout.lockedSlot(player: Player): number?
	local live = event
	if not live or not live.ability or not records[player.UserId] then
		return nil
	end
	local d = deps
	local rack = if d then d.DataService:Get(player, "EquippedAbilities") else nil
	local width = SlotConfig.clampCount(if type(rack) == "table" then math.max(#rack, SlotConfig.DEFAULT_SLOTS) else SlotConfig.DEFAULT_SLOTS)
	return width
end

-- Whether `player` is currently held on a forced KART. The kart equip gate asks before letting them
-- pick another: a swap they can undo in the garage two seconds later is not an event.
function AdminForceLoadout.kartLocked(player: Player): boolean
	-- AdminVehicleSwap's books, not this module's: a kart-only event never touches `records` here, so
	-- asking those would have left every kart-only force unlocked.
	local live = event
	return live ~= nil and live.kart ~= nil and AdminVehicleSwap.isSwapped(player.UserId)
end

local function restoreAbility(uid: number)
	local rec = records[uid]
	if not rec then
		return
	end
	records[uid] = nil
	local d = deps
	local player = if d then Players:GetPlayerByUserId(uid) else nil
	if not d or not player or not d.DataService:GetProfile(player) then
		return
	end

	if rec.tempGranted then
		AdminLoan.close(player, "OwnedAbilities", rec.tempGranted)
	end
	d.DataService:Set(player, "EquippedAbilities", rec.rack)
	-- Restored even though the force no longer writes it: a record saved by an OLDER build did, and a
	-- session that started before this change still has to be handed its own slot-one id back.
	if rec.mirror then
		d.DataService:Set(player, "EquippedAbility", rec.mirror)
	end
	local AbilityService = Import("AbilityService")
	AbilityService.normalizeLoadout(player)
	AbilityService.stampLoadout(player)
end

local function applyTo(player: Player): (boolean, string?)
	local live = event
	if not live then
		return false, "no-event"
	end
	-- A forced loadout is the sharpest of the admin toys and this one outlives the press: it lands on
	-- joiners for the length of the window. A ranked racer is skipped rather than queued -- and skipped
	-- for good, since the window is checked again the next time they are handled.
	-- A first race is spared by the same guard, and this is the door the Disco Party comes through too.
	local protected = Import("RankGuard").reason(player)
	if protected then
		return false, protected
	end
	local kartOk, why = true, nil :: string?
	if live.kart then
		kartOk, why = AdminVehicleSwap.giveVehicle(player, live.kart, live.by)
	end
	local abilityOk = true
	if live.ability then
		abilityOk = forceAbility(player, live.ability, live.by)
		if not abilityOk then
			why = why or "no-profile"
		end
	end
	return kartOk and abilityOk, why
end

local function restoreEveryone()
	AdminVehicleSwap.restoreAll(true)
	local uids: { number } = {}
	for uid in records do
		table.insert(uids, uid)
	end
	for _, uid in uids do
		restoreAbility(uid)
	end
end

local function sanitize(raw: any): Event?
	if type(raw) ~= "table" or type(raw.endsAt) ~= "number" then
		return nil
	end
	local kart = if type(raw.kart) == "string" and KartConfigs.exists(raw.kart) then raw.kart else nil
	local ability = if type(raw.ability) == "string" and AbilityConfigs.exists(raw.ability) then raw.ability else nil
	if not kart and not ability then
		return nil
	end
	return {
		kart = kart,
		ability = ability,
		endsAt = math.floor(raw.endsAt),
		by = if type(raw.by) == "string" then raw.by else nil,
		quiet = raw.quiet == true,
	}
end

-- "Tank + Rocket", or just the half that is set. Public because every caller that prints the event
-- wants it, and `{ rec.kart, rec.ability }` with a nil in it is a table with a hole -- table.concat
-- over that returns "" as readily as the right answer.
-- NAMES, never ids. This string is read by an admin in a toast and by every player through the event
-- badge, and "Kart2 + NitroBoost" tells neither of them what they are about to be driving.
local function describe(rec: Event): string
	local parts: { string } = {}
	if rec.kart then
		local kart = KartConfigs.descriptorOf(rec.kart)
		table.insert(parts, (kart and kart.Name) or rec.kart)
	end
	if rec.ability then
		local ability = AbilityConfigs.get(rec.ability)
		table.insert(parts, (ability and ability.Name) or rec.ability)
	end
	return table.concat(parts, " + ")
end

AdminForceLoadout.describe = describe

local function setEvent(rec: Event?)
	local previous = event
	if rec and previous and previous.endsAt == rec.endsAt
		and previous.kart == rec.kart and previous.ability == rec.ability then
		return
	end

	event = rec
	-- The panel and any HUD read the live event off these; there is no per-client remote for it, and
	-- a countdown that ticks from the server's own deadline can't drift out of agreement with it.
	workspace:SetAttribute(WHAT_ATTR, if rec then describe(rec) else nil)
	workspace:SetAttribute(ENDS_ATTR, if rec then rec.endsAt else nil)
	workspace:SetAttribute(BY_ATTR, if rec then rec.by else nil)
	workspace:SetAttribute(KART_ATTR, if rec then rec.kart else nil)
	workspace:SetAttribute(ABILITY_ATTR, if rec then rec.ability else nil)
	workspace:SetAttribute(QUIET_ATTR, if rec and rec.quiet then true else nil)

	if not rec then
		if previous then
			restoreEveryone()
			if not previous.quiet then
				announce("Admin event over — back to your own kart")
			end
		end
		return
	end

	if previous then
		-- Overlapping events: hand everyone back first so the NEW event's records remember their real
		-- loadout rather than the old event's forced one.
		restoreEveryone()
	end
	for _, player in Players:GetPlayers() do
		task.spawn(applyTo, player)
	end
	local minutes = math.max(1, math.floor((rec.endsAt - os.time()) / 60 + 0.5))
	-- Says ADMIN out loud. A kart that changes under you is alarming, and "you have been given
	-- something, briefly, by a person" is the only reading that isn't a bug report.
	if not rec.quiet then
		announce(string.format("Admin event%s — everyone is on %s for %d min",
			if rec.by then " by " .. rec.by else "", describe(rec), minutes))
	end

	task.spawn(function()
		while event == rec do
			if os.time() >= rec.endsAt then
				setEvent(nil)
				return
			end
			task.wait(1)
		end
	end)
end

local function store(): any
	local ok, ds = pcall(function()
		return DataStoreService:GetDataStore(STORE)
	end)
	return if ok then ds else nil
end

-- A server that boots mid-event never heard the Broadcast. The record is written once when the event
-- is armed and cleared when it is called off; it is read ONCE at boot, never polled -- the deadline
-- travels with it, so a stale record costs at most the remainder of a window that was already paid for.
-- STUDIO NEVER WRITES IT. Broadcast already keeps a Studio publish local (there is nowhere else to
-- send it), but the record is the other half of "global" and it outlives the session: a `/disco` typed
-- to see what it looks like would be picked up by every LIVE server that booted afterwards, for the
-- rest of its window. Testing must not reach production, so in Studio the event is this session only.
local function writeRecord(rec: Event?)
	if RunService:IsStudio() then
		return
	end
	local ds = store()
	if not ds then
		return
	end
	task.spawn(function()
		local ok, err = pcall(function()
			if rec then
				ds:SetAsync(KEY, rec)
			else
				ds:RemoveAsync(KEY)
			end
		end)
		if not ok then
			warn(`[AdminForceLoadout] record not saved: {err} — servers starting from now will miss it`)
		end
	end)
end

-- Arm the event on EVERY live server. minutes defaults to 5, kartId/abilityId are both optional but
-- at least one is required. `here` keeps it to THIS server: no record, no publish, so no other server
-- and no future one ever hears about it. Returns the event, or nil + why not.
function AdminForceLoadout.start(
	kartId: string?,
	abilityId: string?,
	minutes: number?,
	by: string?,
	here: boolean?,
	quiet: boolean?
): (Event?, string?)
	if kartId and not KartConfigs.exists(kartId) then
		return nil, `no kart called '{kartId}'`
	end
	if abilityId and not AbilityConfigs.exists(abilityId) then
		return nil, `no ability called '{abilityId}'`
	end
	if abilityId and AbilityConfigs.isDisabled(abilityId) then
		return nil, `'{abilityId}' is disabled`
	end
	if not kartId and not abilityId then
		return nil, "name a kart, an ability, or both"
	end

	local mins = math.clamp(minutes or DEFAULT_MINUTES, 1, MAX_MINUTES)
	local rec: Event = {
		kart = kartId,
		ability = abilityId,
		endsAt = os.time() + math.floor(mins * 60),
		by = by,
		quiet = quiet == true,
	}
	if here then
		setEvent(rec)
		return rec
	end
	writeRecord(rec)
	-- Dispatches locally before it leaves, so this server arms itself through the same subscriber.
	Import("Broadcast").publish(TOPIC, rec :: any)
	return rec
end

function AdminForceLoadout.stop(here: boolean?): boolean
	local was = event ~= nil
	if here then
		setEvent(nil)
		return was
	end
	writeRecord(nil)
	Import("Broadcast").publish(TOPIC, { stop = true })
	return was
end

-- The running event, or nil. Copied -- callers print it, they don't own it.
function AdminForceLoadout.status(): Event?
	return if event then table.clone(event) else nil
end

-- PlayerRemoving: the profile is about to be released, and it must NOT persist a temp-granted
-- ability or a forced rack. Writes the real loadout back while the profile is still live.
function AdminForceLoadout.forget(uid: number)
	restoreAbility(uid)
end

function AdminForceLoadout.attach()
	-- Keyed, so a football match running at the same time keeps its own pinned slot.
	Import("AbilityService").setSlotLockHook("forceLoadout", AdminForceLoadout.lockedSlot)

	Import("Broadcast").subscribe(TOPIC, function(msg)
		if type(msg) ~= "table" then
			return
		end
		if msg.stop then
			setEvent(nil)
			return
		end
		local rec = sanitize(msg)
		if rec and os.time() < rec.endsAt then
			setEvent(rec)
		end
	end)

	-- Joiners during the window get the same treatment; without this the event would read as
	-- "whoever happened to be here when it started".
	Players.PlayerAdded:Connect(function(player)
		if not event then
			return
		end
		task.delay(3, function()
			if event and player.Parent then
				applyTo(player)
			end
		end)
	end)

	task.spawn(function()
		-- Isolated in both directions: a Studio session must not inherit a LIVE event either, or an
		-- admin testing something unrelated finds their kart swapped by a party running in production.
		if RunService:IsStudio() then
			return
		end
		local ds = store()
		if not ds then
			return
		end
		local ok, raw = pcall(function()
			return ds:GetAsync(KEY)
		end)
		local rec = if ok then sanitize(raw) else nil
		if rec and os.time() < rec.endsAt then
			setEvent(rec)
		end
	end)
end

return AdminForceLoadout
