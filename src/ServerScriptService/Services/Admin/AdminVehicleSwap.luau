--!strict
--@title: AdminVehicleSwap
--[[@description:
	Admin "change car / give vehicle" backend. Swaps a target player's active
	kart to an arbitrary catalog kartId (ownership NOT required — this is an admin
	abuse tool), keeping their on-track pose, then reverts them to their REAL
	EquippedKart when the round ends, on Reset, or when they leave.

	Why a dedicated module (not inline in AdminActions): the swap has to outlive a
	single dispatch — we stash each victim's original EquippedKart and quietly
	temp-grant the forced kartId into OwnedKarts so the spawn lifecycle's
	ownership gate (resolveKartIdForPlayer falls back to Default for un-owned
	karts) lets the un-owned kart spawn. Both must be undone exactly once on
	restore, so the bookkeeping lives in one place.

	Restore is idempotent and triggered from three sites (see integration notes):
	  * RoundService PostRace despawn  -> AdminVehicleSwap.restoreAll()
	  * AdminActions "reset" branch     -> AdminVehicleSwap.restore(uid)
	  * Players.PlayerRemoving          -> AdminVehicleSwap.forget(uid)  (no respawn)

	Deps are injected (KartService + DataService) so this stays a plain module the
	AdminActions Start() can wire without new requires fighting the load order.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local AdminLoan = require(script.Parent.AdminLoan)
local Import = require(script:FindFirstAncestor("Services").Import)

local AdminVehicleSwap = {}

export type Deps = {
	KartService: {
		SpawnFor: (self: any, player: Player, kartName: string?, floorCFrame: CFrame?) -> Model?,
		RespawnKart: (player: Player) -> boolean,
		GetLastRoadCFrame: (self: any, player: Player) -> CFrame?,
	},
	DataService: {
		Get: (self: any, player: Player, path: any) -> any,
		Set: (self: any, player: Player, path: any, value: any) -> (),
		GetProfile: (self: any, player: Player) -> any,
	},
}

-- One record per swapped player. originalKart = the EquippedKart we must put
-- back; tempGranted = true if we injected forcedKart into OwnedKarts (so we know
-- to pull it back out on restore and don't strip a kart they actually own).
type Record = {
	originalKart: string,
	forcedKart: string,
	tempGranted: boolean,
}

local deps: Deps? = nil
local records: { [number]: Record } = {}

function AdminVehicleSwap.configure(d: Deps)
	deps = d
end

-- Best on-track floor CFrame to respawn the swapped kart at, so the swap doesn't
-- yank the player off the course. Prefers the road sampler's last grounded pose
-- (same source RoundService's death-respawn uses); falls back to the kart's live
-- Body position. Returns nil when neither is available (caller does a plain
-- lobby-pad respawn then).
local function poseFloor(player: Player): CFrame?
	local d = deps :: Deps
	local road = d.KartService:GetLastRoadCFrame(player)
	if road then
		return road
	end
	local body = Karts.getBody(Karts.findByOwner(player.UserId))
	if body then
		-- SpawnFor lifts the floor by half the kart's height; drop to the body's
		-- footprint so the new kart lands at roughly the same height.
		return CFrame.new(body.Position - Vector3.new(0, body.Size.Y / 2, 0))
			* (body.CFrame - body.CFrame.Position)
	end
	return nil
end

local function hasTemplate(kartId: string): boolean
	local templates = ReplicatedStorage:FindFirstChild("KartTemplates")
	local base = templates and templates:FindFirstChild("Base")
	return base ~= nil and base:FindFirstChild(kartId) ~= nil
end

-- Force `player`'s active kart to `kartId`, remembering their real EquippedKart
-- to restore later. `by` names the admin on the loan record, so an un-owned kart
-- sitting in a garage can always be traced back to who put it there.
-- Returns (true) on success or (false, reason):
--   "no-deps" / "no-profile" / "unknown-kart" / "no-character" / "spawn-failed".
function AdminVehicleSwap.giveVehicle(player: Player, kartId: string, by: string?): (boolean, string?)
	local d = deps
	if not d then return false, "no-deps" end
	if not d.DataService:GetProfile(player) then return false, "no-profile" end
	if type(kartId) ~= "string" or not KartConfigs.exists(kartId) then
		return false, "unknown-kart"
	end
	-- A KartConfigs row is NOT a model: "Default" has a config but no template, and the
	-- spawn lifecycle destroys the existing kart before it discovers that. Refuse up front, because
	-- everything below this line writes to the persisted profile.
	if not hasTemplate(kartId) then
		return false, "no-model"
	end
	if not player.Character then return false, "no-character" end
	-- ON FOOT is not a state to fix. A player standing in the lobby, in the garage or at a queue pad
	-- has no kart out, and the old path fell through to RespawnKart -- which claims a LOBBY pad, so a
	-- swap handed them a kart they had not asked for and pulled them out of wherever they were
	-- standing. The equip below still persists, so they get the forced kart the moment they next
	-- spawn one, which is the whole point of a timed event.
	local live = Karts.findByOwner(player.UserId) ~= nil

	-- Remember the ORIGINAL kart once: a second swap before a restore must not
	-- overwrite the real kart with the previously-forced one.
	local rec = records[player.UserId]
	if not rec then
		local current = d.DataService:Get(player, "EquippedKart")
		rec = {
			originalKart = if type(current) == "string" then current else "Default",
			forcedKart = kartId,
			tempGranted = false,
		}
		records[player.UserId] = rec
	else
		-- Re-swap: drop the previously temp-granted kart before granting the new
		-- one so OwnedKarts doesn't accumulate forced entries.
		if rec.tempGranted and rec.forcedKart ~= kartId then
			AdminLoan.close(player, "OwnedKarts", rec.forcedKart)
			rec.tempGranted = false
		end
		rec.forcedKart = kartId
	end

	-- Ownership bypass: the spawn lifecycle falls back to Default for an un-owned
	-- EquippedKart, so temp-grant the forced kart into OwnedKarts. Through AdminLoan
	-- rather than by hand, so the grant is also written to the PROFILE -- a server
	-- that dies before restore() runs would otherwise leave a free kart behind, and
	-- nothing left to say where it came from.
	rec.tempGranted = AdminLoan.open(player, "OwnedKarts", kartId, by)

	d.DataService:Set(player, "EquippedKart", kartId)

	if not live then
		return true -- persisted only; their next spawn is the forced kart
	end

	-- Rebuilt UNDER them: their own floor pose, never a pad. Training is the case that made this
	-- matter -- a plain respawn there claims a lobby pad and teleports them out of the training area
	-- mid-session, so TrainingService rebuilds in place instead.
	local floor = poseFloor(player)
	local model: Model?
	if floor then
		model = d.KartService:SpawnFor(player, kartId, floor)
	elseif Import("TrainingService").respawnInPlace(player) then
		model = Karts.findByOwner(player.UserId)
	else
		model = if d.KartService.RespawnKart(player) then Karts.findByOwner(player.UserId) else nil
	end
	if not model then
		-- Their old kart is already gone by now, so returning bare would strand them on foot with a
		-- forced EquippedKart persisted. Undo the data, then respawn WITHOUT restore's "must still
		-- have a kart" gate — not having one is precisely the state we're recovering from.
		AdminVehicleSwap.restore(player.UserId, false)
		if player.Character then
			d.KartService.RespawnKart(player)
		end
		return false, "spawn-failed"
	end
	return true
end

-- Is this player currently held on a forced kart? The kart-equip gate asks before letting them pick
-- another; the record here is the only authority on it, because a kart-only event writes nothing to
-- AdminForceLoadout's own books.
function AdminVehicleSwap.isSwapped(uid: number): boolean
	return records[uid] ~= nil
end

-- Put `player` back on their original EquippedKart and respawn it. Idempotent:
-- a no-op if they were never swapped. respawn=false only restores the data
-- (used when the kart is about to be despawned anyway, e.g. round end).
function AdminVehicleSwap.restore(uid: number, respawn: boolean?)
	local rec = records[uid]
	if not rec then return end
	records[uid] = nil
	local d = deps
	if not d then return end
	local player = Players:GetPlayerByUserId(uid)
	if not player or not d.DataService:GetProfile(player) then return end

	-- Pull the temp-granted kart back out of OwnedKarts (only if WE granted it).
	if rec.tempGranted then
		AdminLoan.close(player, "OwnedKarts", rec.forcedKart)
	end

	d.DataService:Set(player, "EquippedKart", rec.originalKart)

	-- Same rule as the swap: only rebuild a kart that is actually out. Handing one back to somebody
	-- standing in the lobby is the same unwanted spawn in the other direction.
	if respawn ~= false and player.Character and Karts.findByOwner(uid) then
		local floor = poseFloor(player)
		if floor then
			d.KartService:SpawnFor(player, rec.originalKart, floor)
		elseif not Import("TrainingService").respawnInPlace(player) then
			d.KartService.RespawnKart(player)
		end
	end
end

-- Restore everyone still holding a forced kart. respawn defaults to false: the
-- round-end caller despawns karts itself, so we only need to fix the data.
function AdminVehicleSwap.restoreAll(respawn: boolean?)
	local uids: { number } = {}
	for uid in records do
		table.insert(uids, uid)
	end
	for _, uid in uids do
		AdminVehicleSwap.restore(uid, respawn)
	end
end

-- Drop bookkeeping without touching data/karts. For PlayerRemoving: the profile
-- is being released, and we must NOT persist a temp-granted kart — so write the
-- original EquippedKart + ungrant while the profile is still live, then forget.
function AdminVehicleSwap.forget(uid: number)
	AdminVehicleSwap.restore(uid, false)
end

return AdminVehicleSwap
