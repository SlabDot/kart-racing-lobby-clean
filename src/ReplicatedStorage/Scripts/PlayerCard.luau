--!strict
--@title: PlayerCard
--[[@description:
	Reusable player profile card — avatar headshot with a nameplate row beneath it: the level badge
	pinned LEFT of the name and the device glyph (🖥/📱/🎮) pinned RIGHT, plus a streak flame on the
	avatar corner. The shared cell used by the queue screens + training board (and ready for more).
	Pure visuals: build() makes the instances, fill() paints them from a resolved Info table. Callers
	supply level/streak/device (server from leaderstats/DataService/DeviceType attr), so this stays
	usable on both server and client.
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
	pc = "rbxassetid://108372881588409",
	mobile = "rbxassetid://80545677770728",
	console = "rbxassetid://95126296014583",
} :: { [string]: string }

-- The win-streak flame the count sits inside. Third-party art, not one of ours — if it ever
-- moderates out, this is the one place to repoint.
PlayerCard.STREAK_ICON = "rbxassetid://133944058361242"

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
		refs.avatar.Image = "rbxthumb://type=AvatarHeadShot&id=" .. info.userId .. "&w=150&h=150"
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
