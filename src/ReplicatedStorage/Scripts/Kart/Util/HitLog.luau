--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: HitLog
--[[@description:
	One deduped line per thing the kart actually hits -- wall, prop or another kart -- for answering
	"what did I just run into". Prints the blocker's full path plus the three fields that identify a
	ghost (collision group, anchored, transparency) and red-outlines it in the world.
	Armed by the Workspace attribute Kart_COLLIDE_LOG (admin panel > Kart > Collision Debug).
]]

local LiveAttr = require(script.Parent.LiveAttr)
local SimViz = require(script.Parent.Parent.Sim.Wall.SimViz)

local HitLog = {}

-- Deliberately NOT behind DebugFlags: every other trace needs LogVerbose as well, which is a
-- server-wide switch nobody wants to flip on a live server just to find one invisible wall. This one
-- is armed on the admin's own client and prints on it alone.
HitLog.FLAG_ATTR = "Kart_COLLIDE_LOG"

-- Sliding along one wall re-hits it every tick, and a kart resting against another kart re-contacts
-- it for as long as they touch. Without this the one line worth reading scrolls away inside a few
-- hundred identical ones. Weak keys: an entry costs nothing once the part is gone.
local REPEAT_AFTER = 1.5
local lastAt: { [Instance]: number } = (setmetatable({}, { __mode = "k" }) :: any)

function HitLog.report(kind: string, hit: Instance?, detail: string?)
	if not hit or not LiveAttr.bool(HitLog.FLAG_ATTR, false) then
		return
	end
	local now = os.clock()
	local prev = lastAt[hit]
	if prev and now - prev < REPEAT_AFTER then
		return
	end
	lastAt[hit] = now

	local part = if hit:IsA("BasePart") then hit :: BasePart else nil
	print(string.format(
		"[HIT] %s  %s (%s)  group=%s anchored=%s transparency=%s%s",
		kind,
		hit:GetFullName(),
		hit.ClassName,
		if part then part.CollisionGroup else "n/a",
		if part then tostring(part.Anchored) else "n/a",
		if part then string.format("%.2f", part.Transparency) else "n/a",
		if detail then "  " .. detail else ""
	))

	-- markPart is own-kart-only (SimViz.setActive), so the bot sim running server-side can call
	-- through here without adorning anything for everyone.
	local marked = part
	if not marked and hit:IsA("Model") then
		local model = hit :: Model
		local body = model:FindFirstChild("Body")
		marked = model.PrimaryPart or (if body and body:IsA("BasePart") then body else nil)
	end
	if marked then
		SimViz.markPart(marked, SimViz.WALL)
	end
end

return HitLog
