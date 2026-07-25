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

export type GripStyle = "ATV" | "SteeringWheel" | "Truck"

local DriverActionConfig = {}

DriverActionConfig.DefaultGripStyle = "SteeringWheel" :: GripStyle

-- Only the exceptions need listing; everything else falls back to DefaultGripStyle.
DriverActionConfig.GripStyleByKart = {
	Kart1 = "ATV", -- off-road ATV / handlebars
	Kart4 = "Truck", -- V8 truck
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

export type HoldWindow = { from: number, to: number, throwAt: number, release: number }

-- Idle-hold window (s into the clip): the "prop in hand, arm up" segment.
--   from/to  — the LOOP. Keep it TIGHT. The rewind at `to` is a hard cut with no blend, so the
--              wider the window the bigger the pose jump, and the arm visibly twitches once per
--              cycle. A near-static sub-segment reads as a held pose.
--   throwAt  — where release() jumps to: the frame the throw swing actually starts. Separate from
--              `to` because they are different things — the loop wants to be short and the swing
--              starts late, and folding them into one field launched the prop mid-raise.
--   release  — how long the swing runs past `throwAt` before the hand lets go; the prop launches then.
DriverActionConfig.HoldWindow = {
	OverhandThrow = { from = 1.45, to = 1.75, throwAt = 2.2, release = 0.2 },
} :: { [string]: HoldWindow }

function DriverActionConfig.holdWindowFor(action: string): HoldWindow?
	return DriverActionConfig.HoldWindow[action]
end

function DriverActionConfig.releaseFor(action: string): number
	local w = DriverActionConfig.HoldWindow[action]
	return if w then w.release else 0
end

function DriverActionConfig.gripStyleFor(kartId: string): GripStyle
	return DriverActionConfig.GripStyleByKart[kartId] or DriverActionConfig.DefaultGripStyle
end

-- The clip id for an action on a kart's grip style, or nil if unauthored for that style.
function DriverActionConfig.animIdFor(kartId: string, action: string): string?
	local byStyle = DriverActionConfig.Actions[action]
	return byStyle and byStyle[DriverActionConfig.gripStyleFor(kartId)]
end

return DriverActionConfig
