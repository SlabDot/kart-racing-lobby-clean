--!strict
--@title: PlayerCard
--[[@description:
	The shared player cell used by the queue pad screens + the training board.

	The look is AUTHORED, in two shapes fillAuthored() paints interchangeably: the queue screen's
	card (Main.PlayerHeadshot + Level / Streak / Platform badges + a Shine) and the older training
	board prefab (two Streak-shaped badges plus a device badge grafted on from the level badge's own
	plate, which template() does when it captures it). Callers supply level/streak/device (server
	from DataService / the DeviceType attr), so this stays usable on both server and client.
]]

local PlayerCard = {}

export type Info = {
	userId: number,
	displayName: string?,
	level: number?,
	streak: number?,
	device: string?, -- "pc" | "mobile" | "console"
}

-- Authored art for the three devices, keyed by the DeviceType attribute DeviceService stamps.
PlayerCard.DEVICE_ICON = {
	pc = "rbxassetid://81498619165487",
	mobile = "rbxassetid://112596074443967",
	console = "rbxassetid://115619160026226",
} :: { [string]: string }

-- The win-streak flame the count sits inside. Third-party art, not one of ours — if it ever
-- moderates out, this is the one place to repoint.
PlayerCard.STREAK_ICON = "rbxassetid://133944058361242"

-- What the headshot shows for a slot nobody is standing on.
PlayerCard.EMPTY_ICON = "rbxassetid://83364699793865"

local function avatarUrl(userId: number): string
	return "rbxthumb://type=AvatarHeadShot&id=" .. userId .. "&w=150&h=150"
end

-- The authored prefab lives on the training board, which is the surface it was drawn for. Both
-- surfaces clone it from here so they can't drift into two cards that nearly match; moving the art
-- means changing these two names and nothing else.
local TEMPLATE_ANCHOR, TEMPLATE_GUI, TEMPLATE_NAME = "TpTraining", "TrainingDisplay", "CardTemplate"
-- Top-right, mirroring the level badge's bottom-left corner.
local DEVICE_POS = UDim2.fromScale(0.814, 0.13)
-- The pc art carries its own frame, so the badge plate behind it reads as a second border.
local PLATELESS_DEVICE: { [string]: boolean } = { pc = true }

local template: Frame? = nil
local captured = false

local function pathTo(root: Instance?, ...: string): any
	local node: any = root
	for _, name in { ... } do
		if not node then
			return nil
		end
		node = node:FindFirstChild(name)
	end
	return node
end

-- Both badges are authored as "Streak"; the one carrying a flame Icon is the win streak and the
-- other is the level. Told apart by shape rather than by order, so re-ordering them in Studio
-- doesn't swap what they show.
local function badgeKind(badge: Instance): string?
	if badge.Name ~= "Streak" or not badge:IsA("GuiObject") then
		return nil
	end
	return if pathTo(badge, "Text", "Icon") then "streak" else "level"
end

-- The device badge is the level badge's plate with its number swapped for the device art, so it
-- carries the authored background + stroke instead of a code-drawn lozenge beside them.
local function addDeviceBadge(card: Frame)
	if card:FindFirstChild("Device") then
		return -- authored one wins
	end
	local plate: GuiObject? = nil
	for _, child in card:GetChildren() do
		if badgeKind(child) == "level" then
			plate = child :: GuiObject
			break
		end
	end
	if not plate then
		return
	end
	local badge = (plate :: GuiObject):Clone()
	badge.Name = "Device"
	badge.Position = DEVICE_POS
	local text = badge:FindFirstChild("Text")
	if text then
		text:Destroy()
	end
	local icon = Instance.new("ImageLabel")
	icon.Name = "Icon"
	icon.AnchorPoint = Vector2.new(0.5, 0.5)
	icon.Position = UDim2.fromScale(0.5, 0.5)
	icon.Size = UDim2.fromScale(1, 1)
	icon.BackgroundTransparency = 1
	icon.ScaleType = Enum.ScaleType.Fit -- the plate is a wide pill; the glyphs are square
	icon.Parent = badge
	badge.Parent = card
end

-- A clone-able copy of the authored card, or nil if the prefab isn't in the place. Captured once:
-- the in-world original is an example to style against, so it's taken out of the row it sits in.
function PlayerCard.template(): Frame?
	if captured then
		return template
	end
	captured = true
	local anchor = workspace:FindFirstChild(TEMPLATE_ANCHOR, true)
	local gui = anchor and anchor:FindFirstChild(TEMPLATE_GUI, true)
	local found = gui and gui:FindFirstChild(TEMPLATE_NAME, true)
	if found and found:IsA("Frame") then
		template = found:Clone()
		addDeviceBadge(template :: Frame)
		found:Destroy()
	end
	return template
end

-- Authored numbers are drawn twice (docs: shadow twins), so every label under the holder gets it.
local function setNumber(holder: Instance?, value: number?)
	if not holder then
		return
	end
	for _, label in holder:GetChildren() do
		if label:IsA("TextLabel") then
			label.Text = tostring(value or 0)
		end
	end
end

-- Two-state authored art: the widget ships both looks as UIGradients named Full/Empty and the code
-- picks one (docs/ui — two-state art). Anything drawn with a single gradient is left alone.
function PlayerCard.setTwoState(node: Instance?, occupied: boolean)
	local full = node and node:FindFirstChild("Full")
	local empty = node and node:FindFirstChild("Empty")
	if full and full:IsA("UIGradient") and empty and empty:IsA("UIGradient") then
		full.Enabled = occupied
		empty.Enabled = not occupied
	end
end

-- Paint an authored card; nil/empty info renders the empty state.
function PlayerCard.fillAuthored(card: Frame, info: Info?)
	local occupied = info ~= nil and info.userId ~= 0
	local level = if occupied then tonumber((info :: Info).level) else nil
	local streak = if occupied then tonumber((info :: Info).streak) else nil
	local device = if occupied then (info :: Info).device else nil
	local art = if device then PlayerCard.DEVICE_ICON[device] else nil

	local head = pathTo(card, "Main", "PlayerHeadshot")
	if head and head:IsA("ImageLabel") then
		head.Image = if occupied then avatarUrl((info :: Info).userId) else PlayerCard.EMPTY_ICON
	end

	for _, child in card:GetChildren() do
		local kind = badgeKind(child)
		if kind and child:IsA("GuiObject") then
			local value = if kind == "streak" then streak else level
			child.Visible = (value or 0) > 0
			setNumber(pathTo(child, "Text", "Number"), value)
		elseif child.Name == "Level" and child:IsA("GuiObject") then
			child.Visible = (level or 0) > 0
			setNumber(pathTo(child, "Level"), level)
		elseif child.Name == "Platform" and child:IsA("GuiObject") then
			child.Visible = art ~= nil
			local icon = child:FindFirstChild("Icon")
			if art and icon and icon:IsA("ImageLabel") then
				icon.Image = art
			end
		elseif child.Name == "Device" and child:IsA("GuiObject") then
			child.Visible = art ~= nil
			local icon = child:FindFirstChild("Icon", true)
			if art and icon and icon:IsA("ImageLabel") then
				icon.Image = art
			end
			local plate = child:FindFirstChild("Bg")
			if plate and plate:IsA("GuiObject") then
				plate.Visible = art ~= nil and not PLATELESS_DEVICE[device :: string]
			end
		elseif child.Name == "Shine" then
			PlayerCard.setTwoState(child, occupied)
		end
	end
end

return PlayerCard
