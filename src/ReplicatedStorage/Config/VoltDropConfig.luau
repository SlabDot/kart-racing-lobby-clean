--!strict
--@title: VoltDropConfig
--[[@description:
	Volts lying on the track: how many, how much they pay, how they look picking up. Shared —
	VoltDropService places and pays them, VoltPickupController animates them.
]]

local VoltDropConfig = {}

VoltDropConfig.Template = "VoltPickup" -- under ReplicatedStorage.Assets.Templates
VoltDropConfig.Tag = "VoltPickup"
VoltDropConfig.LooseFolder = "VoltDrops" -- workspace holder for drops made off a map (lobby / training)

VoltDropConfig.ValueAttr = "Volts"
VoltDropConfig.LayerAttr = "MatchId" -- "" = anyone; else only karts racing that match
VoltDropConfig.ClaimedAttr = "CollectedBy" -- userId, written the instant it's paid out

VoltDropConfig.Count = 40 -- per map, when the caller names no number
VoltDropConfig.MinVolts = 15
VoltDropConfig.MaxVolts = 150
VoltDropConfig.MaxCount = 300 -- per map, per call
VoltDropConfig.MaxVoltsPerPickup = 100000

VoltDropConfig.Scale = 0.45 -- the bolt mesh is ~10 studs tall raw; this reads next to a kart
VoltDropConfig.Hover = 5 -- studs between the ground and the bolt's base
VoltDropConfig.Spread = 16 -- max studs either side of the racing line
VoltDropConfig.CollectRadius = 14
VoltDropConfig.ArmTime = 1.2 -- uncollectable for this long after landing, so the pop always plays

-- /volttest: hung in an arc in front of the caller, just outside CollectRadius so standing still
-- doesn't swallow one — walk in and it's collected like any other.
VoltDropConfig.PreviewDistance = 18
VoltDropConfig.PreviewArc = math.rad(60)
VoltDropConfig.PreviewHeight = 2 -- studs above the anchor (kart body / character centre)

-- Rush ("volt day"): every race starts with the track scattered. The workspace attribute is the
-- live switch (/voltrush writes it); the calendar turns it on by itself on the named days.
VoltDropConfig.Rush = table.freeze({
	Attr = "VoltRush",
	Count = 30,
	MinVolts = 10,
	MaxVolts = 80,
	Weekdays = {} :: { number }, -- 1 = Sunday … 7 = Saturday, UTC
	Dates = {} :: { string }, -- "MM-DD", UTC
})

-- Client animation. The pop is what sells a drop landing: a pickup grows from nothing, overshoots,
-- and settles, then spins and bobs forever.
VoltDropConfig.SpinSpeed = 2.2 -- radians/sec
VoltDropConfig.BobHeight = 0.9
VoltDropConfig.BobSpeed = 2.4
VoltDropConfig.PopTime = 0.45
VoltDropConfig.PopOvershoot = 1.2
VoltDropConfig.CollectTime = 0.3 -- shrink + rise as it's taken
VoltDropConfig.CollectRise = 6
VoltDropConfig.RenderRange = 400 -- studs past which a pickup stops being animated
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
