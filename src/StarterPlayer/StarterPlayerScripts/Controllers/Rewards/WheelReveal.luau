--!nonstrict
--@title: WheelReveal
--[[@description:
	The prize payoff, played OUT IN THE WORLD rather than as a takeover of the screen: you throw a wheel
	out in front of you, it lands flat on the ground, rocks itself still the way a dropped coin does,
	springs its lid off in a burst, floats what you won over the bowl for a moment, and then sends it
	to you on a trail. A golden one rolls a lap around you before it settles.

	Thrown, and then on its own: where it lands is decided as it leaves your hand and never re-read, so
	walking away leaves the wheel where you put it instead of dragging it along behind you. Only the
	prize's flight home follows you, because that one is coming TO you.

	SEVERAL can be up at once (see `play` — an admin /wheel 5, or a crate paying out in pieces), so this
	holds a list rather than a single rig, and every spot is chosen clear of the ones already taken.

	Nothing is pressed and nothing is blanked. The reveal owns no camera, no input and no UI context —
	it is a thing that happens near you while the lobby carries on, which is what lets it fire on a
	crate open, a drop or an admin /wheel without asking whoever is playing to stop what they are doing.

	Who draws what: PrizeModel answers "what does this reward look like" for every kind, WheelShell owns
	the lid and the bowl, PrizePlate names it. `play(reward, owner)` takes the { kind, id, qty } triple a
	crate rolls (CatalogKinds.Reward), so a crate open, a drop and an admin /wheel are all one call.

	EVERYONE SEES IT. The reveal happens in the world, so it is played on every client with the owner as
	its anchor: their feet, their facing, their prize flying home to them. Someone else's reveal is a
	thing you WATCH — no haptics, no 2D cues (its sounds come from the wheel itself), and it is skipped
	outright if you are nowhere near it or not in a zone that shows them.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MatchScene = Import("Scripts/MatchScene")
local Network = Import("Scripts/Network")
local SoundKit = Import("Scripts/SoundKit")
local VFX = Import("Scripts/Abilities/Util/VFX")
local CatalogKinds = Import("Config/CatalogKinds")
local ItemConfig = Import("Config/ItemConfig")
local RarityConfig = Import("Config/RarityConfig")
local KartShopConfig = Import("Config/KartShopConfig")
local AbilityPreviews = Import("AbilityPreviews")
local Haptics = Import("Haptics")
local PlayerState = Import("PlayerState")
local RarityVfx = Import("RarityVfx")
local Transitions = Import("Transitions")
local UIAnim = Import("UIAnim")
local VoltFly = Import("VoltFly")
local CurrencyHud = Import("CurrencyHudController")
local PrizeModel = require(script.Parent.PrizeModel)
local PrizePlate = require(script.Parent.PrizePlate)
local WheelShell = require(script.Parent.WheelShell)

local WheelReveal = {}

local ASSET_FOLDER = "WheelBox" -- ReplicatedStorage.Assets.WheelBox.{Standard,Golden}

-- Where it lands: this far along the way you are LOOKING, measured from where you are standing, so it
-- is in front of you whichever way you happen to be facing when it fires. Close enough to read the
-- prize, far enough that a kart-sized one is not in your face.
-- Candidate spots, tried ring by ring and fanned out either side of where you are looking. The first
-- one clear of every wheel already on the ground wins, which is the whole of the no-overlap rule: one
-- wheel takes the spot straight ahead, the next takes the one beside it.
local RINGS = { 9, 6, 12.5, 16 }
local FAN = { 0, 28, -28, 56, -56, 84, -84, 115, -115, 145, -145, 180 }
local SPACING = 6.5 -- studs between two landing spots. A prize is 4.5 across, so this is it plus air
local MAX_LIVE = 12 -- past this the oldest is retired, so a fat crate cannot carpet the lobby
local PROBE_UP = 3 -- how far over your own footing the floor probe starts
local PROBE_DOWN = 12 -- and how far below it before that spot counts as a drop rather than a floor

local WHEEL_SIZE = 3.6 -- wheel diameter in studs: a real kart wheel, because it lands in a real place
local PRIZE_SPAN = 4.5 -- the sphere the prize fits inside (see PrizeModel.fit)
local HOVER = 3.2 -- how high over the ground the prize hangs while you look at it
local PLATE_UP = 3.2 -- and how far over the prize its name sits
local PLATE_HEIGHT = 2.3

-- The throw. It leaves your hand, arcs out edge-on like a tossed wheel and is spinning the whole way.
local THROW = 0.45
local THROW_LIFT = 2.2 -- how far the arc bows over the straight line to where it is going
local HAND_UP = 1.4 -- where it leaves you, relative to your feet
local HAND_OUT = 1.2
local RIDE_H = 2.6 -- the height it travels at, thrown or circling, before it settles

local FALL = 0.4 -- and the flop from that height onto the spot
local CRACK = 0.22 -- the lid breaking its seam before it lets go
local RISE = 0.9 -- the prize climbing out of the bowl and settling
-- Where in that climb the tier sting lands, as a fraction of it. 1 = the top: the prize has finished
-- coming out and is settling into its hover, which is the moment it is actually READABLE. Anything
-- earlier is the sting telling you how good the drop is before you can see what it is.
local REVEAL_STING = 1
-- Loud on purpose, and the loudest thing in the reveal. It is the ONE cue that carries how good the
-- drop was, and it has to come through the lid and the card chime landing just before it — on a
-- SoundGroup already at half, anything level with those two is heard as part of them.
local REVEAL_STING_VOL = 1.5
local SPIN_VOL = 0.4
-- How far a wheel's cues may be ducked once several are open at once (see `crowdGain`), how close two
-- of the same cue have to be to count as one sound, and how long a tier sting owns the reveal.
local CROWD_FLOOR = 0.4
local STACK_WINDOW = 0.07
local STING_GAP = 0.9
local HOLD = 2.4 -- how long it hangs there
local FLY = 0.75 -- and how long it takes to reach you
local GRAVITY = Vector3.new(0, -55, 0) -- what the thrown lid falls under; not the world's, it is debris

-- A dropped disc does not stop dead: it leans onto its rim and rolls that lean around itself, faster
-- and flatter as it goes, until it slaps down. Tilt decays, precession winds UP — that acceleration is
-- the whole tell, and the clicks ride it, so the wheel SOUNDS like it is settling.
--
-- It is then taken back OFF over the tail (see `easeToRest` at the wobble). Left to the wind-up alone
-- the precession is an angle read off the clock with no brake on it: the wheel is still turning four
-- times a second when the settle "ends", keeps winding up through the open and the burst, and only
-- appears to stop because the reveal is over. Nothing here should end by being cut off.
local WOBBLE_TILT = math.rad(27)
local WOBBLE_RATE = 8.5 -- up from 6.5 to keep the turns, and so the clatter, through the gentler tail
local WOBBLE_WIND = 2.4
local SPIN = 3.5 -- turns/second it is still carrying about its own axle when it lands

-- THE GOLDEN ARRIVAL. A gold wheel does not simply fall: it rolls a lap around you first, upright and
-- banked into the turn, and only flops flat at the end of it. Nothing else in the reveal announces the
-- tier before the lid is off, and this one does it from the first second.
local ORBIT = 2 -- seconds it spends circling you
local ORBIT_LAPS = 1.25
local ORBIT_R = 8 -- studs out from you
local ORBIT_BANK = math.rad(20) -- lean into the turn, the way anything on one wheel has to
-- Where in the lap it comes off the power. Before this it holds its pace; after it, it coasts to a
-- dead stop exactly as it reaches the bearing it is going to drop on. A lap that runs at full speed
-- into the drop reads as the animation being cut rather than the wheel arriving.
local ORBIT_BRAKE = 0.6
-- Two golden wheels circling at once would pass through each other, so each takes its own lane. They
-- share an angular speed, which is what keeps a lane's worth of separation constant once they have it.
local ORBIT_STEP = 2.4

local TRAIL_SPAN = 0.9 -- ribbon width on the prize's flight home
-- An ability you cannot hold opens onto a coin with its icon on it, so the ability's OWN effect plays
-- out of the bowl under it while the prize is read -- for the ones that are purely an effect (a black
-- hole, a tornado) that is the only thing the reveal has to show you. Small on purpose: it is the
-- ability saying what it looks like, not a cast going off in the lobby.
local EFFECT_SCALE = 0.35

-- The lid's flash: how hard the prize light kicks on the burst frame, and how fast it decays. Short
-- enough that it is a pop of light rather than a lamp the reveal carries around.
local FLASH, FLASH_FALL = 14, 4

-- Watching someone else's: past this you would be lit up by a reveal you cannot see.
local WATCH_RANGE = 220
local WATCH_HEAR = 90 -- how far its cues carry once they come from the wheel rather than from you

-- Per tier: how long it rocks before the lid goes (the wait IS the tension, and a Mythic makes you
-- wait), how many shockwaves the burst throws, whether a column of light goes up with it, and whether
-- the GOLDEN shell is the one that falls.
local TIER = {
	Common = { wobble = 0.55, rings = 1, beam = false, gold = false },
	Rare = { wobble = 0.75, rings = 2, beam = false, gold = false },
	Epic = { wobble = 1, rings = 2, beam = true, gold = false },
	Legendary = { wobble = 1.25, rings = 3, beam = true, gold = true },
	Mythic = { wobble = 1.5, rings = 4, beam = true, gold = true },
	Admin = { wobble = 1.5, rings = 4, beam = true, gold = true },
}

-- Written the way the rest of the game writes them. The plate used to shout every line; a tier the
-- garage calls "Legendary" reading as "LEGENDARY" here is the same drift as a name in block capitals.
-- A REFUND's Volts wear the top tier's ramp rather than the item's. That line is what you actually
-- got, and a duplicate Common paying out in flat grey reads as the payout being worth nothing.
local REFUND_TIER = "Legendary"

local KIND_WORD = {
	Karts = "Kart",
	Abilities = "Ability",
	Paints = "Paint",
	ModelSkins = "Kart Skin",
	AbilitySkins = "Ability Skin",
	Volts = "Volts",
	Items = "Item",
}

local function tierOf(rarity: string?)
	return TIER[rarity or "Common"] or TIER.Common
end

local function clamp01(x: number): number
	return math.clamp(x, 0, 1)
end

local function easeInQuad(u: number): number
	return u * u
end

local function easeOutQuad(u: number): number
	return 1 - (1 - u) ^ 2
end

-- The Y rotation that puts the wheel's AXLE across `travel`, so it rolls the way it is going instead of
-- skating there sideways. The axle is the shell's own +Z (see WheelShell), and a Y-only rotation of `h`
-- points +Z at (sin h, 0, cos h) — so we want that to be `travel` turned a quarter.
local function headingFor(travel: Vector3): number
	local flat = Vector3.new(travel.X, 0, travel.Z)
	if flat.Magnitude < 1e-3 then
		return 0
	end
	return math.atan2(-flat.Z, flat.X)
end

local function easeOutBack(u: number): number
	local c = 1.70158
	return 1 + (c + 1) * (u - 1) ^ 3 + c * (u - 1) ^ 2
end

local function smoothstep(u: number): number
	return u * u * (3 - 2 * u)
end

-- Coming to a stop is a SHAPE, not just an endpoint. A speed that reaches zero while still falling
-- fast — a straight-line brake, or anything easing by a power under 1 — arrives with a corner in it,
-- and a corner in the speed is exactly what reads as "it stopped weirdly". This is the profile
-- everything here slows on: it leaves 1 flat and reaches 0 flat, so the deceleration itself fades in
-- and out and the last few frames drift into rest instead of falling off a cliff.
local function easeToRest(x: number): number
	local v = clamp01(x)
	return 1 - v * v * (3 - 2 * v)
end

-- How far through the lap it is at `u`, and how fast it is going there (both 0..1, the speed relative
-- to a lap run flat out). It holds its pace to ORBIT_BRAKE and then coasts to a standstill exactly as
-- it arrives — on `easeToRest`, so it neither jerks as it comes off the power nor snaps at the end.
-- The two halves are normalised so the total is still exactly one lap, because the lap has to finish
-- on the bearing it drops on however the braking is tuned. (The tail's speed is `easeToRest(v)`, so
-- the distance it covers is that integrated: v - v³ + v⁴/2, which is the ½ the normaliser expects.)
local function lapEase(u: number): (number, number)
	local pace = 2 / (1 + ORBIT_BRAKE)
	if u <= ORBIT_BRAKE then
		return u * pace, pace
	end
	local v = clamp01((u - ORBIT_BRAKE) / (1 - ORBIT_BRAKE))
	return (ORBIT_BRAKE + (1 - ORBIT_BRAKE) * (v - v ^ 3 + v ^ 4 * 0.5)) * pace, easeToRest(v) * pace
end

local function make(class: string, parent: Instance, props: { [string]: any }): any
	local inst = Instance.new(class)
	for key, value in props do
		inst[key] = value
	end
	inst.Parent = parent
	return inst
end

-- A paint has no tier — it IS a colour, so everything here wears the swatch where a tiered item wears
-- its ramp (same rule as the garage's unlock card).
local function accentFor(reward, rarity: string): Color3
	if reward.kind == "Paints" then
		local paint = KartShopConfig.skinById(reward.id)
		if paint and paint.Color then
			return paint.Color
		end
	end
	return RarityConfig.color(rarity)
end

local function rootOf(player: Player?): BasePart?
	local char = player and player.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root :: BasePart else nil
end

-- The underside of the player, which is what the wheel has to land level with.
local function feetY(root: BasePart): number
	local hum = root.Parent and root.Parent:FindFirstChildOfClass("Humanoid")
	return root.Position.Y - (if hum then hum.HipHeight else 2) - root.Size.Y * 0.5
end

-- Ground in front of the player, along the way the CAMERA is pointing: a wheel that lands behind you
-- is a reveal you never saw. It walks BACK toward you (AHEAD) until it finds floor at a height you
-- could have walked to, so a reveal fired at the lip of a drop lands at your feet instead of somewhere
-- down the hole, and one fired facing a wall lands this side of it.
--
-- Two things the probe must not do, both learned from the lobby floor. It starts just over your OWN
-- footing rather than high over the target, because the lobby hangs an invisible 44-stud SpawnLocation
-- seven studs up and a ray dropped from above lands the wheel on top of it in mid-air. And it respects
-- CanCollide, because that slab — like most decorative geometry — is not solid, and a raycast will
-- happily hit things you can walk through.
-- ── state ───────────────────────────────────────────────────────────────────
-- One entry per wheel on the ground. Several can be up at once, so nothing here is a single rig and
-- everything a running reveal owns hangs off its own entry — the loop it drives, the spinning sound it
-- holds, the shine keeping its plate's gradients alive, and the patch of floor it has claimed.

type Live = {
	rig: Model,
	mine: boolean, -- yours, or one you are only watching
	spot: Vector3, -- what the next wheel has to stay clear of
	lane: number?, -- the orbit radius it has taken, for a golden one still circling
	alive: boolean,
	loop: RBXScriptConnection?,
	shine: (() -> ())?,
	spinner: Sound?,
	holding: boolean?, -- the wallet is sitting on this reveal's refund until it lands
}

local live: { Live } = {}

-- ── how a crowd of wheels sounds ────────────────────────────────────────────
-- A 4- or 10-open is not one reveal, it is ten of them half a second apart, and every one fires the
-- same cues at the volume it would use alone. Levels chosen for a single wheel are the wrong levels
-- for a crowd of them: ten copies of a sound is both far louder than anything else in the lobby and
-- mush, because identical samples a few frames apart smear rather than layer.
--
-- Incoherent sources sum as the square root of their count, so each wheel giving up 1/sqrt(n) holds
-- the TOTAL where a single wheel used to sit — the batch gets louder by as much as ten things
-- happening is louder than one, rather than by ten times. Floored, because past a handful the answer
-- stops being "quieter" and starts being "inaudible".
local function crowdGain(): number
	return math.max(CROWD_FLOOR, 1 / math.sqrt(math.max(#live, 1)))
end

-- The same cue twice inside a frame or two is one sound arriving twice as loud, never two events the
-- ear can separate. Keyed by name across every wheel on the ground, so ten wheels landing together
-- read as one clatter of wheels landing.
local lastCue: { [string]: number } = {}
-- The tier sting is held apart from that: each tier is its OWN cue name, so name alone would let four
-- tiers stack — and this is the loudest thing in the reveal, at a volume picked for being heard alone.
local lastSting = { at = -math.huge, rank = 0 }

-- `from` turns the cue into a sound in the world instead of one in your head: it is how someone
-- else's reveal stays theirs — you hear it from over there, and only if you are near enough.
local function cue(name: string, volume: number, speed: number?, from: BasePart?): Sound?
	local now = os.clock()
	if now - (lastCue[name] or -math.huge) < STACK_WINDOW then
		return nil
	end
	lastCue[name] = now
	local sound = SoundKit.get(name)
	if not sound then
		return nil
	end
	sound.Volume = volume * crowdGain()
	sound.PlaybackSpeed = speed or 1
	if from then
		sound.RollOffMaxDistance = WATCH_HEAR
	end
	sound.Parent = from or SoundService
	sound:Play()
	Debris:AddItem(sound, 8)
	return sound
end

-- ONE tier sting at a time, and it is the best pull that gets to ring out: a better one may cut in
-- over a lesser one still playing, while anything equal or worse inside the gap is dropped outright.
-- Ten of these a beat apart is the single worst thing a bulk open does to the mix, and nine of them
-- are saying what a tenth already said.
local function sting(rank: number, from: BasePart?)
	local now = os.clock()
	if now - lastSting.at < STING_GAP and rank <= lastSting.rank then
		return
	end
	lastSting.at, lastSting.rank = now, rank
	cue(`Summon Rarity {rank}`, REVEAL_STING_VOL, nil, from)
end

-- Called the moment the LAST live rig retires. For anything that must not take the screen while a
-- reveal is on the floor -- the tasks celebration blurs and blanks everything for 3s -- so it can wait
-- its turn rather than landing on top of the payoff.
local idleSubs: { () -> () } = {}

function WheelReveal.onIdle(fn: () -> ())
	table.insert(idleSubs, fn)
end

local function retire(entry: Live)
	entry.alive = false
	-- Volts the wallet is holding for this reveal. Released here rather than only at the catch, so a
	-- reveal cut short -- a zone change, MAX_LIVE making room, /wheel spam -- can never leave Volts the
	-- player already owns invisible in a wallet that was told to ignore them.
	if entry.holding then
		entry.holding = false
		CurrencyHud.releaseHeld()
	end
	if entry.loop then
		entry.loop:Disconnect()
		entry.loop = nil
	end
	-- A playing tween holds its gradients alive, and these are about to be destroyed.
	if entry.shine then
		entry.shine()
		entry.shine = nil
	end
	if entry.spinner then
		entry.spinner:Destroy()
		entry.spinner = nil
	end
	if entry.rig then
		entry.rig:Destroy()
	end
	local at = table.find(live, entry)
	if at then
		table.remove(live, at)
	end
	if #live == 0 then
		for _, fn in idleSubs do
			task.spawn(fn)
		end
	end
end

function WheelReveal.stop()
	for i = #live, 1, -1 do
		retire(live[i])
	end
end

function WheelReveal.isPlaying(): boolean
	return #live > 0
end

-- ── where it goes ───────────────────────────────────────────────────────────

local function taken(pos: Vector3): boolean
	for _, entry in live do
		local a, b = Vector3.new(pos.X, 0, pos.Z), Vector3.new(entry.spot.X, 0, entry.spot.Z)
		if entry.alive and (a - b).Magnitude < SPACING then
			return true
		end
	end
	return false
end

-- The lane a golden wheel circles in. Same angular speed for all of them, so once two are a lane apart
-- they stay a lane apart; it is only the RADIUS that has to differ.
local function freeLane(): number
	for i = 0, 5 do
		local r = ORBIT_R + i * ORBIT_STEP
		local clash = false
		for _, entry in live do
			if entry.alive and entry.lane == r then
				clash = true
				break
			end
		end
		if not clash then
			return r
		end
	end
	return ORBIT_R
end

-- Ground in front of whoever threw it, along `aim` — your camera for your own reveal, the owner's own
-- facing for someone else's, since a wheel that lands behind them is a reveal nobody saw. Candidates
-- fan out either side of that and step through the rings until
-- one has floor under it AND is clear of every wheel already down, so throwing five in a row lays them
-- out in an arc rather than in a pile. A spot with floor but no room is kept as the last resort.
--
-- Two things the probe must not do, both learned from the lobby floor. It starts just over your OWN
-- footing rather than high over the target, because the lobby hangs an invisible 44-stud SpawnLocation
-- seven studs up and a ray dropped from above lands the wheel on top of it in mid-air. And it respects
-- CanCollide, because that slab — like most decorative geometry — is not solid, and a raycast will
-- happily hit things you can walk through.
local function landingSpot(root: BasePart?, aim: Vector3, fallback: Vector3): Vector3
	local from = if root then root.Position else fallback
	local base = if root then feetY(root) else from.Y - 3
	local flat = Vector3.new(aim.X, 0, aim.Z)
	flat = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.zAxis

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local ignore: { Instance } = { MatchScene.localVfxParent() }
	if root and root.Parent then
		table.insert(ignore, root.Parent)
	end
	params.FilterDescendantsInstances = ignore
	params.IgnoreWater = true
	params.RespectCanCollide = true

	local crowded: Vector3? = nil
	for _, ring in RINGS do
		for _, deg in FAN do
			local spot = from + (CFrame.Angles(0, math.rad(deg), 0) * flat) * ring
			local hit = Workspace:Raycast(Vector3.new(spot.X, base + PROBE_UP, spot.Z), Vector3.yAxis * -(PROBE_UP + PROBE_DOWN), params)
			if hit then
				local at = Vector3.new(spot.X, hit.Position.Y, spot.Z)
				if not taken(at) then
					return at
				end
				crowded = crowded or at
			end
		end
	end
	return crowded or (from + flat * RINGS[1] - Vector3.yAxis * (from.Y - base))
end

-- ── the sequence ────────────────────────────────────────────────────────────

-- `owner` is whose reveal this is; nil means yours. Someone else's is anchored on THEM and watched
-- rather than felt, and is dropped outright when you are too far off or somewhere that doesn't show
-- them (a race is not the place to watch a lobby prize land).
--
-- `info` is what the SERVER decided about this roll -- { duplicate, refund, volts } -- and only ever
-- arrives on your own. It is display: every Volt in it was already paid when the crate was opened, and
-- nothing here can grant or change them.
-- `batched`: one of several wheels from a single open, whose Volts the CALLER is holding (see
-- heldVolts). The last wheel of a batch is NOT batched -- it is the one that pays the pot out.
export type Info = { duplicate: boolean?, refund: number?, volts: number?, crate: string?, batched: boolean? }

local function amountOf(value: any): number
	return math.max(0, math.floor(tonumber(value) or 0))
end

function WheelReveal.play(reward, owner: Player?, info: Info?): boolean
	local camera = Workspace.CurrentCamera
	if not (camera and type(reward) == "table" and type(reward.kind) == "string") then
		return false
	end
	local refund = amountOf(info and info.refund)
	local duplicate = (info and info.duplicate) == true or refund > 0
	-- EVERY Volt this open paid, whether it was the prize itself or what a duplicate was worth. Both
	-- are credited the moment the crate is opened and both belong at the END of the reveal: a wheel
	-- that pays its Volts into your wallet while it is still rolling has given you the answer before
	-- the lid is off, whichever kind of Volts they are.
	-- ...unless this reveal is one of a BATCH. A ten-open credits every Volt on the server the moment
	-- the request lands, but the wheels are thrown one after another, so a reveal can only hold what it
	-- has reached: everything belonging to wheels still in the queue would show up in the wallet while
	-- they were waiting their turn. The caller holds the batch up front and the last wheel releases it,
	-- so these ones hold nothing (`releaseHeld` clears the whole pot, not a share).
	local heldVolts = if info and info.batched then 0 else refund + amountOf(info and info.volts)

	-- WHICH KART a spray unlocked for. A crate scopes one to a single kart and says so in `kart`; a
	-- shop purchase covers the garage and leaves it nil. The `"Kart3:Crimson"` form is the same fact
	-- written into the id (how it is stored, and what a lifetime ladder hands over) -- unpacked here
	-- rather than at the plate, because everything downstream (the swatch colour, the name, the model)
	-- looks the paint up by id and finds nothing under the scoped form.
	local paintKart: string? = nil
	if reward.kind == "Paints" then
		paintKart = if type(reward.kart) == "string" then reward.kart else nil
		local kartId, sprayId = string.match(reward.id, "^(.+):(.+)$")
		if kartId and sprayId then
			paintKart = paintKart or kartId
			reward = { kind = reward.kind, id = sprayId, qty = reward.qty, duplicate = reward.duplicate }
		end
	end
	local subject = owner or Players.LocalPlayer
	local mine = subject == Players.LocalPlayer
	local hub0 = rootOf(subject)
	if not mine then
		if not (hub0 and PlayerState.isLobby()) then
			return false
		end
		if (hub0.Position - camera.CFrame.Position).Magnitude > WATCH_RANGE then
			return false
		end
	end
	local look = CatalogKinds.look(reward)
	local tier = tierOf(look.rarity)
	local accent = accentFor(reward, look.rarity)
	local rainbow = RarityConfig.isRainbow(look.rarity)

	-- THE SHELL IS THE WHEEL YOU OPENED, not the prize inside it. An Exclusive Wheel throws the golden
	-- one and takes its lap around you whatever it happens to roll: that arrival is the thing the
	-- purchase bought, and a Rare drop out of it landing as a plain wheel reads as the wrong crate
	-- opening. A wheel's own item tier decides which shell it is, so a new crate picks its look by
	-- being authored Legendary rather than by being named here.
	--
	-- The crate DECIDES, it does not merely vote: ORing the prize's own tier in here is what made a
	-- Basic Wheel throw the golden shell whenever it happened to roll a Legendary, which is the same
	-- wrong-crate read in the other direction -- and it spoiled the pull before the lid was off. The
	-- prize tier is the fallback only for a reveal with no wheel behind it at all (an admin /wheel, a
	-- drop), where there is no shell to be faithful to.
	local crateItem = if info and type(info.crate) == "string" then ItemConfig.get(info.crate) else nil
	local golden = if crateItem then tierOf(crateItem.rarity).gold else tier.gold

	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local box = assets and assets:FindFirstChild(ASSET_FOLDER)
	local template = box and box:FindFirstChild(if golden then "Golden" else "Standard")
	if not (template and template:IsA("Model")) then
		warn(`[WheelReveal] ReplicatedStorage.Assets.{ASSET_FOLDER} has no wheel to open`)
		return false
	end

	-- Room is made rather than taken: the OLDEST goes, so a crate paying out more than the floor can
	-- hold still ends on the ones you have not seen yet. Someone else's goes before yours does — a busy
	-- lobby must not clear away the reveal you are actually waiting on.
	while #live >= MAX_LIVE do
		local victim = live[1]
		for _, other in live do
			if not other.mine then
				victim = other
				break
			end
		end
		retire(victim)
	end

	local model = Instance.new("Model")
	model.Name = "WheelReveal"

	local shell = WheelShell.build(template :: Model, WHEEL_SIZE, model)
	local radius = shell.radius
	local _, shellSize = shell.model:GetBoundingBox()
	local halfThick = shellSize.Z * 0.5

	-- Built and blacked out before the wheel has even landed: it is already in there, and the sliver of
	-- it that shows as the lid breaks its seam should be a shape rather than the answer.
	local prize, hint, plain = PrizeModel.build(reward, look, accent, PRIZE_SPAN)
	prize.Parent = model
	local prizeScale = prize:GetScale()
	local unmask: (() -> ())? = PrizeModel.silhouette(prize)

	-- Rides the prize on its way to you. Its own part rather than an attachment inside the prize: the
	-- prize is re-pivoted every frame and may be one mesh, a coin or a whole kart, and the ribbon has to
	-- hang off the same point on all of them.
	local carrier = make("Part", model, {
		Name = "Carrier",
		Size = Vector3.new(0.2, 0.2, 0.2),
		Transparency = 1,
		Anchored = true,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		CastShadow = false,
	})
	local a0 = make("Attachment", carrier, { Position = Vector3.new(0, TRAIL_SPAN * 0.5, 0) })
	local a1 = make("Attachment", carrier, { Position = Vector3.new(0, -TRAIL_SPAN * 0.5, 0) })
	local trail = make("Trail", carrier, {
		Attachment0 = a0,
		Attachment1 = a1,
		Color = ColorSequence.new(accent, Color3.new(1, 1, 1)),
		Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.1), NumberSequenceKeypoint.new(1, 1) }),
		WidthScale = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 0) }),
		Lifetime = 0.35,
		LightEmission = 1,
		FaceCamera = true,
		Enabled = false,
	})
	local glow = make("PointLight", carrier, {
		Color = accent,
		Range = 22,
		Brightness = 0,
		Shadows = false,
	})

	local kindWord = KIND_WORD[reward.kind] or reward.kind
	-- The tier is already on the plate's art and in its colour, so the line under the name says the one
	-- thing the art cannot. A paint and a pile of Volts have no tier worth naming.
	-- A DUPLICATE says so instead: the prize is still named and still shown, because it IS what the
	-- wheel rolled, but the line under it has to explain why nothing new appeared in the garage.
	-- A spray says WHERE it can go instead of its tier: a paint's rarity is already the colour you are
	-- looking at, while "which kart is this for" is the one thing you cannot see and the thing that
	-- decides whether it is any use to you.
	local sprayScope = if paintKart then select(1, CatalogKinds.describe("Karts", paintKart)) else "All Karts"
	-- A duplicate spray still leads with the kart. "DUPLICATE" alone answers the wrong question: what
	-- you need to know is WHICH kart already had it, or the refund looks arbitrary.
	-- A refund is the loudest thing on the plate, not a caption: the prize above it is one you already
	-- own, so the Volts ARE what you got and they have to be readable from where the wheel lands.
	-- A duplicate is no longer a dead end: it lands in the backpack as a spare to gift or trade, and
	-- the plate has to say where it went or the roll still reads as nothing.
	local state = if refund > 0 then `Refunded +{refund} Volts` elseif duplicate then "Spare in Backpack" else nil
	-- THE TIER, ALONE. The kind is already legible from the thing standing on the plate -- you can see
	-- that it is a kart, and the name above says which -- so pairing it with the tier spent the biggest
	-- line of the payoff restating what was already on screen. The tier is the part the reveal is
	-- actually about.
	-- A spray shows the kart and nothing else: "SPRAY" after it is the same restatement the tier line
	-- above dropped, and the can on the plate has already said it. A duplicate takes the standard state
	-- line instead, so the refund reads the same here as on every other kind.
	local sub = if reward.kind == "Paints" then (state or sprayScope)
		elseif state then state
		elseif reward.kind == "Volts" then kindWord
		else look.rarity
	local nameplate, faces = PrizePlate.build(model, PLATE_HEIGHT, look.name, sub, accent, state ~= nil)
	for _, face in faces do
		-- Pinned at the authored values BEFORE anything hides it: captured later, from a plate already
		-- transparent, the base would read 1 and it could never fade back in.
		UIAnim.fadeTree(face, 1, 0)
	end

	-- Thrown the way its owner is facing: your camera for your own, their character's own heading for
	-- someone else's — they are not looking through your eyes.
	local aim = if mine then camera.CFrame.LookVector else hub0.CFrame.LookVector
	local ground = landingSpot(hub0, aim, camera.CFrame.Position)
	local reduced = UIAnim.isReduced()
	local wobbleFor = if reduced then 0.2 else tier.wobble
	-- Every landmark below is on the SEQUENCE clock, which the throw and the golden lap run ahead of:
	-- `seq` is negative for as long as the wheel is still in the air, and 0 is the moment it commits to
	-- the ground. Reduced motion skips the lap — it is the one beat that moves the world around the
	-- player rather than in front of them — but never the throw, which is where the wheel comes FROM.
	local orbitFor = if golden and not reduced then ORBIT else 0
	local lane = if orbitFor > 0 then freeLane() else nil
	local entry: Live = { rig = model, mine = mine, spot = ground, lane = lane, alive = true }
	-- These Volts are ALREADY paid -- the server credits them the moment the crate is opened, because a
	-- payout must never wait on an animation the player can walk away from. Only the CUE is held back,
	-- to the catch, where the wallet filling up is the end of the reveal rather than a spoiler at the
	-- start of it. `holding` is the promise to release: retire() keeps it whether this reveal reaches
	-- its end or is torn down halfway.
	if mine and heldVolts > 0 then
		entry.holding = true
		CurrencyHud.hold(heldVolts)
	end
	table.insert(live, entry)
	model.Parent = MatchScene.localVfxParent()

	local entryFor = THROW + orbitFor
	local openAt = FALL + wobbleFor
	local burstAt = openAt + CRACK
	local flyAt = burstAt + RISE + HOLD
	local endAt = flyAt + FLY
	local landCentre = ground + Vector3.yAxis * (radius * math.sin(WOBBLE_TILT) + halfThick * math.cos(WOBBLE_TILT))
	-- EVERYTHING the flight is measured against is frozen here, on the frame it leaves your hand: where
	-- you were standing, where it is going, and the bearing between the two. Read live instead — as the
	-- lap first was — and the wheel drags around after you as you walk, which is the one thing a thing
	-- you have thrown must never do.
	local hubPos = if hub0 then Vector3.new(hub0.Position.X, feetY(hub0), hub0.Position.Z) else ground
	-- NOT `look`: that name already holds this reward's CatalogKinds look for the whole of `play`, and
	-- shadowing it here handed a Vector3 to every `look.rarity` after this line — the summon sting, the
	-- tier rig and the plate's own art — which threw from the burst onward, every frame, so the reveal
	-- stopped dead the moment the lid came off.
	local face = Vector3.new(aim.X, 0, aim.Z)
	face = if face.Magnitude > 1e-3 then face.Unit else Vector3.zAxis
	local hand = hubPos + Vector3.yAxis * HAND_UP + face * HAND_OUT
	-- The lap is scheduled to FINISH on the bearing of the landing spot, so the wheel peels off toward
	-- the ground it is about to take rather than breaking the circle wherever it happened to reach.
	local landAngle = math.atan2(ground.Z - hubPos.Z, ground.X - hubPos.X)
	-- Where the throw is aimed: the mouth of the lap for a golden one, the spot itself for the rest.
	local entryPoint = if lane
		then hubPos
			+ Vector3.new(math.cos(landAngle - ORBIT_LAPS * math.pi * 2), 0, math.sin(landAngle - ORBIT_LAPS * math.pi * 2)) * lane
			+ Vector3.yAxis * RIDE_H
		else ground + Vector3.yAxis * RIDE_H

	local hoverPos = ground + Vector3.new(0, HOVER, 0)
	local notch = math.huge
	local spun, roll, yaw = 0, 0, 0
	-- Where the last airborne phase left off, rewritten every frame it is still in the air so the
	-- hand-off into the flop cannot snap. Seeded with where the THROW ends rather than left empty: one
	-- frame long enough to skip the throw outright would otherwise reach the flop with nowhere to
	-- fall from.
	local exitPos = entryPoint
	local exitYaw, exitBank = headingFor(entryPoint - hand), ORBIT_BANK
	local exitRate = ((entryPoint - hand).Magnitude / THROW) / math.max(radius, 0.01)
	local landed, opened, revealed, launched = false, false, false, false
	local t0 = os.clock()

	-- Someone else's reveal is heard from where it is happening. Its own part rather than the rig's, so
	-- the last cue — fired on the frame the rig is torn down — is not cut off with it.
	local speaker: BasePart? = nil
	if not mine then
		speaker = make("Part", MatchScene.localVfxParent(), {
			Name = "WheelAudio",
			Size = Vector3.one,
			Transparency = 1,
			Anchored = true,
			CanCollide = false,
			CanQuery = false,
			CanTouch = false,
			CastShadow = false,
			CFrame = CFrame.new(ground + Vector3.yAxis * 2),
		})
		Debris:AddItem(speaker, entryFor + endAt + 8)
	end
	local function buzz(strength: number)
		if mine then
			Haptics.impulse(strength * crowdGain())
		end
	end

	cue("Turbo 1", 0.4, 1.25, speaker)
	local spinner = SoundKit.get("Wheel Spin")
	entry.spinner = spinner
	if spinner then
		spinner.Looped = true
		spinner.Volume = SPIN_VOL * crowdGain()
		if speaker then
			spinner.RollOffMaxDistance = WATCH_HEAR
		end
		spinner.Parent = speaker or SoundService
		spinner:Play()
	end

	entry.loop = RunService.RenderStepped:Connect(function(dt)
		if not entry.alive then
			return
		end
		local cam = Workspace.CurrentCamera
		local t = os.clock() - t0
		local seq = t - entryFor
		local settling = clamp01((seq - FALL) / math.max(wobbleFor, 0.01))
		-- The lane goes back the moment this one stops circling, not when the whole reveal ends. Held for
		-- the full six seconds, a burst of golden ones runs the lanes out and starts doubling up in a
		-- ring that is only busy for the first two.
		if seq >= 0 and entry.lane then
			entry.lane = nil
		end

		if rainbow then
			local hue = RarityConfig.rainbowColor(t)
			glow.Color = hue
			trail.Color = ColorSequence.new(hue, Color3.new(1, 1, 1))
			for _, face in faces do
				local kind = face:FindFirstChild("Kind", true)
				if kind then
					kind.TextColor3 = hue
				end
			end
		end

		-- THE WHEEL, in four numbers whatever it is doing: where it is, which way it is headed, how far
		-- it is leaning, and how far it has been laid DOWN. `flop` 0 is a wheel stood on its edge and
		-- rolling; 1 is a wheel lying flat with its axle up, which is the only way it can open (the shell
		-- splits along its own Z, so Z has to be the way out). The lap, the drop and the wobble are all
		-- the same formula with those four dialled differently.
		local centre, heading, tilt, flop = Vector3.zero, 0, WOBBLE_TILT, 1
		local rate = SPIN * math.pi * 2
		if t < THROW then
			-- OUT OF YOUR HAND. Edge-on and bowed over the straight line, so it reads as thrown rather
			-- than as a thing that appeared and slid.
			local u = clamp01(t / THROW)
			centre = hand:Lerp(entryPoint, easeOutQuad(u)) + Vector3.yAxis * math.sin(u * math.pi) * THROW_LIFT
			local travel = entryPoint - hand
			heading = headingFor(Vector3.new(travel.X, 0, travel.Z))
			tilt, flop = ORBIT_BANK * u, 0
			rate = (travel.Magnitude / THROW) / math.max(radius, 0.01)
			exitPos, exitYaw, exitBank, exitRate = centre, heading, tilt, rate
		elseif seq < 0 then
			-- The lap, around where you WERE when you threw it, coasting to a stop as it arrives.
			local u = clamp01((t - THROW) / orbitFor)
			local along, pace = lapEase(u)
			local ang = landAngle + (along - 1) * ORBIT_LAPS * math.pi * 2
			local radial = Vector3.new(math.cos(ang), 0, math.sin(ang))
			local ride = lane or ORBIT_R
			centre = hubPos + radial * ride + Vector3.yAxis * RIDE_H
			-- Axle horizontal and across the way it is going, so the disc rolls along the circle rather
			-- than skating round it sideways.
			heading = headingFor(Vector3.new(-math.sin(ang), 0, math.cos(ang)))
			-- It stands up out of its lean as it slows, the way anything on one wheel does when it stops
			-- needing to fight the corner.
			tilt, flop = ORBIT_BANK * clamp01(pace / (2 / (1 + ORBIT_BRAKE))), 0
			-- Rolling without slipping: ground covered over its own radius, off the speed it is ACTUALLY
			-- doing, so the tread slows with it instead of scrubbing on at cruising pace.
			rate = (ride * pace * ORBIT_LAPS * math.pi * 2 / orbitFor) / math.max(radius, 0.01)
			exitPos, exitYaw, exitBank, exitRate = centre, heading, tilt, rate
		elseif seq < FALL then
			local u = clamp01(seq / FALL)
			-- Falls the way a thing falls: slowly at first and then all at once.
			centre = exitPos:Lerp(landCentre, easeInQuad(u))
			heading = exitYaw
			tilt = exitBank + (WOBBLE_TILT - exitBank) * u
			rate = exitRate + (SPIN * math.pi * 2 - exitRate) * u
			-- Back-loaded, so a wheel that arrived rolling stays a rolling wheel until the last moment
			-- and then slaps over. Nothing to blend for one that simply fell: it was flat all along.
			flop = smoothstep(clamp01((u - 0.45) / 0.55))
		else
			tilt = WOBBLE_TILT * (1 - settling) ^ 1.4
			-- The precession as a RATE that is integrated, not as an angle read off the clock. It winds
			-- up the way a settling coin does and is then taken back down to nothing over the tail, so
			-- the wheel comes to REST — an angle formula has no way to stop, and this one used to still
			-- be turning four times a second at the moment the lid opened.
			local w = seq - FALL
			yaw += WOBBLE_RATE * (1 + WOBBLE_WIND * w) * easeToRest(settling) * dt
			heading = exitYaw + yaw
			rate = SPIN * math.pi * 2 * (1 - settling)
		end
		if reduced then
			tilt, heading, rate = 0, 0, 0
		end
		if seq >= FALL then
			-- Resting on its rim, so the centre rides higher the further over it is leaning.
			centre = ground + Vector3.yAxis * (radius * math.sin(tilt) + halfThick * math.cos(tilt))
		end
		-- Accumulated rather than derived from `t`: the rate changes three times on the way in, and a
		-- roll computed from the clock jumps at every one of those handovers.
		roll += rate * dt
		local wheelCF = CFrame.new(centre)
			* CFrame.Angles(0, heading, 0)
			* CFrame.Angles(tilt, 0, 0)
			* CFrame.Angles(-math.pi * 0.5 * flop, 0, 0)
			* CFrame.Angles(0, 0, roll)

		if seq >= FALL and not landed then
			landed = true
			cue("Wheel Hit", 0.6, 0.9, speaker)
			buzz(0.18)
			VFX.burstRing(ground + Vector3.yAxis * 0.15, Color3.fromRGB(190, 180, 165), radius * 0.6, radius * 3.4, 0.5)
		end
		-- The clatter of a coin going down, riding the same acceleration the wobble does.
		if landed and seq < openAt then
			local at = math.floor(heading / (math.pi * 0.5))
			if at ~= notch then
				if notch ~= math.huge then
					cue("Lap", 0.14, 1.5 + settling * 1.1, speaker)
				end
				notch = at
			end
		end
		if spinner then
			spinner.PlaybackSpeed = if seq < 0 then 1.5 elseif seq < FALL then 1.2 else 0.5 + (1 - settling) * 0.6
			-- Alone among the cues this one is HELD, through a stretch in which the rest of a batch is
			-- still arriving, so it re-reads the crowd rather than keeping the level it started at: ten
			-- spins pinned at their solo volume is a constant whine under everything else.
			spinner.Volume = SPIN_VOL * crowdGain()
		end

		if seq < burstAt then
			WheelShell.pose(shell, wheelCF, clamp01((seq - openAt) / CRACK))
		else
			WheelShell.blow(shell, wheelCF, seq - burstAt, GRAVITY)
		end

		-- THE BURST. Fired from the loop rather than off a delay, so it lands on the same frame the lid
		-- does however the timeline drifts.
		if seq >= burstAt and not opened then
			opened = true
			if unmask then
				unmask()
				unmask = nil
			end
			if spinner then
				spinner:Destroy()
				spinner, entry.spinner = nil, nil
			end
			cue("Wheel Open", 0.6, nil, speaker)
			buzz(0.4)
			VFX.burstSphere(centre, Color3.new(1, 1, 1), radius * 0.4, radius * 3, 0.35)
			for i = 1, tier.rings do
				task.delay((i - 1) * 0.1, function()
					if entry.alive then
						VFX.burstRing(ground + Vector3.yAxis * 0.2, accent, radius * 0.6, radius * (2.5 + i * 1.2), 0.6)
					end
				end)
			end
			if tier.beam then
				-- The column. From Epic up only: it is the beat that says "look here", and a Common that
				-- fires a pillar of light through the sky has nothing left to escalate to.
				local column = make("Part", model, {
					Name = "Column",
					Shape = Enum.PartType.Cylinder,
					Size = Vector3.new(40, radius * 2.2, radius * 2.2),
					Color = accent,
					Material = Enum.Material.Neon,
					Transparency = 0.4,
					Anchored = true,
					CanCollide = false,
					CanQuery = false,
					CanTouch = false,
					CastShadow = false,
					CFrame = CFrame.new(ground + Vector3.yAxis * 20) * CFrame.Angles(0, 0, math.pi * 0.5),
				})
				UIAnim.tween(column, TweenInfo.new(0.7, Enum.EasingStyle.Quart, Enum.EasingDirection.Out), {
					Size = Vector3.new(40, 0.4, 0.4),
					Transparency = 1,
				})
				Debris:AddItem(column, 0.9)
			end
			-- The ability's own effect, out of the bowl the coin is rising from: a prize with no prop to
			-- hand you shows what it DOES instead, and for a black hole or a tornado that is all there is
			-- to show.
			if plain and not reduced then
				local effectId, effectSkin = PrizeModel.effect(reward)
				if effectId then
					AbilityPreviews.playAt(effectId, CFrame.new(ground), RISE + HOLD, EFFECT_SCALE, model, effectSkin)
				end
			end
			-- The tier's own authored stand rig. It was drawn around a garage podium — which is exactly
			-- what a wheel on the floor with something rising out of it now is.
			local tierRig = RarityVfx.play(CFrame.new(ground), look.rarity, RISE + HOLD, model)
			if tierRig then
				local _, rigSize = tierRig:GetBoundingBox()
				tierRig:ScaleTo(tierRig:GetScale() * (PRIZE_SPAN * 1.6 / math.max(rigSize.X, rigSize.Z)))
				tierRig:PivotTo(CFrame.new(ground))
			end
			task.delay(0.08, function()
				if not entry.alive then
					return
				end
				cue("Coin", 0.5, nil, speaker)
				local stops = {}
				for _, face in faces do
					PrizePlate.reveal(face)
					table.insert(stops, PrizePlate.dress(face, if refund > 0 then REFUND_TIER else look.rarity))
				end
				entry.shine = function()
					for _, stop in stops do
						stop()
					end
				end
			end)
		end

		-- THE PRIZE. Shut in the wheel it is no bigger than the wheel is thick, so it cannot poke out of
		-- something that has not opened yet; the lid coming off is what takes that ceiling away.
		local out = clamp01((seq - burstAt) / RISE)
		-- The library's four summon stings, one per tier. It belongs to the PRIZE, not to the lid: it
		-- lands as the prize finishes rising, so the lid coming off and the thing inside being good are
		-- two beats rather than one pile-up on the burst frame — and the sting never announces a tier
		-- the player cannot see yet. Off the rise rather than a delay, so it stays on the prize however
		-- the timeline drifts. HOLD is what it plays over: the stings run ~1.2-1.4s.
		if out >= REVEAL_STING and not revealed then
			revealed = true
			sting(math.clamp(RarityConfig.rank(look.rarity), 1, 4), speaker)
		end
		local flight = clamp01((seq - flyAt) / FLY)
		local home = rootOf(subject)
		-- It goes home to its OWNER. Only your own may fall back to the camera; a prize that is not yours
		-- flying into your face would read as you having won it.
		local target = if home
			then home.Position + Vector3.yAxis * 0.6
			elseif mine and cam then cam.CFrame.Position
			else hoverPos
		local shut = math.min(1, halfThick * 1.6 / math.max(PRIZE_SPAN, 0.01))
		local grow = if out > 0 then shut + (1 - shut) * easeOutBack(out) else shut
		-- Reads as being pulled IN rather than merely travelling: it shrinks the whole way, and the last
		-- of it disappears into you.
		prize:ScaleTo(prizeScale * grow * (1 - flight * 0.72))

		local settled = seq - (burstAt + RISE)
		local bob = if settled > 0 and not reduced then math.sin(settled * 2.2) * 0.16 else 0
		local at = centre:Lerp(hoverPos + Vector3.yAxis * bob, easeOutBack(out))
		if flight > 0 then
			-- Lifts as it goes before it comes down at you, so the flight has a shape instead of being a
			-- straight slide across the screen.
			at = at:Lerp(target, easeInQuad(flight)) + Vector3.yAxis * math.sin(flight * math.pi) * 1.6
		end
		spun += math.rad(hint.spin) * (if reduced then 0 else dt)
		local turn = if hint.spin > 0 then spun else math.rad(24) * math.sin(t * 0.9)
		local entrySpin = if reduced then 0 else math.rad(900) * (1 - out) ^ 2
		prize:PivotTo(CFrame.new(at)
			* CFrame.Angles(0, math.rad(hint.yaw) + turn + entrySpin, 0)
			-- Pitch is measured from the camera's side in PrizeModel (near end DOWN); out here the piece
			-- turns about world Y, so the same lean is a rotation the other way about its own X.
			* CFrame.Angles(math.rad(-hint.pitch), 0, 0))

		carrier.CFrame = CFrame.new(at)
		trail.Enabled = flight > 0 and flight < 1
		-- The flash belongs to the BURST and to nothing before it. Clamping the exponent's input at 0
		-- (which is what this was) does not delay the flash — it parks it at full for the entire lead-in,
		-- so the wheel flew, circled and rocked itself still under a light meant to last a quarter of a
		-- second. Worst on a golden one, which has the longest lead-in and the brightest accent.
		local flash = if seq >= burstAt then FLASH * math.exp(-(seq - burstAt) * FLASH_FALL) else 0
		glow.Brightness = 4 * out * (1 - flight * 0.5) + flash

		-- The plate rides over the prize and clears off the moment it starts moving: by then it has been
		-- read, and a label chasing what it labels is noise. Only its POSITION is written -- the plate is
		-- a BillboardGui on this anchor and turns to face the camera on its own.
		nameplate.CFrame = CFrame.new(at + Vector3.yAxis * PLATE_UP)
		if flight > 0 and not launched then
			launched = true
			cue("Turbo 2", 0.35, 1.3, speaker)
			for _, face in faces do
				UIAnim.fadeTree(face, 1, 0.25)
			end
		end

		if seq >= endAt then
			-- Caught. The last of it goes into you rather than onto the floor.
			cue("Wheel Obtain", 0.6, nil, speaker)
			buzz(0.25)
			VFX.burstSphere(target, accent, 0.4, 3.4, 0.35)
			-- ...and the Volts follow it in. Two beats, not one: the prize lands, THEN the wallet fills --
			-- whether those Volts were the prize itself or what a duplicate turned out to be worth. The
			-- hint is only fresh for a moment, so it is set immediately before the release rather than
			-- being left to retire() below.
			if entry.holding then
				entry.holding = false
				VoltFly.hint(ground)
				CurrencyHud.releaseHeld()
			end
			retire(entry)
		end
	end)

	return true
end

function WheelReveal:Start()
	-- Nothing else tears these down: they are loose rigs in the world on their own timers, so a zone
	-- change mid-reveal would otherwise carry a wheel into a race.
	Transitions.register("WheelReveal", {
		zones = { Transitions.Zone.Lobby, Transitions.Zone.Queue, Transitions.Zone.Garage },
		exit = WheelReveal.stop,
		audit = function()
			return if #live > 0 then `{#live} wheel reveal(s) still on the ground` else nil
		end,
	})

	-- Server-only: a crate open (InventoryService, for everyone standing around the opener) and the
	-- admin /wheel. Your OWN crate reveal does not come through here — it rides the InventoryResult
	-- reply, which is the message that also knows about the duplicate and the refund.
	Network.onClient("WheelReveal", function(reward, owner, info)
		if type(reward) == "table" then
			WheelReveal.play(
				reward,
				if typeof(owner) == "Instance" and owner:IsA("Player") then owner else nil,
				if type(info) == "table" then info else nil
			)
		end
	end)
end

return WheelReveal
