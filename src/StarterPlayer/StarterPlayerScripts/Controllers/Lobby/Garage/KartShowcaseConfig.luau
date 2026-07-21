--!nonstrict
--@title: KartShowcaseConfig
--[[@description:
	Tuning constants + shape maps for the kart garage (KartShowcaseController). Split out so the
	controller stays under Luau's 200-local-per-function cap and the numbers live in one place.
]]

local Config = {}

-- Ability targeting shapes → colour + label (mirrors AbilityLoadoutPanel).
Config.SHAPE_COLOR = {
	self = Color3.fromRGB(100, 200, 130),
	trap = Color3.fromRGB(230, 170, 70),
	aoe = Color3.fromRGB(220, 110, 110),
	nearest = Color3.fromRGB(150, 130, 240),
}
Config.SHAPE_LABEL = { self = "SELF", trap = "TRAP", aoe = "AREA", nearest = "TARGET" }

Config.CAM_TWEEN = TweenInfo.new(0.75, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
Config.UI_TWEEN = TweenInfo.new(0.32, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
Config.SPIN_SPEED = 0.5

-- Per-podium hero shot: camera on the ring's INNER side, offset sideways for a 3/4 angle. Smaller
-- BACK = closer; SIDE swings the angle; the centre (legendary) piece pulls back a touch further.
Config.CAM_BACK = 25
Config.CAM_SIDE = 11
Config.CAM_UP = 6
Config.CAM_BACK_CENTER = 32
-- Two garage STAGES reframe the same pad: the BROWSE stage pulls further out so the whole kart +
-- podium read; the CUSTOMISE stage (after you pick a kart) moves in to focus on it.
Config.OVERVIEW_ADD = 8 -- studs further back while browsing
-- The abilities/skins rails live on the CUSTOMISE stage, and they show more than the kart: an
-- ability's worn prop sits above or ahead of it (see AbilityPreviews' showpiece) and a preview hop
-- can carry it 20+ studs up. At -3 the lens was tight enough on the bodywork that all of that fell
-- outside the frame. Still comfortably nearer than OVERVIEW_ADD, so the two stages stay distinct —
-- keep it that way, or picking a kart stops reading as "move in on it".
Config.CUSTOMISE_ADD = 3

-- The roster spans ~12-22 studs of footprint, so a fixed distance jams the lens into a big kart and
-- strands a small one; the hero shot scales by the DISPLAYED kart's footprint. REFERENCE is the
-- footprint the numbers above were tuned against; the clamp stops a tiny kart pushing the camera
-- inside the podium or a huge one flying to the back wall. STRENGTH damps toward 1.0 (no change) —
-- full proportionality turns the 1.85x size spread into a 1.85x distance spread and the small karts
-- read as if the camera lunged at them.
Config.CAM_FIT_REFERENCE = 17
Config.CAM_FIT_STRENGTH = 0.5
Config.CAM_FIT_MIN = 0.78
Config.CAM_FIT_MAX = 1.45

-- Reveal: on open each podium's Upper Part (+ its kart) starts RISE_DROP studs down and rises to
-- rest over RISE_TIME with a small overshoot + settling spin, staggered around the ring for a cascade.
Config.RISE_DROP = -12
Config.RISE_TIME = 0.55
Config.SWITCH_RISE_TIME = 1.5 -- pop when switching karts (the open cascade keeps RISE_TIME)
Config.RISE_STAGGER = 0.05 -- per-podium delay (ring order) for the cascade; 0 = all together
Config.REVEAL_SPIN = 40 -- degrees the platform+kart spin as they settle

-- Drag-to-rotate: studs of cursor travel -> one full turn.
Config.DRAG_TURN_PER_PX = math.rad(0.6)
-- Garage podium-ring centre — used to stream the garage in (far from spawn) and as the orbit centre.
Config.ROOM_FOCUS = Vector3.new(731.5, 200, 2401)
Config.CINEMATIC_FOV = 44 -- tight-ish lens; neighbours are hidden so the focused kart dominates
Config.DOLLY_BACK = CFrame.new(0, 2.5, 13) -- entry pose offset (camera space): up + behind the hero
Config.DRIFT_POS = 0.7 -- studs of idle sway
Config.DRIFT_ROT = math.rad(0.8) -- idle look sway

-- Locked karts render as a flat dark silhouette.
Config.SHADOW_TINT = Color3.fromRGB(18, 19, 26)

return Config
