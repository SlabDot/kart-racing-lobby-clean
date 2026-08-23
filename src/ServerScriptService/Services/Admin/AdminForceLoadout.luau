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

	Slot 1 only, deliberately: AbilitySlotConfig floors a rack at 3 slots and normalizeLoadout drops
	duplicates, so "every slot is Rocket" is not a state the loadout invariant can hold.
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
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
-- join-time handshake. Nothing on the client reads these yet -- the panel's Force cards are fire-only
-- and /forcekart reports from the server -- but a HUD countdown needs no new plumbing to appear.
AdminForceLoadout.WHAT_ATTR = "ForceLoadout"
AdminForceLoadout.ENDS_ATTR = "ForceLoadoutEnds"
AdminForceLoadout.BY_ATTR = "ForceLoadoutBy"
local WHAT_ATTR, ENDS_ATTR, BY_ATTR =
	AdminForceLoadout.WHAT_ATTR, AdminForceLoadout.ENDS_ATTR, AdminForceLoadout.BY_ATTR

export type Event = {
	kart: string?,
	ability: string?,
	endsAt: number,
	by: string?,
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
	rack[1] = abilityId
	d.DataService:Set(player, "EquippedAbilities", rack)
	d.DataService:Set(player, "EquippedAbility", abilityId)
	Import("AbilityService").normalizeLoadout(player)
	return true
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
	if rec.mirror then
		d.DataService:Set(player, "EquippedAbility", rec.mirror)
	end
	Import("AbilityService").normalizeLoadout(player)
end

local function applyTo(player: Player): (boolean, string?)
	local live = event
	if not live then
		return false, "no-event"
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
	}
end

-- "Tank + Rocket", or just the half that is set. Public because every caller that prints the event
-- wants it, and `{ rec.kart, rec.ability }` with a nil in it is a table with a hole -- table.concat
-- over that returns "" as readily as the right answer.
local function describe(rec: Event): string
	local parts: { string } = {}
	if rec.kart then
		table.insert(parts, rec.kart)
	end
	if rec.ability then
		table.insert(parts, rec.ability)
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

	if not rec then
		if previous then
			restoreEveryone()
			announce("Admin event over — back to your own kart")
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
	announce(string.format("Admin event%s — everyone is on %s for %d min",
		if rec.by then " by " .. rec.by else "", describe(rec), minutes))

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
local function writeRecord(rec: Event?)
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
function AdminForceLoadout.start(kartId: string?, abilityId: string?, minutes: number?, by: string?, here: boolean?): (Event?, string?)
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
