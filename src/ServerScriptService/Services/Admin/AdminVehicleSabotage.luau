--!strict
--@title: AdminVehicleSabotage
--[[@description:
	Server helpers for two admin "chaos" commands that mess with a victim's
	VEHICLE (not just its motion), kept out of AdminActions so that file stays a
	dispatcher. Both are PERSISTENT (re-stamped by the AdminActions keep-alive
	loop) and reversible.

	  * removeWheels / addWheels — hide every BasePart tagged "Wheel" in the kart
	    (wheels, rims, tires — whatever the author tagged; falls back to the
	    Motor6D_WheelFL/FR/RL/RR joint meshes on un-tagged karts) and PIN it in place
	    until restored. Immobilise = Effects.slow(0) + Effects.stun every refresh
	    (re-applied so the integrator can't accelerate back between stamps),
	    bypassing immunity first so a God'd victim still locks up. addWheels un-
	    hides the wheels and drops the registration (the loop stops re-stamping;
	    the slow/stun self-expire on their next deadline).

	  * deleteCar / restoreCar — route through the real kart lifecycle instead of
	    hiding parts. deleteCar = KartService:DespawnFor (destroys the model, so
	    every client tears down: spectators drop the kart, the victim's camera frees
	    back to their character and all FX stop, and the driver is unmounted on
	    foot). restoreCar = KartService:SpawnFor at the victim's last on-road pose
	    (re-equips a fresh kart + re-mounts). The keep-alive loop re-despawns anyone
	    still in `carless`, so a death-respawn can't hand the car back.

	State lives in module-scoped sets keyed by UserId so AdminActions' single keep-
	alive loop can re-stamp the immobilise / re-despawn each tick and the reset /
	PlayerRemoving paths can wipe a victim cleanly. The caller owns the loop; this
	module owns the per-kart mechanics and the bookkeeping sets.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")

local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)

local AdminVehicleSabotage = {}

-- Any BasePart tagged with this in Studio (wheels, rims, tires — whatever the
-- kart author wants gone) is hidden by removeWheels.
local WHEEL_TAG = "Wheel"

-- Legacy fallback: the four drive-wheel joints; their Part1 is the visible wheel
-- mesh. Used only when a kart has no "Wheel"-tagged parts.
local WHEEL_JOINTS = { "Motor6D_WheelFL", "Motor6D_WheelFR", "Motor6D_WheelRL", "Motor6D_WheelRR",
	"Motor6D_WheelBL", "Motor6D_WheelBR" }

-- Marker so addWheels knows which parts WE hid (vs. parts already invisible by
-- design — e.g. probes/hitbox viz) and the transparency to put back. Per-part.
local HIDDEN_T_ATTR = "AdminHide_OrigT"

-- Persistent rosters (UserId -> true). AdminActions' keep-alive loop re-stamps
-- the immobilise for everyone in wheelless; both are cleared on reset / leave.
AdminVehicleSabotage.wheelless = {} :: { [number]: boolean }
AdminVehicleSabotage.carless = {} :: { [number]: boolean }

-- ── wheel hiding ───────────────────────────────────────────────────────────

local function wheelParts(kart: Model): { BasePart }
	local out: { BasePart } = {}

	-- Preferred: every BasePart in the kart tagged "Wheel" (wheels + rims + tires).
	for _, d in kart:GetDescendants() do
		if d:IsA("BasePart") and CollectionService:HasTag(d, WHEEL_TAG) then
			table.insert(out, d)
		end
	end
	if #out > 0 then return out end

	-- Fallback for un-tagged karts: the four drive-wheel joint meshes.
	local body = Karts.getBody(kart)
	if not body then return out end
	for _, jointName in WHEEL_JOINTS do
		local joint = body:FindFirstChild(jointName)
		if joint and joint:IsA("Motor6D") and joint.Part1 then
			table.insert(out, joint.Part1 :: BasePart)
		end
	end
	return out
end

local function hidePart(part: BasePart)
	if part:GetAttribute(HIDDEN_T_ATTR) ~= nil then return end -- already hidden by us
	part:SetAttribute(HIDDEN_T_ATTR, part.Transparency)
	part.Transparency = 1
end

local function showPart(part: BasePart)
	local orig = part:GetAttribute(HIDDEN_T_ATTR)
	if typeof(orig) == "number" then
		part.Transparency = orig
		part:SetAttribute(HIDDEN_T_ATTR, nil)
	end
end

-- ── public commands ──────────────────────────────────────────────────────────

-- Re-stamp the hard pin for a wheelless kart. Called both on apply and every
-- keep-alive tick; `bypass` strips immunity so a God'd victim still locks. dur
-- should outlast the loop interval so the freeze never lapses between stamps.
function AdminVehicleSabotage.stampImmobile(kart: Model, bypass: (Model) -> (), dur: number)
	bypass(kart)
	Effects.slow(kart, 0, dur)
	Effects.stun(kart, dur)
end

-- removeWheels: register + hide the wheels + first immobilise stamp. Returns true
-- if the victim has a kart (so the panel reports an honest hit).
function AdminVehicleSabotage.removeWheels(uid: number, kart: Model, bypass: (Model) -> (), dur: number): boolean
	for _, p in wheelParts(kart) do
		hidePart(p)
	end
	-- A ThinKart's wheels only exist client-side (KartVisualGraft), so the hide above finds nothing
	-- there; the attribute is what each client acts on for its own grafted parts.
	kart:SetAttribute("Sabotage_NoWheels", true)
	AdminVehicleSabotage.wheelless[uid] = true
	AdminVehicleSabotage.stampImmobile(kart, bypass, dur)
	return true
end

-- addWheels: un-register + un-hide. Drops the slow/stun re-stamp (they self-expire);
-- also clears them now so the kart frees up immediately instead of on the deadline.
-- Returns whether there was anything to undo, so the panel can't report a green
-- "wheels restored" for a victim who never lost them.
function AdminVehicleSabotage.addWheels(uid: number, kart: Model?): boolean
	local was = AdminVehicleSabotage.wheelless[uid] == true
	AdminVehicleSabotage.wheelless[uid] = nil
	if kart then
		for _, p in wheelParts(kart) do
			showPart(p)
		end
		kart:SetAttribute("Sabotage_NoWheels", nil)
		Effects.clear(kart, "Slow")
		Effects.clear(kart, "Stun")
	end
	return was
end

-- The slice of KartService.Main this module drives. Injected by the caller so we
-- stay a plain module (no KartService require fighting the load order).
export type KartLifecycle = {
	DespawnFor: (self: any, player: Player) -> (),
	SpawnFor: (self: any, player: Player, kartName: string?, floorCFrame: CFrame?) -> Model?,
	GetLastRoadCFrame: (self: any, player: Player) -> CFrame?,
}

-- deleteCar: UNEQUIP the victim — route through the real lifecycle so the teardown
-- syncs to everyone. DespawnFor destroys the kart model (spectators drop it, the
-- victim's camera frees + FX stop, driver unmounts on foot). Registers `carless`
-- so the keep-alive loop re-despawns through any death-respawn. `setDriveEnabled`
-- (nil-safe) flips the client drive gate off so input is ignored on foot. Returns
-- true if it landed (victim had a kart to remove).
function AdminVehicleSabotage.deleteCar(uid: number, kartService: KartLifecycle, setDriveEnabled: ((Player, boolean) -> ())?): boolean
	local player = Players:GetPlayerByUserId(uid)
	if not player then return false end
	local hadKart = Karts.findByOwner(uid) ~= nil
	AdminVehicleSabotage.carless[uid] = true
	if setDriveEnabled then setDriveEnabled(player, false) end
	kartService:DespawnFor(player)
	return hadKart
end

-- restoreCar: RE-EQUIP the victim — SpawnFor a fresh kart at their last on-road
-- pose (falls back to a lobby pad when there's no sample) and flip the drive gate
-- back on. No-op if the player is gone (they'll get a kart on their next spawn).
-- Returns whether they ended up with a kart.
function AdminVehicleSabotage.restoreCar(uid: number, kartService: KartLifecycle, setDriveEnabled: ((Player, boolean) -> ())?): boolean
	AdminVehicleSabotage.carless[uid] = nil
	local player = Players:GetPlayerByUserId(uid)
	if not player then return false end
	local floor = kartService:GetLastRoadCFrame(player)
	kartService:SpawnFor(player, nil, floor)
	if setDriveEnabled then setDriveEnabled(player, true) end
	return Karts.findByOwner(uid) ~= nil
end

-- Re-assert the deleted-car state for everyone still in `carless`: if a death-
-- respawn (or any path) handed them a kart back, despawn it again. Called each
-- keep-alive tick, mirroring the wheelless immobilise re-stamp.
function AdminVehicleSabotage.restampCarless(kartService: KartLifecycle)
	for uid in AdminVehicleSabotage.carless do
		if Karts.findByOwner(uid) then
			local player = Players:GetPlayerByUserId(uid)
			if player then kartService:DespawnFor(player) end
		end
	end
end

-- Full per-victim cleanup for the reset branch + PlayerRemoving. The roster drops
-- regardless so the loop stops re-stamping; restoreCar no-ops if the player left.
function AdminVehicleSabotage.clear(uid: number, kart: Model?, kartService: KartLifecycle, setDriveEnabled: ((Player, boolean) -> ())?)
	if AdminVehicleSabotage.wheelless[uid] then
		AdminVehicleSabotage.addWheels(uid, kart)
	end
	if AdminVehicleSabotage.carless[uid] then
		AdminVehicleSabotage.restoreCar(uid, kartService, setDriveEnabled)
	end
end

return AdminVehicleSabotage
