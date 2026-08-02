--!strict
--@title: PlayerCard
--[[@description:
	The shared player cell used by the queue pad screens + the training board.

	The look is AUTHORED: one prefab on the training board's SurfaceGui (CardTemplate — headshot,
	a level badge and a win-streak badge), captured by template() and cloned per cell, with the
	device badge grafted on from the level badge's own plate. fillAuthored() paints a clone.

	build()/fill() are the code-drawn fallback for when that prefab is missing — avatar, nameplate
	row and a flame, styled to approximate it. Callers supply level/streak/device (server from
	DataService / the DeviceType attr), so this stays usable on both server and client.
]]

local PlayerCard = {}

export type Refs = {
	holder: Frame,
	avatar: ImageLabel,
	name: TextLabel,
	level: TextLabel,
	device: TextLabel,
	flame: TextLabel,
}

export type Info = {
	userId: number,
	displayName: string?,
	level: number?,
	streak: number?,
	device: string?, -- "pc" | "mobile" | "console"
}

export type Props = {
	position: UDim2?,
	size: UDim2?,
	anchorPoint: Vector2?,
	accent: Color3?,
}

local EMPTY_BG = Color3.fromRGB(18, 22, 34)
local FILLED_BG = Color3.fromRGB(26, 32, 50)
local ACCENT = Color3.fromRGB(120, 90, 255)

local DEVICE_GLYPH: { [string]: string } = {
	pc = "🖥",
	mobile = "📱",
	console = "🎮",
}

-- Authored art for the same three devices, for the surfaces that draw an ImageLabel rather than a
-- glyph (the overhead plate). Keyed by the DeviceType attribute DeviceService stamps.
PlayerCard.DEVICE_ICON = {
	pc = "rbxassetid://78829777869322",
	mobile = "rbxassetid://82270548093173",
	console = "rbxassetid://125407706495715",
} :: { [string]: string }

-- The win-streak flame the count sits inside. Third-party art, not one of ours — if it ever
-- moderates out, this is the one place to repoint.
PlayerCard.STREAK_ICON = "rbxassetid://133944058361242"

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

-- Authored badges ship their text as a Title + Shadow pair.
local function setPair(holder: Instance?, text: string)
	if not holder then
		return
	end
	for _, name in { "Title", "Shadow" } do
		local label = holder:FindFirstChild(name)
		if label and label:IsA("TextLabel") then
			label.Text = text
		end
	end
end

-- Paint a clone of template(); nil/empty info renders the empty state.
function PlayerCard.fillAuthored(card: Frame, info: Info?)
	local occupied = info ~= nil and info.userId ~= 0
	local head = pathTo(card, "Main", "PlayerHeadshot")
	if head and head:IsA("ImageLabel") then
		head.Image = if occupied then avatarUrl((info :: Info).userId) else ""
	end
	for _, child in card:GetChildren() do
		local kind = badgeKind(child)
		if kind and child:IsA("GuiObject") then
			local value = if occupied then (if kind == "streak" then (info :: Info).streak else (info :: Info).level) else nil
			child.Visible = (tonumber(value) or 0) > 0
			setPair(pathTo(child, "Text", "Number"), tostring(value or 0))
		elseif child.Name == "Device" and child:IsA("GuiObject") then
			local device = if occupied then (info :: Info).device else nil
			local art = if device then PlayerCard.DEVICE_ICON[device] else nil
			child.Visible = art ~= nil
			local icon = child:FindFirstChild("Icon", true)
			if art and icon and icon:IsA("ImageLabel") then
				icon.Image = art
			end
			local plate = child:FindFirstChild("Bg")
			if plate and plate:IsA("GuiObject") then
				plate.Visible = art ~= nil and not PLATELESS_DEVICE[device :: string]
			end
		end
	end
end

function PlayerCard.build(parent: Instance, props: Props?): Refs
	local p: Props = props or {}

	local cell = Instance.new("Frame")
	cell.Name = "Slot"
	cell.AnchorPoint = p.anchorPoint or Vector2.new(0.5, 0.5)
	cell.Position = p.position or UDim2.fromScale(0.5, 0.5)
	cell.Size = p.size or UDim2.fromScale(1, 1)
	cell.BackgroundColor3 = EMPTY_BG
	cell.BorderSizePixel = 0
	cell.Parent = parent
	local cc = Instance.new("UICorner")
	cc.CornerRadius = UDim.new(0, 10)
	cc.Parent = cell

	local avatar = Instance.new("ImageLabel")
	avatar.Name = "Avatar"
	avatar.AnchorPoint = Vector2.new(0.5, 0)
	avatar.Position = UDim2.fromScale(0.5, 0.05)
	avatar.Size = UDim2.fromScale(0.66, 0.6)
	avatar.BackgroundColor3 = Color3.fromRGB(10, 12, 20)
	avatar.BorderSizePixel = 0
	avatar.Image = ""
	avatar.Visible = false
	avatar.Parent = cell
	local ar = Instance.new("UIAspectRatioConstraint")
	ar.AspectRatio = 1
	ar.Parent = avatar
	local ac = Instance.new("UICorner")
	ac.CornerRadius = UDim.new(0, 10)
	ac.Parent = avatar
	local stroke = Instance.new("UIStroke")
	stroke.Color = p.accent or ACCENT
	stroke.Thickness = 2
	stroke.Parent = avatar

	-- Streak flame, tucked on the avatar's top-right corner.
	local flame = Instance.new("TextLabel")
	flame.Name = "Flame"
	flame.AnchorPoint = Vector2.new(1, 0)
	flame.Position = UDim2.fromScale(0.96, 0.04)
	flame.Size = UDim2.fromScale(0.34, 0.16)
	flame.BackgroundTransparency = 1
	flame.Text = ""
	flame.TextColor3 = Color3.fromRGB(255, 170, 60)
	flame.TextScaled = true
	flame.TextXAlignment = Enum.TextXAlignment.Right
	flame.Font = Enum.Font.GothamBold
	flame.Visible = false
	flame.Parent = cell

	-- Nameplate row: [level]  Name  [device], mirroring the over-head plate.
	local row = Instance.new("Frame")
	row.Name = "NameRow"
	row.AnchorPoint = Vector2.new(0.5, 1)
	row.Position = UDim2.fromScale(0.5, 0.99)
	row.Size = UDim2.fromScale(0.96, 0.2)
	row.BackgroundTransparency = 1
	row.Parent = cell

	local level = Instance.new("TextLabel")
	level.Name = "Level"
	level.AnchorPoint = Vector2.new(0, 0.5)
	level.Position = UDim2.fromScale(0, 0.5)
	level.Size = UDim2.fromScale(0.28, 0.86)
	level.BackgroundColor3 = Color3.fromRGB(40, 120, 230)
	level.Text = ""
	level.TextColor3 = Color3.new(1, 1, 1)
	level.TextScaled = true
	level.Font = Enum.Font.GothamBold
	level.Visible = false
	level.Parent = row
	local lc = Instance.new("UICorner")
	lc.CornerRadius = UDim.new(1, 0)
	lc.Parent = level
	local lp = Instance.new("UIPadding")
	lp.PaddingLeft = UDim.new(0, 4)
	lp.PaddingRight = UDim.new(0, 4)
	lp.Parent = level

	local device = Instance.new("TextLabel")
	device.Name = "Device"
	device.AnchorPoint = Vector2.new(1, 0.5)
	device.Position = UDim2.fromScale(1, 0.5)
	device.Size = UDim2.fromScale(0.22, 0.86)
	device.BackgroundTransparency = 1
	device.Text = ""
	device.TextColor3 = Color3.fromRGB(210, 220, 240)
	device.TextScaled = true
	device.TextXAlignment = Enum.TextXAlignment.Right
	device.Font = Enum.Font.GothamMedium
	device.Visible = false
	device.Parent = row

	local name = Instance.new("TextLabel")
	name.Name = "PlayerName"
	name.AnchorPoint = Vector2.new(0.5, 0.5)
	name.Position = UDim2.fromScale(0.5, 0.5)
	name.Size = UDim2.fromScale(0.46, 1)
	name.BackgroundTransparency = 1
	name.Text = ""
	name.TextColor3 = Color3.fromRGB(235, 238, 250)
	name.TextScaled = true
	name.Font = Enum.Font.GothamBold
	name.Parent = row

	return { holder = cell, avatar = avatar, name = name, level = level, device = device, flame = flame }
end

-- Paint a card from `info`; nil/empty userId renders the empty state.
function PlayerCard.fill(refs: Refs, info: Info?)
	if info and info.userId and info.userId ~= 0 then
		refs.holder.BackgroundColor3 = FILLED_BG
		refs.avatar.Visible = true
		refs.avatar.Image = avatarUrl(info.userId)
		refs.name.Text = info.displayName or ("User " .. info.userId)
		refs.level.Visible = info.level ~= nil
		refs.level.Text = if info.level then tostring(info.level) else ""
		local glyph = info.device and DEVICE_GLYPH[info.device] or nil
		refs.device.Visible = glyph ~= nil
		refs.device.Text = glyph or ""
		local streak = info.streak or 0
		refs.flame.Visible = streak > 0
		if streak > 0 then
			refs.flame.Text = "🔥" .. streak
		end
	else
		refs.holder.BackgroundColor3 = EMPTY_BG
		refs.avatar.Visible = false
		refs.name.Text = "···"
		refs.level.Visible = false
		refs.device.Visible = false
		refs.flame.Visible = false
	end
end

return PlayerCard
