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
Config.SHAPE_LABEL = { self = "Self", trap = "Trap", aoe = "Area", nearest = "Target" }

-- Bottom-rail tile art + emphasis.
--
-- SIZE/POS are in the units the authored art uses: fractions of the tile's PLATE (Slot/BG), which is
-- only 0.2644 of the tile's height — hence the >1 Y values. Set from code rather than left in the
-- place file so the size is version-controlled and tunable without a Studio edit.
-- Measured at 1080p: tile 346x247px, plate 65px tall, and the icon uses ScaleType.Fit, so the art
-- renders at min(frameW, frameH) — frameH is the binding constraint and WIDTH changes do nothing.
-- The ceiling is the layout, not this number: the name plate's text occupies 0.679..0.813 of the tile,
-- so art much taller than this starts covering the kart's name. To go meaningfully bigger the RAIL
-- itself (BottomHolder, 0.24 of screen height) has to grow — everything then scales with it.
-- Icon SIZE/POS used to live here as scales of the bottom plate the icon hung inside. The art places
-- the icon itself now, and re-deriving those numbers would only re-break the moment the tile is
-- re-authored — so the geometry is the design's and only the motion below is ours.
Config.TileIcon = {
	-- Selection emphasis, as multipliers of the authored size. No breathing loop: the selected tile holds
	-- a STATIC scale and the motion lives in its halo sweep instead (see GarageTiles), so nothing on
	-- screen throbs while you read it.
	-- Kept small on purpose: the icon fills its tile (the art sizes it now), so growth here reaches
	-- straight up into the Skins/Customize/Paints row above the rail rather than into empty space.
	REST = 1.00,
	DIM = 0.92, -- unselected tiles sit back, so the pick reads by contrast
	PUNCH = 1.08,
	HOVER_SEL = 1.05,
	HOVER = 1.03,
}

Config.CAM_TWEEN = TweenInfo.new(0.38, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
Config.UI_TWEEN = TweenInfo.new(0.16, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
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
-- Above the reference the damping is weaker, because the two directions aren't symmetric: a small kart
-- with the lens too close still reads as a kart, while the Truck (22 studs against a 15-stud median)
-- overflowed the frame. Only the biggest two karts are far enough over the reference for this to bite.
Config.CAM_FIT_STRENGTH_LARGE = 0.85
Config.CAM_FIT_MIN = 0.78
Config.CAM_FIT_MAX = 1.45

-- Reveal: on open each podium's Upper Part (+ its kart) starts RISE_DROP studs down and rises to
-- rest over RISE_TIME with a small overshoot + settling spin, staggered around the ring for a cascade.
Config.RISE_DROP = -12
Config.RISE_TIME = 0.3
-- Switching karts re-fires the reveal, so this plays on EVERY press of the arrows: at 1.5s it was
-- longer than the gap between presses and the garage felt like it was wading. Keep it short.
Config.SWITCH_RISE_TIME = 0.35
Config.RISE_STAGGER = 0.025 -- per-podium delay (ring order) for the cascade; 0 = all together
Config.REVEAL_SPIN = 55 -- degrees the kart spins as it settles (the disc turns a fraction of this)
-- The reveal's three channels are deliberately not in step; see GarageShowroom.step.
Config.RISE_KART_LAG = 0.025 -- seconds the kart trails the disc, so the disc reads as lifting it
Config.RISE_SPIN_STRETCH = 1.6 -- spin runs this much longer than the lift: follow-through after landing
Config.RISE_DISC_SPIN_SHARE = 0.45 -- fraction of the kart's spin the platform turns

-- UNLOCK PAYOFF (GarageUnlock). The order matters more than the numbers: the silhouette is BAKED into
-- the placed model, so it can only be swapped, never faded — the charge is the white the swap hides
-- behind, and everything else is timed off it. What VARIES by tier lives in UnlockTier below.
Config.Unlock = {
	WASH = 0.45, -- the white coming back off the revealed model
	FLASH = 0.7, -- stand + its fixtures easing from white down to the item's tier
	RISE = 0.9, -- the podium re-rise, slower than a kart switch: this one is worth watching
	CREEP = 1.1, -- studs the lens drifts IN over the charge, so the punch has somewhere to come from
	-- A shudder, not a move. Suppressed whenever the shot TRAVELS instead (a purchase made while
	-- browsing reframes to the close-up) — the two together read as the camera being knocked loose.
	KICK_TIME = 0.5,
	KICK_FOV = 4,
	RING_TIME = 0.6,
	RING_RADIUS = 30,
	RING_GAP = 0.09, -- stagger between a tier's shockwaves
	BEAM_TIME = 0.7,
	BEAM_HEIGHT = 70,
	STROBE_GAP = 0.11, -- the stand's stutter during a top-tier charge
	CARD_FADE = 0.4,
	-- Floor under every tier's charge: the chrome has to be gone before the flash lands, or the reveal
	-- happens behind panels still on their way out. Common's 0.16s charge is shorter than that flight.
	STOW_OUT = 0.26,
	DEMO_TAIL = 0.2, -- after an ability's preview ends, before the chrome flies back
	SPOT_RESTORE = 0.8, -- the rest of the ring easing back up after a blackout
}

-- What a tier's unlock IS, not merely how much of it there is. The ladder is structural: Common gets a
-- clean pop with the room lights left alone, and only from Rare up do the other stands cut out, the
-- light column fire and the screen take a flash — so a cheap unlock can never be mistaken for a
-- Legendary one at a glance. Everything here is per-tier; the shared timings are above.
--   blackout : the rest of the ring goes dark for the reveal (the item is the only lit thing left)
--   strobe   : stutters of white on the stand during the charge, before the flare
--   rings    : staggered shockwave discs
--   rainbow  : the burst cycles hue instead of wearing one colour (Mythic's tell, per RarityConfig)
Config.UnlockTier = {
	Common = { charge = 0.16, spin = 160, sparks = 45, confetti = 0, rings = 1, beam = false,
		screenFlash = 0, kick = 1.4, hold = 1.5, blackout = false, strobe = 0, face = false },
	Rare = { charge = 0.2, spin = 240, sparks = 80, confetti = 20, rings = 1, beam = true,
		screenFlash = 0.35, kick = 1.9, hold = 1.8, blackout = true, strobe = 0, face = false },
	Epic = { charge = 0.26, spin = 360, sparks = 120, confetti = 45, rings = 2, beam = true,
		screenFlash = 0.45, kick = 2.4, hold = 2.1, blackout = true, strobe = 0, face = true },
	Legendary = { charge = 0.34, spin = 540, sparks = 170, confetti = 75, rings = 3, beam = true,
		screenFlash = 0.55, kick = 3, hold = 2.5, blackout = true, strobe = 2, face = true },
	Mythic = { charge = 0.42, spin = 720, sparks = 230, confetti = 110, rings = 3, beam = true,
		screenFlash = 0.62, kick = 3.4, hold = 2.9, blackout = true, strobe = 3, face = true,
		rainbow = true },
	-- Mythic's weight without its rainbow: Admin is the one tier above it, and two animated top tiers
	-- read as the same tier (the same reason RarityConfig leaves Admin un-animated).
	Admin = { charge = 0.42, spin = 720, sparks = 230, confetti = 110, rings = 3, beam = true,
		screenFlash = 0.62, kick = 3.4, hold = 2.9, blackout = true, strobe = 3, face = true },
}

-- THE SPRAY (GarageSpray): what a bought paint LOOKS like landing on the kart. IN + COAT is the whole
-- reason these numbers are here rather than in the module — GarageUnlock stretches its charge to that
-- sum, so the kart's repaint happens on the frame the cloud is thickest and is never seen switching.
Config.Spray = {
	-- How many cans fly in: one per colour the wrap actually paints, clamped to this. A can that
	-- sprays a colour the kart is not getting is a lie about what was bought.
	CANS_MIN = 3,
	CANS_MAX = 5,
	-- The ring is measured off the kart, then pulled well INSIDE its footprint and hung above it: a can
	-- parked at kart height, at arm's length, reads as a pipe lying beside the car. Angled down from
	-- above it reads as a can, and the jet has a visible gap to cross. Both are span + pad, so a long
	-- kart doesn't push the cans out of shot.
	RADIUS_SPAN = 0.36,
	RADIUS_PAD = 2,
	HEIGHT_SPAN = 0.55,
	HEIGHT_PAD = 3.2,
	CAN_SCALE = 0.55, -- the can ships at 6.5 studs — hand-sized next to a kart, not a barrel
	FAR = 2.6, -- multiple of the ring radius the cans start out at, off-shot
	IN = 0.3,
	COAT = 0.24, -- into the hiss, the cloud is thick enough to swap the paint under
	SPRAY = 0.62,
	OUT = 0.24,
	SPIN = 2.8, -- rad/s the ring of cans turns while hosing
	RATTLE = 26, -- rad/s wobble on the way in: the can being shaken
	BOB = 0.35, -- studs of hover sway
	JET_RATE = 120,
	PUFF_GAP = 0.07, -- between cloud pulses
	PUFF = 3, -- particles per pulse per can
	FLECK = 2, -- chips of the wrap's own pattern per pulse per can; textured wraps only
	COVER = 4, -- the first pulse is this many times a normal one: it hides the strip, not builds to it
	-- The coat (GarageCoat): the wrap arriving panel by panel, played from whatever the kart has ON to
	-- whatever it is being given. Nothing is ever stripped back to default first — every paint switch
	-- is its own spray now, so a purchase plays over what is already there.
	WAVE = 0.32, -- the bought wrap arriving, nose to tail
	WAVE_PART = 0.12, -- the wave's soft edge: how far apart the first and last panel of one "front" are
	COAT_PULSES = 3, -- the colour settling once the wave has passed
	COAT_GAP = 0.11, -- between passes
	COAT_PULSE = 0.24, -- one pass, up and back down
	COAT_DECAY = 0.22, -- each pass lands this much weaker than the last, so the kart settles
	COAT_FILL = 0.55, -- peak opacity of the flush
	COAT_OUTLINE = 0.7, -- the rim reads brighter than the body: wet edges catch the light first
	CLOUD_LIFE = 1.3,
}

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
-- The rail's version of SHADOW_TINT, and the ONE number the whole locked tile is dimmed by: it is
-- multiplied (ImageColor3) into every piece of the card's art, so the tier gradients underneath keep
-- their hue and simply go darker. Much lighter than SHADOW_TINT, which is painted onto lit 3D parts —
-- matching those numbers left the tile a near-black rectangle with the rarity unreadable.
Config.TILE_LOCKED_TINT = Color3.fromRGB(131, 131, 131)

-- Aisle order: the podium ring and the tile rail read left to right in this order. Authored rather
-- than derived, so it survives a rarity being re-tiered. Anything not listed falls in behind, by
-- rarity then id.
Config.KART_ORDER = {
	"Kart5", -- Octane
	"Kart1", -- Toy Car
	"Kart7", -- Truck
	"Kart3", -- Golf Kart
	"Kart2", -- ATV
	"Kart4", -- Formula Car
	"Kart6", -- Super Car
	-- Special karts, last in the aisle. Only rostered for a player on their allowlist, so for
	-- everyone else these two names simply never match anything.
	"Tank",
	"Skate",
}

return Config
