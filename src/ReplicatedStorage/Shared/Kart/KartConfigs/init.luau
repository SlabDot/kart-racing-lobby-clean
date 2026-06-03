--!strict
--@title: KartConfigs
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Single source of truth for per-kart gameplay tunables. PerKart holds
	only the gameplay-relevant fields. Tuning.World and Tuning.Net hold
	the world physics and netcode constants that must be identical across
	every kart.

	Catalog loader: each child ModuleScript under this folder is a single
	kart descriptor + stats table; they're discovered at load time and
	indexed by Id. Mirrors the Shared/Abilities/init.luau discovery
	pattern. To add a new kart drop a ModuleScript next to this init.luau
	with at minimum {Id, Name, Description, Icon, <PerKart stats>} — no
	registry edits required.

	resolveForModel(kartId, model) returns a frozen merged table of
	PerKart with the World and Net fields folded in PLUS the kart's
	visual-envelope half-extents and OBB center, resolved at spawn-time
	from Model:GetBoundingBox. Errors loudly when kartId is unknown or
	the model has no PrimaryPart.

	Half-extents and KartCenter describe the kart's full visual OBB:
	KartHalfLength / KartHalfHeight / KartHalfWidth are the OBB
	half-sizes; KartCenter is the offset from rootPart origin to OBB
	center, in rootPart-local space. Sweep boxes, stuck-check probes,
	and kart-kart contact projection all key off these values to test
	against the kart's actual visual envelope.

	The overlap _probe_ has its own shape (an upper band above the
	Body part) and is computed directly in KartService.spawnKart
	from the kart model's bounding box and the Body's Y size. It is
	intentionally NOT a Stats field, so per-kart probe geometry stays
	a property of the spawned instance, not the config.

	Speeds in studs/second, times in seconds, angles in radians.
]]

local Tuning = require(script.Parent:WaitForChild("Tuning"))

export type PerKart = {
	Id: string,
	Name: string,
	Description: string,
	Icon: string,

	BaseTopSpeed: number,
	BaseAccel: number,
	BrakeAccel: number,
	RollingFriction: number,
	ReverseTopSpeed: number,
	ReverseAccel: number,
	OverspeedDecay: number,

	LowSpeedYawRate: number,
	HighSpeedYawRate: number,
	YawRateRampSpeed: number,
	SteerCurveExp: number,

	DriftMinSpeed: number,
	DriftYawMultiplier: number,
	DriftMaxSlipAngle: number,
	DriftReleaseTau: number,

	-- Mario-Kart drift mechanics.
	-- Vertical velocity injected on rising edge of input.drift when
	-- grounded + steered + moving. > GroundContactEpsilon so the kart
	-- visibly leaves the ground.
	DriftHopSpeed: number,
	-- Steer-blend multipliers applied to the drift yawRate magnitude.
	-- Inward = steer aligned with driftDir (tightens the arc), Neutral
	-- = no steer input (natural drift arc, kart still turns), Outward
	-- = steer opposed to driftDir (straightens / cancels arc).
	DriftSteerInwardMul: number,
	DriftSteerNeutralMul: number,
	DriftSteerOutwardMul: number,
	-- Charge accumulation rate (units/sec) when steered inward and
	-- moving above DriftMinSpeed. Neutral steer earns the same rate;
	-- outward steer earns DriftChargeOutwardScale * rate (lower, since
	-- straightening the kart shouldn't farm tiers).
	DriftChargeRate: number,
	DriftChargeOutwardScale: number,
	-- Charge thresholds for tiers 1/2/3. Crossing them latches the
	-- tier; releasing drift fires the corresponding boost.
	DriftTier1Charge: number,
	DriftTier2Charge: number,
	DriftTier3Charge: number,
	-- Release boost magnitudes (studs/sec added to BaseTopSpeed via
	-- the existing boost max-rule) and durations (seconds) per tier.
	-- Index 1/2/3 = tier 1/2/3.
	DriftReleaseBoost1Magnitude: number,
	DriftReleaseBoost1Duration: number,
	DriftReleaseBoost2Magnitude: number,
	DriftReleaseBoost2Duration: number,
	DriftReleaseBoost3Magnitude: number,
	DriftReleaseBoost3Duration: number,

	CoinTopSpeedBonusPerCoin: number,
	MaxCoins: number,

	RestingYOffset: number,

	AirYawRateMultiplier: number,
	RampLaunchVelocityScale: number,
	Mass: number,

	-- Sustain-boost: once the kart has been at or above
	-- SustainBoostSpeedThreshold * naturalTopSpeed for SustainBoostHoldTime
	-- seconds while throttling, not braking, not drifting, and not
	-- bounce-stunned, sustainBonus ramps up at SustainBoostRampUpRate
	-- toward SustainBoostMagnitude and is added to BaseTopSpeed like
	-- a panel boost. The reference top speed used for the gate excludes
	-- sustain and panel boost bonuses, so panel activation does not reset
	-- sustain progress. When the gate breaks (let off throttle, brake,
	-- drift, drop below threshold, bounce-stun) the timer resets and
	-- sustainBonus ramps back down at SustainBoostRampDownRate (which
	-- should be set larger than the ramp-up so falloff is faster than
	-- buildup). In air the block is skipped so brief hops freeze progress
	-- rather than reset it.
	SustainBoostEnabled: boolean,
	SustainBoostHoldTime: number,
	SustainBoostMagnitude: number,
	SustainBoostSpeedThreshold: number,
	SustainBoostRampUpRate: number,
	SustainBoostRampDownRate: number,
}

export type Extents = {
	KartHalfLength: number,
	KartHalfHeight: number,
	KartHalfWidth: number,
	KartCenter: Vector3,
}

export type Stats = PerKart & Tuning.World & Tuning.Net & Extents

export type Descriptor = {
	Id: string,
	Name: string,
	Description: string,
	Icon: string,
}

local KartConfigs = {}
local Catalog: { [string]: PerKart } = {}
local OrderList: { string } = {}

local function tryLoad(child: ModuleScript)
	local ok, result = pcall(require, child)
	if not ok then
		warn(string.format("[KartConfigs] failed to load %q: %s", child.Name, tostring(result)))
		return
	end
	if type(result) ~= "table" then
		warn(string.format("[KartConfigs] %q did not return a table", child.Name))
		return
	end
	if type(result.Id) ~= "string" or #result.Id == 0 then
		warn(string.format("[KartConfigs] %q missing Id field", child.Name))
		return
	end
	if type(result.Name) ~= "string" then
		warn(string.format("[KartConfigs] %q missing Name field", child.Name))
		return
	end
	if Catalog[result.Id] then
		warn(string.format("[KartConfigs] duplicate Id %q (from %q)", result.Id, child.Name))
		return
	end
	Catalog[result.Id] = result :: any
	table.insert(OrderList, result.Id)
end

for _, child in script:GetChildren() do
	if child:IsA("ModuleScript") then
		tryLoad(child)
	end
end
table.sort(OrderList)

local function descriptorFrom(p: PerKart): Descriptor
	return {
		Id = p.Id,
		Name = p.Name,
		Description = p.Description,
		Icon = p.Icon,
	}
end

function KartConfigs.exists(kartId: string): boolean
	return Catalog[kartId] ~= nil
end

function KartConfigs.allKartIds(): { string }
	return table.clone(OrderList)
end

function KartConfigs.massOf(kartId: string): number
	local p = Catalog[kartId]
	return if p then p.Mass else 1.0
end

function KartConfigs.descriptorOf(kartId: string): Descriptor?
	local p = Catalog[kartId]
	return if p then descriptorFrom(p) else nil
end

function KartConfigs.allDescriptors(): { Descriptor }
	local out: { Descriptor } = {}
	for _, id in OrderList do
		local p = Catalog[id]
		if p then
			table.insert(out, descriptorFrom(p))
		end
	end
	return out
end

function KartConfigs.resolveForModel(kartId: string, model: Model): Stats
	local perKart = Catalog[kartId]
	if not perKart then
		error(string.format("[KartConfigs] unknown kartId %q", kartId), 2)
	end
	local primary = model.PrimaryPart or (model:FindFirstChild("Body") :: BasePart?)
	if not primary then
		error(string.format("[KartConfigs] kart model %q has no PrimaryPart or Body part", kartId), 2)
	end
	local bbCFrame, bbSize = model:GetBoundingBox()
	local centerLocal = primary.CFrame:ToObjectSpace(bbCFrame).Position
	local out: { [string]: any } = {}
	for k, v in perKart :: any do out[k] = v end
	for k, v in Tuning.World :: any do out[k] = v end
	for k, v in Tuning.Net :: any do out[k] = v end
	out.KartHalfLength = bbSize.X / 2
	out.KartHalfHeight = bbSize.Y / 2
	out.KartHalfWidth = bbSize.Z / 2
	out.KartCenter = centerLocal
	return table.freeze(out) :: any
end

return KartConfigs
