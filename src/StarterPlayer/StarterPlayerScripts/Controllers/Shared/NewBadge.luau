--!nonstrict
--@title: NewBadge
--[[@description:
	Puts an unread COUNT on any GuiObject, using the lobby hotbar's own authored `Notification` badge as
	the art. No look is invented here: the template is CLONED off BottomHotbar at runtime, so retinting
	the hotbar badge in Studio retints every badge in the game with it.

	Mounting is idempotent — a caller can re-mount on every refresh and gets the same setter back.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UI = require(script.Parent:WaitForChild("UI"))
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))
local Log = require(ReplicatedStorage.Scripts.Log)

local NewBadge = {}

-- Named apart from the authored `Notification` so a host that later ships its own badge keeps both
-- distinguishable, and so mount() can find what it made last time.
local MOUNT_NAME = "NewDot"

-- Above the tile's own click layer (GarageTiles parents a Hit button at 30) and above any authored
-- chrome; a badge that renders under the thing it is marking is invisible.
local Z = 60

-- Fraction of the host's SHORT edge, then clamped to a pixel range. The two host shapes are far apart
-- — a mode tab is ~65px on its short edge, a rail tile ~150 — so no single fraction reads right on
-- both: tuned for the tile it vanishes on the button, tuned for the button it swallows the tile.
--
-- So the FRACTION serves the small hosts (buttons land near 29px) and the CLAMP serves the large ones
-- (tiles run past the ceiling and sit at 30). Both end up about the size of the hotbar badge the
-- player already knows, which is the point — one badge size across the screen, not three.
local SIZE = 0.45
local MIN_PX, MAX_PX = 18, 30

-- Matches the hotbar's own cap so one number never reads two ways across the screen.
local MAX_SHOWN = 9

local template: GuiObject? = nil
local searched = false
local warnedNoArt = false

-- The hotbar buttons all carry the same badge; whichever resolves first is the art.
local function findTemplate(): GuiObject?
	if searched then
		return template
	end
	local hotbar = UI.get("BottomHotbar")
	if not hotbar then
		return nil -- the authored batch may not have landed yet; stay unsearched and retry next call
	end
	searched = true
	for _, button in hotbar:GetChildren() do
		local badge = button:FindFirstChild("Notification")
		if badge and badge:IsA("GuiObject") then
			template = badge:Clone()
			Log.printf("[NewDots] badge art cloned from %s", badge:GetFullName())
			break
		end
	end
	if not template then
		warn("[NewBadge] no Notification badge on the hotbar to clone — unread badges are off")
	end
	return template
end

local function raise(node: Instance)
	if node:IsA("GuiObject") then
		node.ZIndex = Z
	end
	for _, child in node:GetChildren() do
		raise(child)
	end
end

-- The hotbar's own geometry only makes sense against the hotbar's own button: it is a fraction of the
-- host in BOTH axes at a hand-placed offset, which on a square button is a corner badge and on any
-- other shape is a stretched blob in the wrong place.
--
-- So the CLONE is re-pinned: round, sized off whichever edge is SHORTER (a tall tile must not get a
-- badge scaled to its height), clamped to a sane pixel range, and centred on the host's top-right
-- corner so it half-overhangs the way the authored one does. The hotbar's own badge is never touched —
-- this only ever runs on a copy.
local function pinToCorner(badge: GuiObject, host: GuiObject, y: number)
	badge.Size = UDim2.fromScale(SIZE, SIZE)
	badge.AnchorPoint = Vector2.new(0.5, 0.5)
	badge.Position = UDim2.fromScale(1, y)

	local ratio = Instance.new("UIAspectRatioConstraint")
	ratio.AspectRatio = 1
	ratio.Parent = badge

	local limit = Instance.new("UISizeConstraint")
	limit.MinSize = Vector2.new(MIN_PX, MIN_PX)
	limit.MaxSize = Vector2.new(MAX_PX, MAX_PX)
	limit.Parent = badge

	-- Which edge is short depends on the host, and the host has no size until it has been laid out —
	-- so this follows AbsoluteSize rather than being decided once at mount.
	local function fit()
		local size = host.AbsoluteSize
		if size.X <= 0 or size.Y <= 0 then
			return
		end
		ratio.DominantAxis = if size.Y > size.X then Enum.DominantAxis.Width else Enum.DominantAxis.Height
	end
	fit()
	host:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit)
end

-- Returns a setter taking the unread COUNT, or nil when there is no art to mount (never a stub: a
-- caller that gets nil can say so once rather than silently doing nothing forever).
--
-- `y` is where on the host's RIGHT edge the badge centres, 0 being the top corner. A rail slot passes a
-- lower value: on a tall tile the corner badge floats off in empty space above the art, while a hotbar-
-- sized button has no room to drop it at all.
function NewBadge.mount(host: GuiObject?, y: number?): ((number) -> ())?
	if not host then
		return nil
	end
	local pinY = y or 0
	local badge = host:FindFirstChild(MOUNT_NAME) :: GuiObject?
	local amount: TextLabel? = nil
	if badge then
		badge.Position = UDim2.fromScale(1, pinY) -- a re-mount may ask for a different drop
	end
	if not badge then
		local art = findTemplate()
		if not art then
			-- Every host asks on every refresh, so the miss is said once: it is one condition (no art
			-- yet), not one problem per caller.
			if not warnedNoArt then
				warnedNoArt = true
				Log.printf("[NewDots] mount FAILED — no badge art yet (first miss: %s)", host:GetFullName())
			end
			return nil
		end
		badge = art:Clone()
		badge.Name = MOUNT_NAME
		badge.Visible = false
		badge.Active = false -- never sink a click: it sits over the button it is marking
		pinToCorner(badge, host, pinY)
		raise(badge)
		badge.Parent = host
	end
	local found = badge:FindFirstChild("Amount")
	amount = if found and found:IsA("TextLabel") then found else nil

	local shown = -1
	return function(count: number)
		count = math.max(0, math.floor(count))
		if count == shown then
			return
		end
		local was = shown
		shown = count
		if amount then
			amount.Text = if count > MAX_SHOWN then `{MAX_SHOWN}+` else tostring(count)
		end
		if count == 0 then
			badge.Visible = false
			return
		end
		-- popping from nothing is the ARRIVAL; a count that climbs while already on screen punches
		-- instead, or re-popping would read as the badge leaving and coming back.
		badge.Visible = true
		if was <= 0 then
			UIAnim.punch(badge, 1.35)
		elseif count > was then
			UIAnim.punch(badge, 1.2)
		end
	end
end

return NewBadge
