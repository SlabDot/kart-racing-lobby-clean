--!strict
--@title: RentalBadge
--[[@description:
	The picker's own loan clock, put on any surface that has to say "this ability is TIMED": the
	backpack grid, the item card, a wheel's drop table. One piece of art (GridSelector.loanBadge, which
	the race HUD already borrows), so a rental reads the same everywhere it is shown.

	The number here is a DURATION, not a countdown -- a token in the backpack has not started running.
	A spare copy has no clock to run at all, so it wears the same badge reading PERM: the pair is what
	tells a rental from a permanent unlock at a glance.
]]

local Controllers = script:FindFirstAncestor("Controllers")
local GridSelector = require(Controllers:WaitForChild("Menu"):WaitForChild("GridSelector"))

local RentalBadge = {}

local NAME = "RentalBadge"
local CORNERS = {
	Right = { anchor = Vector2.new(1, 0), pos = UDim2.fromScale(1, 0) },
	Left = { anchor = Vector2.new(0, 0), pos = UDim2.fromScale(0, 0) },
}
-- Over the icon it sits on and over a spray viewport, which draws at the host's own layer.
local ORDER = 12

-- A length in seconds, or the word a grant with no clock wears. nil is "not a grant": no badge.
export type Clock = number | string
export type Side = "Left" | "Right"

RentalBadge.PERM = "Perm"

-- mm:ss, the shape the authored label ships: "15:00", "30:00", "60:00". A word passes straight through.
function RentalBadge.text(clock: Clock): string
	if type(clock) ~= "number" then
		return clock :: string
	end
	local left = math.max(0, math.floor(clock))
	return string.format("%02d:%02d", left // 60, left % 60)
end

local function dress(badge: GuiObject, clock: Clock?)
	badge.Visible = clock ~= nil
	if not clock then
		return
	end
	local label = badge:FindFirstChild("Completed", true)
	if label and label:IsA("TextLabel") then
		label.Text = RentalBadge.text(clock)
		label.Visible = true
	end
end

-- Dress `host` (an icon slot) with the clock, or take it away with no clock. Idempotent: a reused
-- tile re-dresses the badge it already has rather than stacking a second one.
function RentalBadge.apply(host: GuiObject, clock: Clock?, side: Side?)
	local badge = host:FindFirstChild(NAME) :: GuiObject?
	if not clock then
		if badge then
			badge.Visible = false
		end
		return
	end
	if not badge then
		local made = GridSelector.loanBadge()
		if not made then
			return -- the picker never bound; a missing clock is better than a missing card
		end
		made.Name = NAME
		made.ZIndex = ORDER
		for _, d in made:GetDescendants() do
			if d:IsA("GuiObject") then
				d.ZIndex = ORDER + 1
			end
		end
		made.Parent = host
		badge = made
	end
	local corner = CORNERS[side or "Right"]
	badge.AnchorPoint = corner.anchor
	badge.Position = corner.pos
	dress(badge :: GuiObject, clock)
end

return RentalBadge
