--!strict
--@title: DriverActionConfig
--[[@description:
	Per-kart driver ARM-overlay animations for abilities (e.g. SlimeThrow). These play on
	the driver R15 character ON TOP of the base steering/driving pose (DriverAnimator), at a
	high AnimationPriority so they override only the joints the clip keys (the arms) and the
	lower body keeps steering. Own-kart only; replicates to peers via the network-owned char.

	A driver's grip differs by vehicle (handlebars vs wheel vs high truck wheel), so each
	action has one clip PER grip style. GripStyleByKart maps a kartId to its style; kartIds
	not listed use DefaultGripStyle. Add a kart by dropping it in the map; add an action by
	adding an Actions entry with a clip id for each style.
]]

-- "None" is a real style, not an absence: a kart whose driver has no authored arm clip for an action.
-- It resolves to no clip, which makes animIdFor return nil (so no overlay loads) and windupFor return
-- 0 (so the ability throws on the spot instead of holding a pose nobody can see).
export type GripStyle = "ATV" | "SteeringWheel" | "Truck" | "None"

local DriverActionConfig = {}

DriverActionConfig.DefaultGripStyle = "SteeringWheel" :: GripStyle

-- Only the exceptions need listing; everything else falls back to DefaultGripStyle.
DriverActionConfig.GripStyleByKart = {
	Kart1 = "ATV", -- off-road ATV / handlebars
	Kart4 = "Truck", -- V8 truck
	-- None of these has a throw clip: the skater has no wheel or bars to hold, the tank driver is
	-- inside the hull and the trolley is pushed two-handed off its bar. Playing one of the three
	-- authored grips on them mimed a throw against nothing, so they get no overlay and no windup —
	-- the prop leaves on the cast.
	Skate = "None",
	Tank = "None",
	ShoppingKart = "None",
} :: { [string]: GripStyle }

-- action (MOTION) name -> { gripStyle -> AnimationId }. Named for the motion, not an ability, so
-- several abilities can share a clip. The arm clip should key ONLY the upper body / arms so the
-- base steering pose shows through on the lower body.
DriverActionConfig.Actions = {
	-- One-arm overhand lob of a held prop (SlimeThrow, TNTDrop).
	OverhandThrow = {
		ATV = "rbxassetid://120896284610852",
		SteeringWheel = "rbxassetid://123309063736848",
		Truck = "rbxassetid://95027755697622",
	},
} :: { [string]: { [string]: string } }

export type HoldWindow = {
	hold: number,
	throwAt: number,
	release: number,
	throwAtByStyle: { [string]: number }?,
}

-- The hold beat (s into the clip): the "prop in hand, arm up" pose.
--   hold     — the frame the playhead FREEZES on for the whole windup. Nothing loops: a loop's
--              rewind is a hard cut with no blend, so the arm twitched once per cycle no matter how
--              tight the window was. A frozen playhead cannot twitch at all.
--   throwAt  — where release() jumps to: the frame the throw swing actually starts. Separate from
--              `hold` because they are different things — the hold pose sits early and the swing
--              starts late, and folding them into one field launched the prop mid-raise.
--   release  — how long the swing runs past `throwAt` before the hand lets go; the prop launches then.
--
-- WHY throwAt IS PER STYLE and release IS NOT. The three OverhandThrow clips are different lengths
-- (ATV 3.50s, SteeringWheel 3.98s, Truck 3.98s) and their hands open at different times, so one
-- shared throwAt desynced two of the three — on SteeringWheel, which is most of the roster, the prop
-- left ~0.55s BEFORE the arm swung. `release` stays shared on purpose: it is the only part of the
-- chain the ABILITY reads (LAUNCH_DELAY = windup + release, computed at module load and used as a
-- static Runtime `step.delay`, which must be a number). Per-style throwAt is resolved client-side
-- where the kart is known, so both ends stay in sync with no dynamic step delays.
--
-- Measured off the clips, not guessed: throwAt = (frame the hand opens) - release, where the hand
-- opening is each clip's max forward arm extension.
--   hand opens: ATV 2.57 · SteeringWheel 2.93 · Truck 2.72
-- Truck's was originally read off the RIGHT arm, which that clip barely moves — it throws left, and
-- the left arm's swing peaks at 2.72s. Anything measured off the wrong limb is meaningless.
DriverActionConfig.HoldWindow = {
	OverhandThrow = {
		hold = 1.55,
		throwAt = 2.73, -- SteeringWheel, the default style
		release = 0.20,
		throwAtByStyle = { ATV = 2.37, SteeringWheel = 2.73, Truck = 2.52 },
	},
} :: { [string]: HoldWindow }

-- Arm-only HOLD clips: action -> gripStyle -> AnimationId. A second animation, played INSTEAD of the
-- full action clip for the whole windup, keying ONLY the throwing arm (upper arm / lower arm / hand)
-- so the torso, head and off arm keep steering underneath. Release swaps it out for the full clip at
-- `throwAt`, so the swing still plays complete.
--
-- Layering alone cannot do this. Priority is per JOINT, not per limb: a track only overrides the
-- joints its clip has keyframes for, and everything else falls through to the layer below. The full
-- OverhandThrow clip keys the whole upper body, so freezing it freezes the driver's steering too —
-- the mask has to live in the clip.
--
-- Authored by taking the full clip's pose at `hold` and deleting every track but the throwing arm's
-- (ThrowHandByStyle says which arm), so the two poses match exactly and release has nothing to jump.
--
-- EMPTY = not authored yet, and that is a supported state: with no hold clip the full clip freezes on
-- `hold` instead. Correct arm pose, but the upper body freezes with it.
DriverActionConfig.HoldClips = {
	OverhandThrow = {},
} :: { [string]: { [string]: string } }

-- Live tuning while the game runs: set these on Workspace and the next throw uses them, so the
-- timing can be dialled in against the real clip instead of by config edit + restart. Absent
-- attribute = the measured value above. `release` is deliberately NOT tunable here — the ability
-- baked it into LAUNCH_DELAY at load, and a live change would desync the projectile from the prop.
--   Throw_Hold  (number, the frozen hold frame)
--   Throw_ThrowAt_ATV, Throw_ThrowAt_SteeringWheel, Throw_ThrowAt_Truck  (numbers)
local function tuned(name: string): number?
	local v = workspace:GetAttribute(name)
	return if type(v) == "number" then v else nil
end

-- `gripStyle` nil resolves the default style's throwAt, which is what a caller with no kart in hand
-- (a garage rig on an unknown chassis) should get.
function DriverActionConfig.holdWindowFor(action: string, gripStyle: GripStyle?): HoldWindow?
	local w = DriverActionConfig.HoldWindow[action]
	if not w then
		return nil
	end
	local style = gripStyle or DriverActionConfig.DefaultGripStyle
	local byStyle = w.throwAtByStyle
	return {
		hold = tuned("Throw_Hold") or w.hold,
		throwAt = tuned("Throw_ThrowAt_" .. style) or (byStyle and byStyle[style]) or w.throwAt,
		release = w.release,
	}
end

-- The arm-only hold clip for a kart's grip style, or nil when unauthored (freeze the full clip).
function DriverActionConfig.holdClipIdFor(kartId: string, action: string): string?
	local byStyle = DriverActionConfig.HoldClips[action]
	return byStyle and byStyle[DriverActionConfig.gripStyleFor(kartId)]
end

function DriverActionConfig.releaseFor(action: string): number
	local w = DriverActionConfig.HoldWindow[action]
	return if w then w.release else 0
end

-- How long the raise itself takes, i.e. the shortest windup that still plays the whole arm-up before
-- release jumps to the swing. Anything less cuts into the raise; anything more is a frozen pose.
function DriverActionConfig.holdFrameFor(action: string): number
	local w = DriverActionConfig.HoldWindow[action]
	return if w then (tuned("Throw_Hold") or w.hold) else 0
end

-- WHICH ARM each clip swings, measured off the keyframes (range + peak angular velocity of the
-- upper arm): the Truck clip throws LEFT-handed, the other two right. Not a per-context choice — the
-- arm belongs to the clip, so the prop has to follow it or the driver mimes a throw with one arm
-- while the bomb sits in the other. Keyed by grip style because that IS the clip.
--   ATV            R 165deg / 1995 deg/s   ·   L   0deg /    0 deg/s
--   SteeringWheel  R 114deg / 1601 deg/s   ·   L  54deg /  757 deg/s
--   Truck          R  52deg /  450 deg/s   ·   L  97deg / 2109 deg/s   <- left
DriverActionConfig.ThrowHandByStyle = {
	ATV = "Right",
	SteeringWheel = "Right",
	Truck = "Left",
} :: { [string]: string }

-- `kartId` may be a SKIN's model name ("Kart1_HoverKart"): DriverAnimator passes the spawned model's
-- id and PreviewKit passes kart.Name. Those aren't keyed by model name, so without this lookup they
-- silently fall through to the defaults — the hover ATV was throwing with the wheel clip and the
-- ApexGT with a wheel it doesn't even have. Lazy require: only skins need it, and this keeps the
-- module dependency-free for anything that just wants a clip id.
local function baseKartOf(kartId: string): string?
	local ok, KartSkinConfig = pcall(function()
		return require(script.Parent:FindFirstChild("KartSkinConfig"))
	end)
	if not (ok and KartSkinConfig) then
		return nil
	end
	local _, baseKartId = KartSkinConfig.findSkin(kartId)
	return baseKartId
end

function DriverActionConfig.gripStyleFor(kartId: string): GripStyle
	local direct = DriverActionConfig.GripStyleByKart[kartId]
	if direct then
		return direct
	end
	local base = baseKartOf(kartId)
	return (base and DriverActionConfig.GripStyleByKart[base]) or DriverActionConfig.DefaultGripStyle
end

-- There is deliberately NO throw-only seat offset. A throw seats the driver on `SeatAnchor`, the same
-- point as every other pose. A second anchor existed for it once, because each clip's own baked root
-- pose used to reach the screen (the pin looked for a Motor6D "Root" and current avatars are
-- constraint-driven), so idle and throw genuinely disagreed and Kart5 needed a ~1.3 stud counter. With
-- the pin fixed (DriverAnimator.findRootJoint) both are forced to Kart_DriverSeatFix and cannot
-- disagree, so the counter only lifted the driver out of the seat. If a throw ever looks wrong again,
-- fix the clip or the pin -- do not reintroduce a per-pose seat point.

-- "Left" / "Right" — the hand that holds the prop, because it is the hand that throws it.
function DriverActionConfig.throwHandFor(kartId: string): string
	return DriverActionConfig.ThrowHandByStyle[DriverActionConfig.gripStyleFor(kartId)] or "Right"
end

-- The clip id for an action on a kart's grip style, or nil if unauthored for that style.
function DriverActionConfig.animIdFor(kartId: string, action: string): string?
	local byStyle = DriverActionConfig.Actions[action]
	return byStyle and byStyle[DriverActionConfig.gripStyleFor(kartId)]
end

function DriverActionConfig.hasClip(kartId: string, action: string): boolean
	return DriverActionConfig.animIdFor(kartId, action) ~= nil
end

-- The windup an ability should actually wait out on this kart. The windup exists ONLY to cover the
-- arm swing, so with no clip to cover it is dead time: the driver sits holding a prop, nothing moves,
-- and it launches itself. Zero there and the throw reads as a single beat.
function DriverActionConfig.windupFor(kartId: string?, action: string, base: number): number
	if kartId and #kartId > 0 and not DriverActionConfig.hasClip(kartId, action) then
		return 0
	end
	return base
end

return DriverActionConfig
