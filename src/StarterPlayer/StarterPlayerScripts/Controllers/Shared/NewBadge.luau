--!nonstrict
--@title: NewBadge
--[[@description:
	Marks any GuiObject as unread, using the lobby hotbar's own authored `Notification` badge as the art.
	No look is invented here: the template is CLONED off BottomHotbar at runtime, so retinting the hotbar
	badge in Studio retints every badge in the game with it.

	The mark is always "!", never a count — a badge exists to say "something in here is new", and a
	number on it invites reading it as a quantity nobody can act on.

	Mounting is idempotent — a caller can re-mount on every refresh and gets the same setter back.
]]

local UI = require(script.Parent:WaitForChild("UI"))
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))
local InputMode = require(script.Parent:WaitForChild("InputMode"))

local NewBadge = {}

-- Named apart from the authored `Notification` so a host that later ships its own badge keeps both
-- distinguishable, and so mount() can find what it made last time.
local MOUNT_NAME = "NewDot"

-- Above the tile's own click layer (GarageTiles parents a Hit button at 30) and above any authored
-- chrome; a badge that renders under the thing it is marking is invisible.
local Z = 60

-- Fraction of the host's SHORT edge, then clamped to a pixel range so the badge stays about one size
-- across a screen holding hosts as different as a 150px tile and a 25px tab.
--
-- CEIL is what makes the floor safe. The garage's rail buttons are wide and only ~25px tall, so a pixel
-- MINIMUM alone put a badge across two thirds of the button — the clamp has to lose to the host when the
-- host is the smaller of the two.
local SIZE = 0.45
local MIN_PX, MAX_PX = 14, 30
local CEIL = 0.5

-- A phone's hosts are physically smaller while the badge is not, so the desktop numbers cover a third of
-- a card and read as art rather than as a mark. Hardware, not the live input mode: a phone with a
-- keyboard paired is still a phone-sized screen.
local TOUCH_SIZE = 0.2
local TOUCH_MIN_PX, TOUCH_MAX_PX = 8, 14
local TOUCH_CEIL = 0.42

-- What an AUTHORED badge (the hotbar's, a tile that ships its own `Notification`) is multiplied by on a
-- phone. Those are drawn against a desktop button and cannot be re-pinned the way a clone can, so the
-- only honest knob is a resting scale.
local TOUCH_AUTHORED = 0.45

local MARK = "!"

local template: GuiObject? = nil
local searched = false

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
			-- The hotbar shrinks its own badge on phones through a UIScale; cloning that would shrink an
			-- already phone-sized tile badge a second time, and carry its animation state with it.
			local scale = template:FindFirstChildOfClass("UIScale")
			if scale then
				scale:Destroy()
			end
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
-- So the CLONE is re-pinned: square, sized in PIXELS off whichever edge of the host is shorter, and
-- centred on the host's top-right corner so it half-overhangs the way the authored one does. The hotbar's
-- own badge is never touched — this only ever runs on a copy.
--
-- Pixels rather than a scale plus an aspect/size constraint pair: the constraints fought each other on a
-- short wide host, where the minimum won and produced a badge taller than half the button.
local function pinToCorner(badge: GuiObject, host: GuiObject, y: number)
	local touch = InputMode.isTouchDevice()
	local fraction = if touch then TOUCH_SIZE else SIZE
	local minPx = if touch then TOUCH_MIN_PX else MIN_PX
	local maxPx = if touch then TOUCH_MAX_PX else MAX_PX
	local ceil = if touch then TOUCH_CEIL else CEIL

	badge.AnchorPoint = Vector2.new(0.5, 0.5)
	badge.Position = UDim2.fromScale(1, y)

	-- The host has no size until it has been laid out, so this follows AbsoluteSize rather than being
	-- decided once at mount.
	local function fit()
		local size = host.AbsoluteSize
		local short = math.min(size.X, size.Y)
		if short <= 0 then
			return
		end
		local px = math.min(math.clamp(short * fraction, minPx, maxPx), short * ceil)
		badge.Size = UDim2.fromOffset(math.round(px), math.round(px))
	end
	fit()
	host:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit)
end

-- Bring an AUTHORED badge down to phone size, and put the mark in it. Held on the UIScale's `_hudBase`
-- rather than on Scale, because UIAnim's popIn/punch compose against that attribute — writing Scale
-- directly would be thrown away by the first arrival animation.
-- No-op off touch hardware, so a caller can call it unconditionally.
function NewBadge.fitAuthored(frame: GuiObject?)
	if not frame then
		return
	end
	local label = frame:FindFirstChild("Amount")
	if label and label:IsA("TextLabel") then
		label.Text = MARK
	end
	if not InputMode.isTouchDevice() then
		return
	end
	local scale = frame:FindFirstChildOfClass("UIScale")
	if not scale then
		scale = Instance.new("UIScale")
		scale.Parent = frame
	end
	scale:SetAttribute("_hudBase", TOUCH_AUTHORED)
	local mult = scale:GetAttribute("_uiAnimMult")
	scale.Scale = TOUCH_AUTHORED * (if type(mult) == "number" then mult else 1)
end

-- Returns a setter taking the unread COUNT — which only decides whether the mark is up, and whether an
-- arrival punches it — or nil when there is no art to mount (never a stub: a caller that gets nil can
-- say so once rather than silently doing nothing forever).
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
	if amount then
		amount.Text = MARK
	end

	local shown = -1
	return function(count: number)
		count = math.max(0, math.floor(count))
		if count == shown then
			return
		end
		local was = shown
		shown = count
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
