--!strict
--@title: NameTagController
--[[@description:
	Overhead plate for players holding a staff role: the RoleTag chip above a rank-tinted name.
	Driven entirely by the replicated `Role` attribute (RoleService owns it) — no remotes, no
	polling. Untagged players keep Roblox's default name display; a tagged one has it switched off
	locally so the two don't stack.
]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RoleConfig = Import("Config/RoleConfig")
local RoleTag = Import("RoleTag")
local SafeWait = Import("SafeWait")

local NameTagController = {}

local MAX_DISTANCE = 140
local HEAD_OFFSET_Y = 2.4
local CHIP_HEIGHT = 26
local FOLDER_NAME = "RoleNameTags"

type Entry = {
	gui: BillboardGui,
	chip: TextLabel,
	name: TextLabel,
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

local function build(player: Player, head: BasePart): Entry
	local gui = Instance.new("BillboardGui")
	gui.Name = "RoleNameTag_" .. player.Name
	gui.Adornee = head
	gui.Size = UDim2.fromOffset(260, 68)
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

	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Vertical
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 2)
	layout.Parent = stack

	-- The chip sizes to its own text (rank names differ in length), so the pill hugs the label
	-- instead of stretching the whole billboard width.
	local chip = RoleTag.chip(stack)
	chip.LayoutOrder = 1
	chip.TextScaled = false
	chip.TextSize = 15
	chip.AutomaticSize = Enum.AutomaticSize.X
	chip.Size = UDim2.fromOffset(0, CHIP_HEIGHT)

	local name = Instance.new("TextLabel")
	name.Name = "PlayerName"
	name.LayoutOrder = 2
	name.AutomaticSize = Enum.AutomaticSize.X
	name.Size = UDim2.fromOffset(0, 22)
	name.BackgroundTransparency = 1
	name.Font = Enum.Font.GothamBold
	name.Text = player.DisplayName
	name.TextSize = 18
	name.TextColor3 = Color3.new(1, 1, 1) -- a UIGradient multiplies this; white keeps the ramp true
	name.TextStrokeTransparency = 0.25
	name.TextStrokeColor3 = Color3.new(0, 0, 0)
	name.Parent = stack

	local nameTint = Instance.new("UIGradient")
	nameTint.Rotation = 90
	nameTint.Parent = name

	gui.Parent = tagFolder() or head
	return { gui = gui, chip = chip, name = name, humanoid = nil }
end

local function paint(entry: Entry, roleId: string?)
	local role = RoleConfig.get(roleId)
	if not role then return end
	RoleTag.paint(entry.chip, roleId)
	local tint = entry.name:FindFirstChildOfClass("UIGradient")
	if tint then
		tint.Color = ColorSequence.new(
			role.color:Lerp(Color3.new(1, 1, 1), 0.55),
			role.color2:Lerp(Color3.new(1, 1, 1), 0.15)
		)
	end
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

local function refresh(player: Player)
	local roleId = player:GetAttribute("Role")
	local role = RoleConfig.get(if type(roleId) == "string" then roleId else nil)
	if not role then
		clear(player)
		return
	end
	local character = player.Character
	if not character then return end

	local existing = entries[player]
	if existing and existing.gui.Adornee and (existing.gui.Adornee :: Instance).Parent == character then
		paint(existing, roleId :: string)
		return
	end
	clear(player)

	-- Head/Humanoid can lag the CharacterAdded fire; off the caller's thread so nothing blocks on it.
	task.spawn(function()
		local head = SafeWait.child(character, "Head", 8) :: BasePart?
		if not head or player.Character ~= character then return end
		if player:GetAttribute("Role") ~= roleId then return end
		local entry = build(player, head)
		entries[player] = entry
		paint(entry, roleId :: string)

		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if humanoid then
			entry.humanoid = humanoid
			humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		end
	end)
end

local function track(player: Player)
	if conns[player] then return end
	conns[player] = {
		player:GetAttributeChangedSignal("Role"):Connect(function() refresh(player) end),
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
