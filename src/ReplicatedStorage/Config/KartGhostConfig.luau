--!strict
--@title: KartGhostConfig
--[[@description:
	Situational ghosting (KartGhostService): a kart in a state where contact only griefs or desyncs collides
	with nobody. It still draws solid. Shared so the client's contact skip reads the same names.
]]

local KartGhostConfig = {}

-- Workspace attribute override: unset falls through to Enabled, set wins (flip it live in Studio).
KartGhostConfig.Attr = "KartGhost"
KartGhostConfig.Enabled = true

KartGhostConfig.GhostedAttr = "Ghosted"
KartGhostConfig.ReasonAttr = "GhostReason"

KartGhostConfig.EvalInterval = 0.2

-- After a respawn, rescue or unstuck: ghosted until back up to speed, or this long at most.
KartGhostConfig.RejoinSpeed = 70
KartGhostConfig.RejoinMaxSeconds = 4
-- A jump this far past what the kart could drive in one evaluation is a teleport (a bot respawn stamps nothing).
KartGhostConfig.TeleportStuds = 25

-- Same test as the navigation arrows: travel against the road tangent, above a crawl.
KartGhostConfig.WrongWayDot = -0.3
KartGhostConfig.WrongWayMinSpeed = 8
KartGhostConfig.WrongWaySeconds = 1

-- A human whose newest pose is older than this is lagging: nobody should hit where they used to be.
KartGhostConfig.StalePoseSeconds = 0.6

-- After a roll hands control back: untouchable this long, so the kart that just rolled can't be re-hit at once.
KartGhostConfig.HitGhostSeconds = 1.5
-- After any damaging kart hit: the victim is ghosted this long so the pair separates instead of sticking.
KartGhostConfig.BumpGhostSeconds = 0.75

function KartGhostConfig.enabled(): boolean
	local attr = workspace:GetAttribute(KartGhostConfig.Attr)
	if typeof(attr) == "boolean" then
		return attr
	end
	return KartGhostConfig.Enabled
end

return KartGhostConfig
