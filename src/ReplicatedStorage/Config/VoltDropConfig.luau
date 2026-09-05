--!strict
--@title: VoltDropConfig
--[[@description:
	Volts lying on the track: how many, how much they pay, how they look picking up. Shared —
	VoltDropService places and pays them, VoltPickupController animates them.
]]

local MapConfig = require(script.Parent.MapConfig)

local VoltDropConfig = {}

-- Under ReplicatedStorage.Assets.Templates. VoltVfx is the bolt WITH its sparkle emitters; the older
-- plain "VoltPickup" is still there and is a one-word rollback.
VoltDropConfig.Template = "VoltVfx"

-- A bolt is a LOOK, not an instance the server owns: the server keeps the list (where, what it pays,
-- whose match it is) and each client builds the models it can actually collect. Nothing about a drop
-- replicates, so a co-located match's bolts cannot leak onto your road however streaming feels that
-- day, and a scatter costs a few hundred bytes instead of a few hundred model trees.
VoltDropConfig.Remote = "VoltDrops" -- server -> client add/take/gone; fired bare by the client as a hello
VoltDropConfig.ClientFolder = "VoltDropsLocal" -- where a client parents the bolts it built

VoltDropConfig.Count = 25 -- per map, when the caller names no number
-- A bolt on the road is worth ONE Volt. It is a coin you sweep up by the dozen, not a prize: the value
-- is in the count you finish the lap with, so the number that lands has to be small enough that picking
-- up two feels different from picking up one. Set both to a range (1..3) if you want variety back.
VoltDropConfig.MinVolts = 1
VoltDropConfig.MaxVolts = 1
VoltDropConfig.MaxCount = 300 -- per map, per call
VoltDropConfig.MaxVoltsPerPickup = 100000

-- The bolt mesh is 9.85 studs tall raw, so STUDS = Scale * 9.85 and Scale = studs / 9.85. Karts measure
-- 13 long and 4.5-6.4 tall, so this stands a pickup at 6 studs — a shade over kart height, which is the
-- size that reads as a thing to aim for at racing speed rather than litter on the road.
--   5 studs = 0.51   6 = 0.61   7 = 0.71   8 = 0.81   9 = 0.91
VoltDropConfig.Scale = 0.61
-- Studs between the ground and the bolt's base at rest. Low enough to read as lying on the road rather
-- than hanging as decor, but it must clear BobHeight below or the bob dips the mesh into the tarmac.
VoltDropConfig.Hover = 1.4
VoltDropConfig.Spread = 16 -- max studs either side of the racing line
VoltDropConfig.CollectRadius = 14
VoltDropConfig.ArmTime = 1.2 -- uncollectable for this long after landing, so the pop always plays

-- /volttest: laid out in an arc in front of the caller, just outside CollectRadius so standing still
-- doesn't swallow one — walk in and it's collected like any other.
VoltDropConfig.PreviewDistance = 18
VoltDropConfig.PreviewArc = math.rad(60)

-- Rush ("volt day"): the finale is busier and pays double (see Finale.Rush*). The workspace attribute
-- is the live switch, written either by /voltrush on this server or by a GLOBAL rush -- which is the
-- ordinary event record with `rush` set, so it reaches every server and can name a place to keep
-- stocked for its whole run. The calendar turns the day on by itself on the named dates.
VoltDropConfig.Rush = table.freeze({
	Attr = "VoltRush",
	Count = 20, -- when a global rush names a place, kept alive there per server
	MinVolts = 1,
	MaxVolts = 1,
	DefaultMinutes = 60,
	Weekdays = {} :: { number }, -- 1 = Sunday … 7 = Saturday, UTC
	Dates = {} :: { string }, -- "MM-DD", UTC
})

-- THE FINALE. The closing stretch of a race, and every second of sudden death, lays bolts on the road
-- AHEAD of each driver: the last lap becomes a scramble worth driving instead of a procession behind
-- whoever led at the buzzer. Nothing is laid at the flag -- the whole point is that they arrive when
-- the race is already decided-looking. Laid THICK enough to be a scramble: the per-race cap
-- (Rewards.TrackVoltsPerRace) is what bounds the payout, so the count here only decides how busy the
-- road looks, not how much anyone earns.
VoltDropConfig.Finale = table.freeze({
	Seconds = 30, -- opens this long before the buzzer
	PerRacer = 3, -- laid per human racer, per beat
	Refresh = 3,
	AheadMin = 80, -- studs down the racing line from the driver; far enough that nobody is handed one
	AheadMax = 360,
	Spread = 12, -- studs either side of the line (tighter than a scatter: these have to be drivable)
	MinGap = 26, -- never laid this close to a live bolt, so a pack doesn't stack a pile on one corner
	LiveCap = 45, -- live finale bolts per match, whatever the field size
	Volts = 1,
	OvertimeVolts = 2, -- sudden death pays double: it is the reason to want the tie
	RushLiveCap = 90, -- volt day (rushActive) is a busier finale, NOT a scatter at the start line
	RushVolts = 2,
	Zone = "finale",
})

-- ARMIN'S VOLTS: the training area's own drip. Bolts appear ONE AT A TIME on the spots authored in
-- Workspace.Training.<Folder>, one every Every seconds, until Live spots are holding one. A full
-- area is ~40 Volts lying around; sweeping it takes another couple of minutes, and then the area is
-- bare for the eight it takes to refill. That is the whole earn rate: ~40 Volts per ten minutes of
-- grinding, for one player.
--
-- The drip ticks whether or not anybody is in there -- a rate that only runs while a player is
-- present is farmed by walking out and back in -- and it is a SERVER rate, not a per-player one, so
-- the busier the area the less each person sweeps up: ten trainers share the same 70.
--
-- PerDay is the backstop for someone who camps it across sessions. It is on the profile, so a rejoin
-- does not clear it; past it their bolts pay nothing and stay on the ground for somebody who can
-- still bank them, which is how a spent race allowance already behaves.
VoltDropConfig.Training = table.freeze({
	Zone = "armin",
	Folder = "Armin's Volts", -- under Workspace.Training; every child part is one spot
	Volts = 1,
	Every = 12, -- seconds per bolt
	Live = 40, -- on the ground at once, held down by however many spots are authored
	PerDay = 600, -- Volts one player can bank off these spots in a UTC day
})

-- Written on the PLAYER by RaceVolts: Volts they can still bank off the road this race. The client
-- reads it to hide bolts it can no longer collect -- a maxed-out racer drives a clean track.
VoltDropConfig.LeftAttr = "TrackVoltsLeft"

-- WHERE a drop lands. An anchor place scatters in a ring around a part authored in Studio; a map
-- place follows the racing line of every live map, narrowed to one map when MapName is set. Every
-- map name in MapConfig is a place of its own ("desert"), and `all` is the lot at once.
-- SPOTS BEAT A RING. A ring scatter raycasts for ground and takes whatever it hits, which off the
-- track means roofs, planters and the inside of props -- the lobby floor is furniture, not road. A
-- place naming a Spots folder puts one bolt on each authored marker part instead, and only falls back
-- to its Anchors ring where that folder does not exist (a match server has no lobby).
export type Place = {
	Label: string,
	Spots: string?, -- a folder searched by name under Workspace; every child part is one exact spot
	Tag: string?, -- a CollectionService tag, tried before Anchors; first tagged instance in Workspace wins
	Anchors: { string }?, -- searched by name anywhere under Workspace; part, model or folder
	Radius: number?, -- studs around the anchor
	Count: number?, -- default when the caller names no number
	Maps: boolean?,
	MapName: string?,
	Here: boolean?, -- around the caller; the only place a global event can't use
	Includes: { string }?,
}

VoltDropConfig.Places = {
	lobby = {
		Label = "Lobby",
		Spots = "LobbyVolts",
		Anchors = { "LobbySpawnLocation", "SpawnLocation" },
		Radius = 110,
		Count = 40,
	},
	training = { Label = "Training area", Anchors = { "TrainingSpawn" }, Radius = 150, Count = 40 },
	queue = { Label = "Queue pads", Anchors = { "QUEUE 1", "QueuePads" }, Radius = 70, Count = 30 },
	shop = { Label = "Shops", Anchors = { "SHOP 1", "Shops" }, Radius = 45, Count = 20 },
	wheel = { Label = "Golden wheel", Tag = "WheelStand", Radius = 22, Count = 12 },
	maps = { Label = "Race maps", Maps = true },
	here = { Label = "Around you", Here = true },
	hubs = { Label = "Lobby + training", Includes = { "lobby", "training" } },
	all = { Label = "Everywhere", Includes = { "lobby", "training", "maps" } },
	everything = {
		Label = "Everywhere + every prop",
		Includes = { "lobby", "training", "queue", "shop", "wheel", "maps" },
	},
} :: { [string]: Place }

VoltDropConfig.PlaceAliases = {
	map = "maps", track = "maps", tracks = "maps", race = "maps", races = "maps",
	train = "training", trainingarea = "training",
	me = "here", front = "here",
	hub = "lobby", spawn = "lobby",
	pads = "queue", queues = "queue", pad = "queue",
	shops = "shop", store = "shop", stores = "shop",
	wheels = "wheel", golden = "wheel", goldenwheel = "wheel",
	offtrack = "hubs", indoors = "hubs",
	everywhere = "all", world = "all",
	chaos = "everything", insane = "everything", max = "everything",
}

local COMPOSITE_SEPARATORS = "[%+,&]"

-- "desert" / "Lobby" / "maps" / "lobby+desert" -> canonical key + spec. A composite is resolved into
-- an Includes spec of the parts that named something, so anything that walks Includes (targetsOf,
-- coversMap) handles it without knowing composites exist. nil when the word names nothing.
function VoltDropConfig.place(word: string?): (string?, Place?)
	if not word or word == "" then
		return nil, nil
	end
	if string.find(word, COMPOSITE_SEPARATORS) then
		local keys, labels, seen = {}, {}, {}
		for part in string.gmatch(word, "[^%+,&]+") do
			local key, spec = VoltDropConfig.place((string.gsub(part, "%s", "")))
			if key and spec and not seen[key] then
				seen[key] = true
				table.insert(keys, key)
				table.insert(labels, spec.Label)
			end
		end
		if #keys == 0 then
			return nil, nil
		end
		if #keys == 1 then
			return VoltDropConfig.place(keys[1])
		end
		return table.concat(keys, "+"), { Label = table.concat(labels, " + "), Includes = keys }
	end
	local key = string.lower(word)
	key = VoltDropConfig.PlaceAliases[key] or key
	local spec = VoltDropConfig.Places[key]
	if spec then
		return key, spec
	end
	for _, name in MapConfig.GetAll() do
		if string.lower(name) == key then
			return key, { Label = name, Maps = true, MapName = name }
		end
	end
	return nil, nil
end

-- Does this place scatter around the CALLER anywhere in it? A global event has no caller, so it is
-- the one thing every server cannot reproduce -- and a composite can smuggle it in ("lobby+here").
function VoltDropConfig.usesHere(spec: Place): boolean
	if spec.Here then
		return true
	end
	for _, sub in spec.Includes or {} do
		local _, subSpec = VoltDropConfig.place(sub)
		if subSpec and VoltDropConfig.usesHere(subSpec) then
			return true
		end
	end
	return false
end

-- The places a PICKER offers, in the order it cycles them: the broad ones first, then the corners of
-- the lobby, then one entry per map. `here` is left out -- it needs a caller, so it belongs to the
-- command and not to a button somebody might press for a global event.
function VoltDropConfig.pickerPlaces(): { { key: string, label: string } }
	local out = {}
	local function add(key: string)
		local resolved, spec = VoltDropConfig.place(key)
		if resolved and spec then
			table.insert(out, { key = resolved, label = spec.Label })
		end
	end
	for _, key in { "all", "everything", "hubs", "lobby", "training", "maps", "queue", "shop", "wheel" } do
		add(key)
	end
	for _, name in MapConfig.GetAll() do
		add(string.lower(name))
	end
	return out
end

-- Every place word a command will accept, for help text.
function VoltDropConfig.placeNames(): { string }
	local out = {}
	for key in VoltDropConfig.Places do
		table.insert(out, key)
	end
	for _, name in MapConfig.GetAll() do
		table.insert(out, string.lower(name))
	end
	table.sort(out)
	return out
end

-- The GLOBAL drop: one admin arms it and EVERY live server scatters the named place, restocking it
-- until the clock runs out. Broadcast reaches the servers running now; the store is what a server
-- booted mid-event reads, so a fresh server joins an event already in progress instead of sitting
-- the rest of it out.
VoltDropConfig.Event = table.freeze({
	Topic = "VoltDropEvent",
	Store = "VoltDropEvent",
	Key = "Active",
	-- Workspace attributes, so a client (the admin panel) can see the event without a remote of its
	-- own: the running place and when it ends, both absent when nothing is on.
	Attr = "VoltEvent",
	EndsAttr = "VoltEventEnds",
	DefaultMinutes = 15,
	MaxMinutes = 12 * 60,
	Count = 25, -- kept alive per place, per server
	MinVolts = 1,
	MaxVolts = 1,
	Tick = 10, -- housekeeping period
	Refresh = 60, -- restock a place this often
	PollSeconds = 120, -- re-read the store; Broadcast is the fast path, this is the safety net
})

-- Client animation. The pop is what sells a drop landing: a pickup grows from nothing, overshoots,
-- and settles, then spins and bobs forever.
VoltDropConfig.SpinSpeed = 2.2 -- radians/sec
VoltDropConfig.BobHeight = 0.7 -- must stay under Hover, or the bob sinks the mesh through the road
VoltDropConfig.BobSpeed = 2.4
VoltDropConfig.PopTime = 0.45
VoltDropConfig.PopOvershoot = 1.2
-- Taken: the bolt is KICKED up rather than sliding away — it snaps open, spins hard, and is gone. The
-- rise decelerates and the fade runs late, so the last thing seen is a bright flash at head height.
VoltDropConfig.CollectTime = 0.42
VoltDropConfig.CollectRise = 7 -- studs; scaled to the bolt, not to the kart
VoltDropConfig.CollectPop = 1.55 -- peak size, as a multiple of the resting one
VoltDropConfig.CollectPopAt = 0.28 -- fraction of CollectTime spent opening before it collapses
VoltDropConfig.CollectSpin = 22 -- radians over the whole collect
VoltDropConfig.CollectFadeAt = 0.45 -- fraction after which it starts going transparent
-- Studs past which a pickup stops being animated and is parked at rest size. Wide enough to cover the
-- stretch of lap actually on screen — a short range showed the parked ones snapping to life as you
-- closed on them. The cost is two writes per pickup per frame, which 300 of them do not notice.
VoltDropConfig.RenderRange = 1200
VoltDropConfig.MaxHighlights = 12 -- Roblox renders ~31 Highlights total; the nearest few carry the glow

VoltDropConfig.CollectSound = "Coin"

-- True when the rush event should be running: the live switch, else today's date.
function VoltDropConfig.rushActive(): boolean
	local flag = workspace:GetAttribute(VoltDropConfig.Rush.Attr)
	if type(flag) == "boolean" then
		return flag
	end
	local now = os.date("!*t")
	for _, day in VoltDropConfig.Rush.Weekdays do
		if day == now.wday then
			return true
		end
	end
	local today = string.format("%02d-%02d", now.month, now.day)
	for _, date in VoltDropConfig.Rush.Dates do
		if date == today then
			return true
		end
	end
	return false
end

return VoltDropConfig
