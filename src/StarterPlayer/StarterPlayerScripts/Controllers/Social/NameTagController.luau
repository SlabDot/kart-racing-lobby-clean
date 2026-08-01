--!strict
--@title: NameTagController
--[[@description:
	The overhead plate every lobby player wears: a streak flame on the left, the display name over
	its @username, and the device icon on the right. Staff keep their RoleTag chip above it. Pure
	type — no panels, no fills, everything reads on a stroke.

	Every value replicates as a player attribute, so there are no remotes here: `Role` (RoleService),
	`DeviceType` (DeviceService) and `WinStreak` (DataService PUBLIC_ATTRS). Hidden the moment a
	player is karting — a driver already wears the kart nameplate, and two plates on one head is a
	mess.
]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RoleConfig = Import("Config/RoleConfig")
local RoleTag = Import("RoleTag")
local SafeWait = Import("SafeWait")
local PlayerCard = Import("Scripts/PlayerCard")
local Zones = Import("Scripts/Zones")

local NameTagController = {}

local MAX_DISTANCE = 140
local HEAD_OFFSET_Y = 2.0 -- low enough to read as attached to the head, not floating over it
local CHIP_HEIGHT = 26
local FOLDER_NAME = "RoleNameTags"

local NAME_SIZE = 22
local USER_SIZE = 14
local STREAK_SIZE = 16
local STREAK_PX = 34
local DEVICE_PX = 24
local STROKE = 0.15 -- the only "background" this design gets

local USER_COLOR = Color3.fromRGB(214, 218, 228)
local STREAK_COLOR = Color3.fromRGB(255, 168, 64)

type Entry = {
	gui: BillboardGui,
	chip: TextLabel,
	name: TextLabel,
	user: TextLabel,
	flame: ImageLabel,
	streak: TextLabel,
	device: ImageLabel,
	humanoid: Humanoid?,
}

local entries: { [Player]: Entry } = {}
local conns: { [Player]: { RBXScriptConnection } } = {}
local folder: Folder? = nil

local function tagFolder(): Instance?
	if folder and folder.Parent then return folder end
	local pg = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not pg then return nil end
	local existing = pg:FindFirstChild(FOLDER_NAME)
	if existing then
		folder = existing :: Folder
	else
		local f = Instance.new("Folder")
		f.Name = FOLDER_NAME
		f.Parent = pg
		folder = f
	end
	return folder
end

local function label(parent: Instance, name: string, size: number, font: Enum.Font, color: Color3): TextLabel
	local l = Instance.new("TextLabel")
	l.Name = name
	l.AutomaticSize = Enum.AutomaticSize.X
	l.Size = UDim2.fromOffset(0, size + 4)
	l.BackgroundTransparency = 1
	l.Font = font
	l.TextSize = size
	l.TextColor3 = color
	l.TextStrokeTransparency = STROKE
	l.TextStrokeColor3 = Color3.new(0, 0, 0)
	l.Text = ""
	l.Parent = parent
	return l
end

local function build(player: Player, head: BasePart): Entry
	local gui = Instance.new("BillboardGui")
	gui.Name = "NameTag_" .. player.Name
	gui.Adornee = head
	gui.Size = UDim2.fromOffset(360, 92)
	gui.StudsOffsetWorldSpace = Vector3.new(0, HEAD_OFFSET_Y, 0)
	gui.MaxDistance = MAX_DISTANCE
	gui.LightInfluence = 0
	gui.ResetOnSpawn = false
	gui.ClipsDescendants = false

	local stack = Instance.new("Frame")
	stack.Name = "Stack"
	stack.BackgroundTransparency = 1
	stack.Size = UDim2.fromScale(1, 1)
	stack.Parent = gui

	local stackLayout = Instance.new("UIListLayout")
	stackLayout.FillDirection = Enum.FillDirection.Vertical
	stackLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	stackLayout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	stackLayout.SortOrder = Enum.SortOrder.LayoutOrder
	stackLayout.Padding = UDim.new(0, 2)
	stackLayout.Parent = stack

	local chip = RoleTag.chip(stack)
	chip.LayoutOrder = 1
	chip.TextScaled = false
	chip.TextSize = 15
	chip.AutomaticSize = Enum.AutomaticSize.X
	chip.Size = UDim2.fromOffset(0, CHIP_HEIGHT)
	chip.Visible = false

	-- The row hugs its contents (every child auto-sizes on X), so the flame and the device icon sit
	-- against the name however long the name is, instead of pinned to a fixed-width billboard.
	local row = Instance.new("Frame")
	row.Name = "Row"
	row.LayoutOrder = 2
	row.AutomaticSize = Enum.AutomaticSize.XY
	row.Size = UDim2.fromOffset(0, 0)
	row.BackgroundTransparency = 1
	row.Parent = stack

	local rowLayout = Instance.new("UIListLayout")
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	rowLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowLayout.Padding = UDim.new(0, 14)
	rowLayout.Parent = row

	-- The flame is the badge and the count sits INSIDE it (see the mockup), so the number is a child
	-- of the image rather than a sibling — it rides the art wherever the row puts it.
	local flame = Instance.new("ImageLabel")
	flame.Name = "Streak"
	flame.LayoutOrder = 1
	flame.Size = UDim2.fromOffset(STREAK_PX, STREAK_PX)
	flame.BackgroundTransparency = 1
	flame.ScaleType = Enum.ScaleType.Fit
	flame.Image = PlayerCard.STREAK_ICON
	flame.Visible = false
	flame.Parent = row

	local streak = label(flame, "Count", STREAK_SIZE, Enum.Font.GothamBold, Color3.new(1, 1, 1))
	streak.AutomaticSize = Enum.AutomaticSize.None
	streak.AnchorPoint = Vector2.new(0.5, 0.5)
	streak.Position = UDim2.fromScale(0.5, 0.62) -- the round of the flame, not its tip
	streak.Size = UDim2.fromScale(1, 0.5)
	streak.TextStrokeTransparency = 0.4

	local names = Instance.new("Frame")
	names.Name = "Names"
	names.LayoutOrder = 2
	names.AutomaticSize = Enum.AutomaticSize.XY
	names.Size = UDim2.fromOffset(0, 0)
	names.BackgroundTransparency = 1
	names.Parent = row

	local namesLayout = Instance.new("UIListLayout")
	namesLayout.FillDirection = Enum.FillDirection.Vertical
	namesLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	namesLayout.SortOrder = Enum.SortOrder.LayoutOrder
	namesLayout.Padding = UDim.new(0, 2)
	namesLayout.Parent = names

	local name = label(names, "PlayerName", NAME_SIZE, Enum.Font.GothamBold, Color3.new(1, 1, 1))
	name.LayoutOrder = 1
	name.Text = player.DisplayName
	-- A UIGradient MULTIPLIES the label colour, so the name stays white here and the role tint (if
	-- any) is applied through the gradient in paint().
	local nameTint = Instance.new("UIGradient")
	nameTint.Rotation = 90
	nameTint.Enabled = false
	nameTint.Parent = name

	local user = label(names, "UserName", USER_SIZE, Enum.Font.Gotham, USER_COLOR)
	user.LayoutOrder = 2
	user.Text = "@" .. player.Name

	local device = Instance.new("ImageLabel")
	device.Name = "Device"
	device.LayoutOrder = 3
	device.Size = UDim2.fromOffset(DEVICE_PX, DEVICE_PX)
	device.BackgroundTransparency = 1
	device.ScaleType = Enum.ScaleType.Fit
	device.Visible = false
	device.Parent = row

	gui.Parent = tagFolder() or head
	return { gui = gui, chip = chip, name = name, user = user, flame = flame, streak = streak, device = device, humanoid = nil }
end

local function paintRole(entry: Entry, roleId: string?)
	local role = RoleConfig.get(roleId)
	local tint = entry.name:FindFirstChildOfClass("UIGradient")
	entry.chip.Visible = role ~= nil
	if not role then
		if tint then tint.Enabled = false end
		return
	end
	RoleTag.paint(entry.chip, roleId)
	if tint then
		tint.Enabled = true
		tint.Color = ColorSequence.new(
			role.color:Lerp(Color3.new(1, 1, 1), 0.55),
			role.color2:Lerp(Color3.new(1, 1, 1), 0.15)
		)
	end
end

local function paint(player: Player, entry: Entry)
	local roleId = player:GetAttribute("Role")
	paintRole(entry, if type(roleId) == "string" then roleId else nil)

	-- A streak of 0 or 1 is not an achievement; the flame starts when it means something.
	local streak = tonumber(player:GetAttribute("WinStreak")) or 0
	entry.flame.Visible = streak >= 2
	entry.streak.Text = tostring(streak)

	local device = player:GetAttribute("DeviceType")
	local icon = if type(device) == "string" then PlayerCard.DEVICE_ICON[device] else nil
	entry.device.Visible = icon ~= nil
	entry.device.Image = icon or ""
end

local function clear(player: Player)
	local entry = entries[player]
	if not entry then return end
	RoleTag.release(entry.chip)
	if entry.humanoid and entry.humanoid.Parent then
		entry.humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.Viewer
	end
	entry.gui:Destroy()
	entries[player] = nil
end

-- Karting players wear the kart nameplate instead; everyone else standing in the lobby world gets
-- this one. An unset Zone (a player mid-join) counts as lobby rather than as nothing.
local function wantsPlate(player: Player): boolean
	local zone = player:GetAttribute(Zones.ATTR)
	return type(zone) ~= "string" or Zones.isLobbySide(zone)
end

local function refresh(player: Player)
	if not wantsPlate(player) then
		clear(player)
		return
	end
	local character = player.Character
	if not character then return end

	local existing = entries[player]
	if existing and existing.gui.Adornee and (existing.gui.Adornee :: Instance).Parent == character then
		paint(player, existing)
		return
	end
	clear(player)

	-- Head/Humanoid can lag the CharacterAdded fire; off the caller's thread so nothing blocks on it.
	task.spawn(function()
		local head = SafeWait.child(character, "Head", 8) :: BasePart?
		if not head or player.Character ~= character or not wantsPlate(player) then return end
		local entry = build(player, head)
		entries[player] = entry
		paint(player, entry)

		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if humanoid then
			entry.humanoid = humanoid
			humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		end
	end)
end

-- Repaint in place (no rebuild) for the values that change while the plate is already up.
local function repaint(player: Player)
	local entry = entries[player]
	if entry then
		paint(player, entry)
	end
end

local function track(player: Player)
	if conns[player] then return end
	-- Every value on the plate is a replicated attribute, so a change signal each is the whole
	-- update path — no polling, and the streak lands whenever the profile finishes loading.
	conns[player] = {
		player:GetAttributeChangedSignal("Role"):Connect(function() repaint(player) end),
		player:GetAttributeChangedSignal("DeviceType"):Connect(function() repaint(player) end),
		player:GetAttributeChangedSignal("WinStreak"):Connect(function() repaint(player) end),
		player:GetAttributeChangedSignal(Zones.ATTR):Connect(function() refresh(player) end),
		player.CharacterAdded:Connect(function() refresh(player) end),
	}
	refresh(player)
end

local function forget(player: Player)
	for _, c in conns[player] or {} do
		c:Disconnect()
	end
	conns[player] = nil
	clear(player)
end

function NameTagController:Init() end

function NameTagController:Start()
	Players.PlayerAdded:Connect(track)
	Players.PlayerRemoving:Connect(forget)
	for _, p in Players:GetPlayers() do
		track(p)
	end
end

return NameTagController
