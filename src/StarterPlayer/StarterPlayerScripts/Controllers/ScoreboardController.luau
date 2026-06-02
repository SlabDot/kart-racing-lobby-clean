--@title: ScoreboardController
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Final standings shown during the PostRace phase. Clones
	RowTemplate (child of this controller) once per result row and
	populates Position, Name, Time, and PlayerIcon. Since races are
	timed (no lap goal), the Time label displays each player's lap
	count instead of a finish time. Headshots are fetched via
	Players:GetUserThumbnailAsync on a background thread and kept
	in a small LRU cache keyed by UserId so repeat rounds don't
	refetch while the cache stays bounded across long sessions.

	Expects in StarterGui:
		Scoreboard (ScreenGui)
			Panel (Frame)
				Title (TextLabel)
				List  (Frame with UIListLayout)

	Expects as a child of this controller:
		RowTemplate (Frame)
			Position   (TextLabel)
			Name       (TextLabel)
			Time       (TextLabel)
			PlayerIcon (ImageLabel)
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
-- Set true only when every required GUI part resolved. Guards Start so a missing
-- Scoreboard GUI never blocks the client loader or errors at runtime.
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

function ScoreboardController:Init()
	-- Time-bounded lookups so a missing/half-built Scoreboard GUI disables this
	-- controller instead of infinite-yielding and stalling the module loader. The
	-- RowTemplate now lives INSIDE the Scoreboard ScreenGui (a Rojo-synced script
	-- can't carry child instances), found recursively.
	local playerGui = player:WaitForChild("PlayerGui")
	screenGui = playerGui:WaitForChild("Scoreboard", 10) :: ScreenGui
	if not screenGui then
		warn("[ScoreboardController] PlayerGui.Scoreboard missing; scoreboard disabled")
		return
	end
	local panel = screenGui:WaitForChild("Panel", 5)
	listFrame = panel and panel:WaitForChild("List", 5)
	-- Row template lives in the shared ReplicatedStorage.Assets.Templates folder.
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	template = templates and templates:FindFirstChild("RowTemplate") :: Frame
	if not listFrame or not template then
		warn("[ScoreboardController] missing Scoreboard.Panel.List or ReplicatedStorage.Assets.Templates.RowTemplate; scoreboard disabled")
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
