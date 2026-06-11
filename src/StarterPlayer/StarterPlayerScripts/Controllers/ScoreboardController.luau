--@title: ScoreboardController
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Final standings for the PostRace phase. Clones RowTemplate per result row.
	Races are timed (no lap goal), so the Time label shows lap count, not a finish time.
	Headshots fetched async into a small UserId-keyed LRU cache.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared
local Network = require(Shared.Network)
local Enums = require(Shared.Enums)

local HEADSHOT_TYPE = Enum.ThumbnailType.HeadShot
local HEADSHOT_SIZE = Enum.ThumbnailSize.Size150x150
local MAX_THUMBNAIL_CACHE = 15

local ScoreboardController = {}

local player = Players.LocalPlayer
local screenGui: ScreenGui
local listFrame: Instance
local template: Frame
-- True only when every required GUI part resolved; guards Start against a missing Scoreboard.
local enabled = false

local thumbnailCache: { [number]: string } = {}
local thumbnailOrder: { number } = {}

local function touchEntry(userId: number)
	for i, id in thumbnailOrder do
		if id == userId then
			table.remove(thumbnailOrder, i)
			break
		end
	end
	table.insert(thumbnailOrder, userId)
end

local function cacheGet(userId: number): string?
	local url = thumbnailCache[userId]
	if url then
		touchEntry(userId)
	end
	return url
end

local function cachePut(userId: number, url: string)
	if thumbnailCache[userId] then
		touchEntry(userId)
	else
		if #thumbnailOrder >= MAX_THUMBNAIL_CACHE then
			local evicted = table.remove(thumbnailOrder, 1)
			if evicted then
				thumbnailCache[evicted] = nil
			end
		end
		table.insert(thumbnailOrder, userId)
	end
	thumbnailCache[userId] = url
end

local function formatLaps(laps: number): string
	if laps == 1 then
		return "1 lap"
	end
	return `{laps} laps`
end

local function loadHeadshot(userId: number, image: ImageLabel)
	local cached = cacheGet(userId)
	if cached then
		image.Image = cached
		return
	end

	task.spawn(function()
		local ok, content = pcall(function()
			return Players:GetUserThumbnailAsync(userId, HEADSHOT_TYPE, HEADSHOT_SIZE)
		end)
		if ok and type(content) == "string" then
			cachePut(userId, content)
			if image.Parent then
				image.Image = content
			end
		end
	end)
end

local function clearList()
	for _, child in listFrame:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
end

local function addRow(result: any)
	local row = template:Clone()
	row.Name = result.name or "Row"
	row.Visible = true

	local position = row:FindFirstChild("Position") :: TextLabel
	local name = row:FindFirstChild("Name") :: TextLabel
	local time = row:FindFirstChild("Time") :: TextLabel
	local icon = row:FindFirstChild("PlayerIcon") :: ImageLabel

	position.Text = `#{result.position}`
	name.Text = result.name or ""
	time.Text = formatLaps(result.lap or 0)

	icon.Image = ""
	if result.userId and result.userId > 0 then
		loadHeadshot(result.userId, icon)
	end

	row.Parent = listFrame
end

local function onScoreboard(results: any)
	clearList()
	for _, result in results do
		addRow(result)
	end
	screenGui.Enabled = true
end

local function onRoundPhase(payload: any)
	if payload.phase == Enums.Phase.Intermission or payload.phase == Enums.Phase.Voting then
		screenGui.Enabled = false
	end
end

-- Procedural standings row used when ReplicatedStorage.Assets.Templates.
-- RowTemplate is absent — an authored template is an upgrade, not a
-- requirement. Same child contract as addRow reads: Position / Name / Time /
-- PlayerIcon.
local function buildDefaultTemplate(): Frame
	local row = Instance.new("Frame")
	row.Name = "RowTemplate"
	row.Size = UDim2.new(1, -8, 0, 44)
	row.BackgroundColor3 = Color3.fromRGB(35, 38, 50)
	row.BackgroundTransparency = 0.2
	row.BorderSizePixel = 0
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = row

	local position = Instance.new("TextLabel")
	position.Name = "Position"
	position.BackgroundTransparency = 1
	position.Position = UDim2.new(0, 8, 0, 0)
	position.Size = UDim2.new(0, 40, 1, 0)
	position.Font = Enum.Font.GothamBlack
	position.TextSize = 18
	position.TextColor3 = Color3.fromRGB(255, 220, 120)
	position.Parent = row

	local icon = Instance.new("ImageLabel")
	icon.Name = "PlayerIcon"
	icon.Position = UDim2.new(0, 52, 0.5, -16)
	icon.Size = UDim2.new(0, 32, 0, 32)
	icon.BackgroundColor3 = Color3.fromRGB(20, 22, 30)
	icon.BorderSizePixel = 0
	icon.Parent = row
	local ic = Instance.new("UICorner")
	ic.CornerRadius = UDim.new(1, 0)
	ic.Parent = icon

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "Name"
	nameLabel.BackgroundTransparency = 1
	nameLabel.Position = UDim2.new(0, 94, 0, 0)
	nameLabel.Size = UDim2.new(1, -190, 1, 0)
	nameLabel.Font = Enum.Font.GothamBold
	nameLabel.TextSize = 15
	nameLabel.TextColor3 = Color3.fromRGB(235, 238, 248)
	nameLabel.TextXAlignment = Enum.TextXAlignment.Left
	nameLabel.Parent = row

	local time = Instance.new("TextLabel")
	time.Name = "Time"
	time.BackgroundTransparency = 1
	time.AnchorPoint = Vector2.new(1, 0)
	time.Position = UDim2.new(1, -10, 0, 0)
	time.Size = UDim2.new(0, 86, 1, 0)
	time.Font = Enum.Font.GothamMedium
	time.TextSize = 14
	time.TextColor3 = Color3.fromRGB(190, 195, 210)
	time.TextXAlignment = Enum.TextXAlignment.Right
	time.Parent = row

	return row
end

function ScoreboardController:Init()
	-- Time-bounded lookups so a missing Scoreboard GUI disables this controller, not stalls the loader.
	local playerGui = player:WaitForChild("PlayerGui")
	screenGui = playerGui:WaitForChild("Scoreboard", 10) :: ScreenGui
	if not screenGui then
		warn("[ScoreboardController] PlayerGui.Scoreboard missing; scoreboard disabled")
		return
	end
	local panel = screenGui:WaitForChild("Panel", 5)
	listFrame = panel and panel:WaitForChild("List", 5)
	-- Authored row template (optional) lives in ReplicatedStorage.Assets.Templates.
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	template = templates and templates:FindFirstChild("RowTemplate") :: Frame
	if not template then
		template = buildDefaultTemplate()
	end
	if not listFrame then
		warn("[ScoreboardController] missing Scoreboard.Panel.List; scoreboard disabled")
		return
	end
	template.Visible = false
	enabled = true

	screenGui.Enabled = false
end

function ScoreboardController:Start()
	if not enabled then return end
	Network.OnClientEvent("Scoreboard"):Connect(onScoreboard)
	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
end

return ScoreboardController
