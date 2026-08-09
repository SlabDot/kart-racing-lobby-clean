--!strict
--@title: VoltDropConfig
--[[@description:
	Volts lying on the track: how many, how much they pay, how they look picking up. Shared —
	VoltDropService places and pays them, VoltPickupController animates them.
]]

local VoltDropConfig = {}

-- Under ReplicatedStorage.Assets.Templates. VoltVfx is the bolt WITH its sparkle emitters; the older
-- plain "VoltPickup" is still there and is a one-word rollback.
VoltDropConfig.Template = "VoltVfx"
VoltDropConfig.Tag = "VoltPickup"
VoltDropConfig.LooseFolder = "VoltDrops" -- workspace holder for drops made off a map (lobby / training)

VoltDropConfig.ValueAttr = "Volts"
VoltDropConfig.LayerAttr = "MatchId" -- "" = anyone; else only karts racing that match
VoltDropConfig.ClaimedAttr = "CollectedBy" -- userId, written the instant it's paid out

VoltDropConfig.Count = 40 -- per map, when the caller names no number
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

-- Rush ("volt day"): every race starts with the track scattered. The workspace attribute is the
-- live switch (/voltrush writes it); the calendar turns it on by itself on the named days.
VoltDropConfig.Rush = table.freeze({
	Attr = "VoltRush",
	Count = 30,
	MinVolts = 1,
	MaxVolts = 1,
	Weekdays = {} :: { number }, -- 1 = Sunday … 7 = Saturday, UTC
	Dates = {} :: { string }, -- "MM-DD", UTC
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
