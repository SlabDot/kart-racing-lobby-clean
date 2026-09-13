--!strict
--@title: KartConfigs
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Single source of truth for per-kart gameplay tunables. Catalog loader: each child
	ModuleScript is a kart descriptor + stats table, indexed by Id. resolveForModel
	returns a frozen merge of PerKart + Tuning.World + Tuning.Net + the kart's
	visual-envelope half-extents/OBB center (from Model:GetBoundingBox). The overlap
	probe is built per-instance in KartService.spawnKart, not a Stats field.
	Speeds in studs/second, times in seconds, angles in radians.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tuning = require(script.Parent:WaitForChild("Tuning"))
local KartSkinConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("KartSkinConfig"))

-- Model name -> that skin's engine voice. A skinned kart is a CLONE of the skin's template, so the
-- spawned model's Name is the skin's Model name — that's the lookup key, no extra attribute needed.
-- Built once at load. (KartSkinConfig requires nothing, so this can't cycle back into here.)
local SKIN_SOUNDS_BY_MODEL: { [string]: { [string]: string } } = {}
-- Same lookup, for the rare skin that also DRIVES differently (KartSkinConfig.Play).
local SKIN_PLAY_BY_MODEL: { [string]: { [string]: any } } = {}
-- And for one whose measured bounding box misrepresents it (Skate: the rider is the
-- silhouette, not the deck), plus the two cosmetic dials that fall out of the same mismatch --
-- wheel spin rate and camera tilt. Geometry values only ever GROW the measured box.
local SKIN_GEOMETRY_BY_MODEL: { [string]: {
	camera: number?,
	hitbox: number?,
	spin: number?,
	lookDown: number?,
	distBonus: number?,
	heightBonus: number?,
	yTau: number?,
	landDip: number?,
	fpFov: number?,
} } = {}
for _, list in KartSkinConfig.Skins do
	for _, s in list do
		if s.Sounds then
			SKIN_SOUNDS_BY_MODEL[s.Model] = s.Sounds
		end
		if s.CameraHalfHeight or s.HitboxHeight or s.WheelSpinScale or s.CameraLookDown
			or s.CameraDistBonus or s.CameraHeightBonus or s.CameraYTauScale or s.CameraLandDipScale
			or s.FirstPersonFov
		then
			SKIN_GEOMETRY_BY_MODEL[s.Model] = {
				camera = s.CameraHalfHeight,
				hitbox = s.HitboxHeight,
				spin = s.WheelSpinScale,
				lookDown = s.CameraLookDown,
				distBonus = s.CameraDistBonus,
				heightBonus = s.CameraHeightBonus,
				yTau = s.CameraYTauScale,
				landDip = s.CameraLandDipScale,
				fpFov = s.FirstPersonFov,
			}
		end
		if s.Play then
			SKIN_PLAY_BY_MODEL[s.Model] = s.Play
		end
	end
end

-- Identity and the sound table are NOT overridable from a Play block: Id is what every ownership,
-- analytics and progression lookup keys on, and Sounds has its own per-role merge below that a
-- wholesale replace here would silently defeat.
local PLAY_LOCKED: { [string]: boolean } = {
	Id = true,
	Name = true,
	Description = true,
	Icon = true,
	Image = true,
	Rarity = true,
	Sounds = true,
}

-- Per-kart engine SFX. Values are SoundLibrary names (see AbilityAssetManager/
-- SoundManifest); each is optional and falls back to the shared engine default when
-- unset OR when its sound isn't authored yet, so a kart never goes silent by accident.
-- Set one to `false` to mean it genuinely has no such layer.
export type KartSounds = {
	-- `false` means the kart HAS no such layer and must stay silent, which is not the same as unset:
	-- unset falls back to the shared engine. The Skate has no engine to idle.
	EngineIdle: (string | false)?, -- low-RPM bed (default "Car Idle")
	EngineDrive: (string | false)?, -- high-RPM tone (default "Drive Forward")
	EngineReverse: (string | false)?, -- reverse gear (default "Reverse Engine")
	BoostPop: string?, -- exhaust crackle / backfire one-shot on boost (no shared default)
	-- Continuous loop played the whole time the kart is driven, at a fixed low volume
	-- (Kart2 hover hum, Kart3 optional siren). No shared default — silent when unset.
	AmbientLoop: string?,
}

export type PerKart = {
	Id: string,
	Name: string,
	Description: string,
	Icon: string, -- emoji glyph, NOT an asset — the fallback for wherever Image is absent
	Image: string?, -- "rbxassetid://..." tile art; preferred by the garage + selector UI
	Rarity: string?, -- display tier for shop/selector UI (defaults to "Common" if omitted)
	Sounds: KartSounds?, -- per-kart engine voice; nil = the shared default engine

	-- Server bots only: skip sampleSuspension's 5-cast obstacle ride-up grid (crates read as walls
	-- via the sweep instead). nil/true = full fidelity, the player default.
	SimRideUpObstacles: boolean?,
	-- Server bots only: pre-sweep wall eviction (8 rays) runs every 4th tick instead of every tick
	-- while there has been no recent wall contact. nil/false = full fidelity, the player default.
	SimLiteWalls: boolean?,
	BaseTopSpeed: number,
	BaseAccel: number,
	BrakeAccel: number,
	RollingFriction: number,
	ReverseTopSpeed: number,
	-- Turning around out of a reverse pivot: how hard the throttle drags the kart back through
	-- zero, and how long after the slide ends that still counts as the exit of the pivot.
	ReversePivotExitAccel: number,
	ReversePivotExitTime: number,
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
	DriftExitTau: number,
	DriftExitAlignBias: number,
	DriftExitAlignTime: number,
	DriftFlipSteerThreshold: number,
	DriftFlipHoldTime: number,
	DriftFlipEaseTime: number,
	-- Studs/sec added to the cap while the powerslide is active, so a drifted corner
	-- beats the same corner taken straight instead of only paying out on release.
	-- The per-tier term rewards holding the slide.
	DriftTopSpeedBonus: number,
	DriftTopSpeedBonusPerTier: number,
	-- Throttle accel scale while drifting; > 1 so the kart pulls to the raised cap
	-- inside the corner rather than after it.
	DriftAccelMult: number,

	-- Vertical velocity injected on the rising edge of input.drift when grounded +
	-- steered + moving.
	DriftHopSpeed: number,
	-- Steer-blend multipliers on the drift yawRate. Inward = steer aligned with
	-- driftDir (tightens), Neutral = no steer (natural arc), Outward = opposed
	-- (straightens).
	DriftSteerInwardMul: number,
	DriftSteerNeutralMul: number,
	DriftSteerOutwardMul: number,
	-- Charge rate (units/sec) when inward/neutral above DriftMinSpeed; outward earns
	-- DriftChargeOutwardScale * rate so straightening doesn't farm tiers.
	DriftChargeRate: number,
	DriftChargeOutwardScale: number,
	-- Thresholds for tiers 1/2/3; crossing latches the tier, releasing fires its boost.
	DriftTier1Charge: number,
	DriftTier2Charge: number,
	DriftTier3Charge: number,
	DriftTier4Charge: number,
	-- Release boost magnitudes (studs/sec added to BaseTopSpeed via the boost
	-- max-rule) and durations (seconds) per tier.
	DriftReleaseBoost1Magnitude: number,
	DriftReleaseBoost1Duration: number,
	DriftReleaseBoost2Magnitude: number,
	DriftReleaseBoost2Duration: number,
	DriftReleaseBoost3Magnitude: number,
	DriftReleaseBoost3Duration: number,
	DriftReleaseBoost4Magnitude: number,
	DriftReleaseBoost4Duration: number,
	-- Seconds the release boost takes to reach full magnitude. 0 = instant.
	DriftReleaseBoostAttack: number,
	-- Share of the boost throttle curve a cap-only release borrows (0..1), gas held only.
	DriftReleaseAccelBlend: number,
	-- Chain: seconds a release stays chainable, the magnitude each extra link adds, and the link cap.
	DriftChainWindow: number,
	DriftChainBonusPerLink: number,
	DriftChainMaxLinks: number,
	-- Seconds of unbroken drift-release boost a kart may hold; a release may not extend the timer past
	-- it. Magnitude is unaffected, so a chain still climbs -- it just cannot become permanent.
	DriftBoostMaxHold: number,
	-- Lowest tier a release must reach to count as a chain link.
	DriftChainMinTier: number,
	-- Throttle curve used INSTEAD of ACCEL_LAUNCH_MULT/ACCEL_TOP_MULT while a boost is live, so a
	-- boost accelerates as well as raising the cap. A drift release (state.boostCapOnly) takes only
	-- DriftReleaseAccelBlend of it; nitro, panels and the rev launch take all of it.
	BoostAccelLaunchMult: number,
	BoostAccelTopMult: number,
	-- Per-player override of the normal throttle curve (MobileAssist, touch); nil = the shared constants.
	AccelLaunchMult: number?,
	AccelTopMult: number?,

	CoinTopSpeedBonusPerCoin: number,
	MaxCoins: number,

	-- Ride height is auto-derived from the model geometry (see Extents.RestingYOffset).
	-- Set this only to force a specific value (e.g. a model whose lowest part isn't the
	-- wheels); nil = use the geometric value.
	RestingYOffsetOverride: number?,

	-- Geometry/camera overrides for a kart whose measured bounding box misrepresents it (Skate: the
	-- rider is the silhouette, not the deck). Same four-plus-three dials a SKIN can set; a skin's
	-- value wins over the kart's, and both win over the measured default. Left nil by the whole
	-- normal roster, which measures fine.
	CameraHalfHeight: number?,
	HitboxHeight: number?,
	WheelSpinScale: number?,
	CameraLookDown: number?,
	CameraDistBonus: number?,
	CameraHeightBonus: number?,
	CameraYTauScale: number?,
	-- Cockpit lens FOV, PINNED to this value in first person. An enclosed kart (the Truck) frames
	-- the world through its own windscreen, and the speed/boost swing that sells pace from the
	-- chase rig only pumps the cabin in and out of frame. nil = the normal reactive stack.
	FirstPersonFov: number?,

	AirYawRateMultiplier: number,
	RampLaunchVelocityScale: number,
	Mass: number,
	-- 0..1 resistance to HOSTILE ability effects: hit durations and slow factors are scaled by
	-- (1 - Toughness) at Runtime.applyEffect. 0 (the fleet default) is "no resistance"; this is not
	-- immunity, which is a separate all-or-nothing flag (Effects.grantImmunity).
	Toughness: number,

	-- After holding >= SustainBoostSpeedThreshold * naturalTopSpeed for
	-- SustainBoostHoldTime (throttling, not braking/drifting/bounce-stunned),
	-- sustainBonus ramps up toward SustainBoostMagnitude and adds to BaseTopSpeed.
	-- The gate's reference top speed excludes sustain + panel boost, so a panel
	-- doesn't reset progress. Breaking the gate ramps back down at
	-- SustainBoostRampDownRate (set > ramp-up). Skipped in air so hops freeze, not
	-- reset, progress.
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
	-- Half-height the CAMERA frames against, so a model whose rider is most of its silhouette
	-- isn't shot from deck level. Defaults to KartHalfHeight; a model may raise it with a
	-- "CameraHalfHeight" attribute. Framing only — nothing physical reads it.
	CameraHalfHeight: number,
	-- Forced height for the wall probe, which is what caps Wallcast's step-climb band. nil = measure
	-- it from the model. Grows upward from the body bottom, so ride height is unaffected.
	ProbeHeight: number?,
	-- Cosmetic multiplier on the wheel roll rate; 1 = the honest speed/radius.
	WheelSpinScale: number,
	-- Extra studs the camera aim point drops, tilting the view down onto the driver. 0 = level.
	CameraLookDown: number,
	-- Additive camera rig offsets (studs) and a multiplier on its vertical follow tau. 0/0/1 = the
	-- shared tuning; a skin whose ride doesn't match a kart's dials them.
	CameraDistBonus: number,
	CameraHeightBonus: number,
	CameraYTauScale: number,
	CameraLandDipScale: number,
	-- Pinned cockpit FOV, or nil for the reactive stack. See PerKart.FirstPersonFov.
	FirstPersonFov: number?,
	KartCenter: Vector3,
	-- Body-center height above the ground, derived so the model's lowest point (wheels)
	-- rests on the road. Scaled by sizeScale at runtime (GiantMode/MiniMode).
	RestingYOffset: number,
	-- Half-height of the BODY part alone (not the whole-model bounding box, which
	-- a tall antenna / flag / spoiler inflates). Used to place the wall probe's
	-- low band on the actual chassis instead of dropping it to curb height.
	ChassisHalfHeight: number,
	-- Gap between the Body's underside and the ground at rest, i.e. how far the chassis
	-- may sink before it visibly clips. Varies 0.2-1.5 across the fleet (Kart4 is the
	-- tightest), so the suspension's descent rails read this instead of assuming every
	-- kart has room for the full Sag.
	BodyClearance: number,
}

export type Stats = PerKart & Tuning.World & Tuning.Net & Extents

export type Descriptor = {
	Id: string,
	Name: string,
	Description: string,
	Icon: string,
	Image: string?,
	Rarity: string,
	-- Headline stats surfaced by the selector UI (the Info rows). Pulled straight
	-- from PerKart so the UI needs no spawned model to render a card.
	-- Server bots only: skip sampleSuspension's 5-cast obstacle ride-up grid (crates read as walls
	-- via the sweep instead). nil/true = full fidelity, the player default.
	SimRideUpObstacles: boolean?,
	-- Server bots only: pre-sweep wall eviction (8 rays) runs every 4th tick instead of every tick
	-- while there has been no recent wall contact. nil/false = full fidelity, the player default.
	SimLiteWalls: boolean?,
	BaseTopSpeed: number,
	BaseAccel: number,
	BrakeAccel: number,
	Mass: number,
}

local KartConfigs = {}
local Catalog: { [string]: PerKart } = {}
local OrderList: { string } = {}

-- A stat PRESET, not a kart. `Default` is the row every real config clones for its tuning. It has no
-- model in KartTemplates.Base, so anywhere it was OFFERED — the admin kart list, the grant catalogue,
-- the rotating shop shelf, asset preload — was offering a kart that can only fail to spawn. It stays
-- in the Catalog, because `exists()` and Spawn's DEFAULT_KART_ID resolve through it; it is simply not
-- part of the roster.
-- Named here rather than flagged in the config files: every kart is a `table.clone` of Default, so a
-- field on Default would be inherited by the whole roster and hide all of it.
local PRESET_IDS: { [string]: boolean } = { Default = true }

-- Every stat measured in studs/s or studs/s². Vertical ones (DriftHopSpeed, gravity), the yaw rates and BaseAccel
-- stay out: the kart covers less GROUND, it does not turn, launch or jump in slow motion.
local TRAVEL_SCALED = table.freeze({
	"BaseTopSpeed", "BrakeAccel", "RollingFriction", "ReverseTopSpeed", "OverspeedDecay",
	"DriftMinSpeed", "DriftTopSpeedBonus", "DriftTopSpeedBonusPerTier",
	"DriftReleaseBoost1Magnitude", "DriftReleaseBoost2Magnitude",
	"DriftReleaseBoost3Magnitude", "DriftReleaseBoost4Magnitude",
	"SustainBoostMagnitude", "SustainBoostRampUpRate", "SustainBoostRampDownRate",
	"YawRateRampSpeed",
})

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
	if not PRESET_IDS[result.Id] then
		table.insert(OrderList, result.Id)
	end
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
		Image = p.Image,
		Rarity = p.Rarity or "Common",
		BaseTopSpeed = p.BaseTopSpeed,
		BaseAccel = p.BaseAccel,
		BrakeAccel = p.BrakeAccel,
		Mass = p.Mass,
	}
end

function KartConfigs.exists(kartId: string): boolean
	return Catalog[kartId] ~= nil
end

-- The ROSTER: every kart that can actually be spawned, equipped, sold or granted. Excludes the stat
-- presets (see PRESET_IDS) — use `exists()` if you only need to resolve an id.
function KartConfigs.allKartIds(): { string }
	return table.clone(OrderList)
end

function KartConfigs.massOf(kartId: string): number
	local p = Catalog[kartId]
	return if p then p.Mass else 1.0
end

-- Contact mass multiplier for a runtime size scale (GiantMode / MiniMode / admin resize):
-- a grown kart shoves a normal one aside, a shrunk one gets punted. Squared rather than the
-- physical cube so a 1.8x giant is ~3x heavier instead of ~6x (an immovable wall); clamped so
-- an admin typing 6 can't produce a kart nothing can separate from.
local MASS_SIZE_EXPONENT = 2
local MASS_SCALE_MIN, MASS_SCALE_MAX = 0.25, 5

function KartConfigs.massScaleFor(sizeScale: number?): number
	if typeof(sizeScale) ~= "number" or sizeScale <= 0 then return 1 end
	return math.clamp(sizeScale ^ MASS_SIZE_EXPONENT, MASS_SCALE_MIN, MASS_SCALE_MAX)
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
	-- Resolution order per dial: the SKIN's value, else the KART's own, else the measured default.
	-- The kart tier exists because Tank/Skate are karts in their own right rather than skins, and
	-- the board still needs the camera framed on its rider instead of on the deck.
	local geom = SKIN_GEOMETRY_BY_MODEL[model.Name]
	local pk: any = perKart
	local function dial(fromSkin: any, fromKart: any, fallback: any): any
		if fromSkin ~= nil then return fromSkin end
		if fromKart ~= nil then return fromKart end
		return fallback
	end
	out.CameraHalfHeight = math.max(dial(geom and geom.camera, pk.CameraHalfHeight, 0), out.KartHalfHeight)
	out.ProbeHeight = dial(geom and geom.hitbox, pk.HitboxHeight, nil)
	out.WheelSpinScale = dial(geom and geom.spin, pk.WheelSpinScale, 1)
	out.CameraLookDown = dial(geom and geom.lookDown, pk.CameraLookDown, 0)
	out.CameraDistBonus = dial(geom and geom.distBonus, pk.CameraDistBonus, 0)
	out.CameraHeightBonus = dial(geom and geom.heightBonus, pk.CameraHeightBonus, 0)
	out.CameraYTauScale = dial(geom and geom.yTau, pk.CameraYTauScale, 1)
	out.CameraLandDipScale = dial(geom and geom.landDip, pk.CameraLandDipScale, 1)
	out.FirstPersonFov = dial(geom and geom.fpFov, pk.FirstPersonFov, nil)
	out.KartCenter = centerLocal
	-- From the Body part alone, so a tall decoration doesn't inflate it.
	out.ChassisHalfHeight = primary.Size.Y / 2
	-- Ride height: lift the Body center so the model's lowest point (wheels) sits on the
	-- ground. Auto so each kart sits right regardless of size; a config may pin
	-- RestingYOffsetOverride to force a value (model whose lowest part isn't the wheels).
	local modelBottomY = bbCFrame.Position.Y - bbSize.Y / 2
	local autoRestingYOffset = primary.CFrame.Position.Y - modelBottomY
	out.RestingYOffset = perKart.RestingYOffsetOverride or autoRestingYOffset
	out.BodyClearance = math.max(0, (primary.CFrame.Position.Y - primary.Size.Y / 2) - modelBottomY)

	-- A model SKIN may carry its own engine voice. The spawned model is a clone of the skin's
	-- template, so its Name IS the skin's Model name — no extra attribute needed. Merged per-ROLE so
	-- a skin can replace just the idle and keep the kart's other sounds. Done here rather than in
	-- EngineAudio so BoostAudio (BoostPop) picks it up from the same place.
	local skinSounds = SKIN_SOUNDS_BY_MODEL[model.Name]
	if skinSounds then
		local merged: { [string]: any } = {}
		if typeof(out.Sounds) == "table" then
			for k, v in out.Sounds :: any do merged[k] = v end
		end
		for role, soundName in skinSounds do merged[role] = soundName end
		out.Sounds = merged
	end

	-- A skin may also re-tune the driving (Tank). Applied LAST so it wins over the base kart
	-- and over the geometry-derived values above, and keyed on the model name for the same reason
	-- the sounds are: a skinned kart is a clone of the skin's template.
	local skinPlay = SKIN_PLAY_BY_MODEL[model.Name]
	if skinPlay then
		for key, value in skinPlay do
			if PLAY_LOCKED[key] then
				warn(string.format("[KartConfigs] %s Play cannot override %q; ignored", model.Name, key))
			else
				(out :: any)[key] = value
			end
		end
	end
	-- Applied LAST, after the skin's Play block, so every route into these numbers is scaled once.
	-- Everything downstream (sim, camera, HUD, bots, anticheat) resolves through here, so none of
	-- them can disagree about how fast the kart is meant to be going.
	local travel = Tuning.travelScale()
	if travel ~= 1 then
		for _, key in TRAVEL_SCALED do
			local v = (out :: any)[key]
			if type(v) == "number" then
				(out :: any)[key] = v * travel
			end
		end
		-- The wheels must keep spinning at the speed the player is SHOWN, not the one they travel at.
		out.WheelSpinScale = (out.WheelSpinScale or 1) / travel
	end
	local top = Tuning.topSpeedScale()
	if top ~= 1 then
		out.BaseTopSpeed = out.BaseTopSpeed * top
	end
	return table.freeze(out) :: any
end

return KartConfigs
