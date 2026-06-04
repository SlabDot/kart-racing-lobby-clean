--!strict
--@title: AdminVehicleSabotage
--[[@description:
	Server helpers for two admin "chaos" commands that mess with a victim's
	VEHICLE (not just its motion), kept out of AdminActions so that file stays a
	dispatcher. Both are PERSISTENT (re-stamped by the AdminActions keep-alive
	loop) and reversible.

	  * removeWheels / addWheels — hide the 4 wheel PARTS (the Part1 of the
	    Motor6D_WheelFL/FR/RL/RR joints under Body) and PIN the kart in place
	    until restored. Immobilise = Effects.slow(0) + Effects.stun every refresh
	    (re-applied so the integrator can't accelerate back between stamps),
	    bypassing immunity first so a God'd victim still locks up. addWheels un-
	    hides the wheels and drops the registration (the loop stops re-stamping;
	    the slow/stun self-expire on their next deadline).

	  * deleteCar / restoreCar — make the WHOLE kart vanish (every BasePart goes
	    transparent + non-colliding + non-query, so the player can't ride or bump
	    it) and unmount the driver so they DROP OUT and walk on foot. restoreCar
	    un-hides every part and re-mounts the driver into the seat. In-round only:
	    both no-op unless the victim currently has a spawned kart.

	State lives in module-scoped sets keyed by UserId so AdminActions' single keep-
	alive loop can re-stamp the immobilise each tick and the reset / PlayerRemoving
	paths can wipe a victim cleanly. The caller owns the loop; this module owns the
	per-kart mechanics and the bookkeeping sets.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Effects = require(ReplicatedStorage.Shared.Abilities.Util.Effects)
local Karts = require(ReplicatedStorage.Shared.Abilities.Util.Karts)

local AdminVehicleSabotage = {}

-- The four drive-wheel joints; their Part1 is the visible wheel mesh.
local WHEEL_JOINTS = { "Motor6D_WheelFL", "Motor6D_WheelFR", "Motor6D_WheelRL", "Motor6D_WheelRR" }

-- Marker so a restore knows which parts WE hid (vs. parts already invisible by
-- design — e.g. probes/hitbox viz) and what to put back. Stamped per-part.
local HIDDEN_T_ATTR = "AdminHide_OrigT"
local HIDDEN_COLL_ATTR = "AdminHide_OrigColl"
local HIDDEN_QUERY_ATTR = "AdminHide_OrigQuery"

-- Persistent rosters (UserId -> true). AdminActions' keep-alive loop re-stamps
-- the immobilise for everyone in wheelless; both are cleared on reset / leave.
AdminVehicleSabotage.wheelless = {} :: { [number]: boolean }
AdminVehicleSabotage.carless = {} :: { [number]: boolean }

-- ── wheel hiding ───────────────────────────────────────────────────────────

local function wheelParts(kart: Model): { BasePart }
	local body = Karts.getBody(kart)
	local out: { BasePart } = {}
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

-- ── whole-kart hiding (delete car) ───────────────────────────────────────────

local function hideWholeKart(kart: Model)
	for _, d in kart:GetDescendants() do
		if d:IsA("BasePart") and d:GetAttribute(HIDDEN_T_ATTR) == nil then
			d:SetAttribute(HIDDEN_T_ATTR, d.Transparency)
			d:SetAttribute(HIDDEN_COLL_ATTR, d.CanCollide)
			d:SetAttribute(HIDDEN_QUERY_ATTR, d.CanQuery)
			d.Transparency = 1
			d.CanCollide = false
			d.CanQuery = false
		end
	end
end

local function showWholeKart(kart: Model)
	for _, d in kart:GetDescendants() do
		if d:IsA("BasePart") and d:GetAttribute(HIDDEN_T_ATTR) ~= nil then
			local t = d:GetAttribute(HIDDEN_T_ATTR)
			local coll = d:GetAttribute(HIDDEN_COLL_ATTR)
			local query = d:GetAttribute(HIDDEN_QUERY_ATTR)
			if typeof(t) == "number" then d.Transparency = t end
			if typeof(coll) == "boolean" then d.CanCollide = coll end
			if typeof(query) == "boolean" then d.CanQuery = query end
			d:SetAttribute(HIDDEN_T_ATTR, nil)
			d:SetAttribute(HIDDEN_COLL_ATTR, nil)
			d:SetAttribute(HIDDEN_QUERY_ATTR, nil)
		end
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
	AdminVehicleSabotage.wheelless[uid] = true
	AdminVehicleSabotage.stampImmobile(kart, bypass, dur)
	return true
end

-- addWheels: un-register + un-hide. Drops the slow/stun re-stamp (they self-expire);
-- also clears them now so the kart frees up immediately instead of on the deadline.
function AdminVehicleSabotage.addWheels(uid: number, kart: Model?)
	AdminVehicleSabotage.wheelless[uid] = nil
	if kart then
		for _, p in wheelParts(kart) do
			showPart(p)
		end
		Effects.clear(kart, "Slow")
		Effects.clear(kart, "Stun")
	end
end

-- deleteCar: hide the whole kart + unmount the driver so they walk. Needs the
-- DriverMount module passed in (server-only require lives in AdminActions). Returns
-- true if it landed (victim had a kart).
function AdminVehicleSabotage.deleteCar(uid: number, kart: Model, driverMount: any): boolean
	hideWholeKart(kart)
	AdminVehicleSabotage.carless[uid] = true
	local character = Karts.getRiderCharacter(uid)
	if character and driverMount then
		driverMount.unmount(character)
	end
	return true
end

-- restoreCar: un-hide + re-mount the driver into the seat (re-pin so they ride
-- again). No-op restore of mount if the seat or character is gone (respawn handles it).
function AdminVehicleSabotage.restoreCar(uid: number, kart: Model?, driverMount: any)
	AdminVehicleSabotage.carless[uid] = nil
	if not kart then return end
	showWholeKart(kart)
	local seatPart = kart:FindFirstChildOfClass("Seat")
	local character = Karts.getRiderCharacter(uid)
	if seatPart and character and driverMount then
		driverMount.mount(seatPart, character)
	end
end

-- Full per-victim cleanup for the reset branch + PlayerRemoving. `kart` may be nil
-- (player already gone); the roster drops regardless so the loop stops re-stamping.
function AdminVehicleSabotage.clear(uid: number, kart: Model?, driverMount: any)
	if AdminVehicleSabotage.wheelless[uid] then
		AdminVehicleSabotage.addWheels(uid, kart)
	end
	if AdminVehicleSabotage.carless[uid] then
		AdminVehicleSabotage.restoreCar(uid, kart, driverMount)
	end
end

return AdminVehicleSabotage
