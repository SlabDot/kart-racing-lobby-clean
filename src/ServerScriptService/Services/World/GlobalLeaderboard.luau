-- Top 50 money + rebirth leaderboards. Saves current players' values then renders
-- the boards once every 60s.

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local Format = require(game:GetService("ReplicatedStorage").Shared.Util.Format)

local GlobalLeaderboard = {}

local REFRESH_RATE = 60
local TOP_N = 50

local MoneyStore = DataStoreService:GetOrderedDataStore("GlobalMoney_V1")
local RebirthStore = DataStoreService:GetOrderedDataStore("GlobalRebirths_V1")

local moneyBoard
local rebirthBoard

local function findBoardFrame(root, name)
	local board = root:FindFirstChild(name)
	if not board then return nil end
	local screen = board:FindFirstChild("ScreenPart")
	local gui = screen and screen:FindFirstChild("SurfaceGui")
	local frame = gui and gui:FindFirstChild("Frame")
	local scroll = frame and frame:FindFirstChild("ScrollingFrame")
	return scroll and scroll:IsA("ScrollingFrame") and scroll or nil
end

local function rankColor(rank)
	if rank == 1 then return Color3.fromRGB(255, 215, 0)
	elseif rank == 2 then return Color3.fromRGB(192, 192, 192)
	elseif rank == 3 then return Color3.fromRGB(205, 127, 50)
	else return Color3.fromRGB(255, 255, 255) end
end

local function saveCurrentPlayers()
	for _, player in ipairs(Players:GetPlayers()) do
		local leaderstats = player:FindFirstChild("leaderstats")
		local cash = leaderstats and leaderstats:FindFirstChild("Cash")
		local rebirths = leaderstats and leaderstats:FindFirstChild("Rebirths")
		if cash then pcall(function() MoneyStore:SetAsync(player.UserId, math.floor(cash.Value)) end) end
		if rebirths then pcall(function() RebirthStore:SetAsync(player.UserId, math.floor(rebirths.Value)) end) end
		task.wait(0.5)
	end
end

local function updateBoard(dataStore, scroll, prefix, suffix, statColor)
	local ok, pages = pcall(function() return dataStore:GetSortedAsync(false, TOP_N) end)
	if not (ok and pages) then
		warn("[GlobalLeaderboard] failed to fetch sorted page: " .. tostring(pages))
		return
	end
	local entries = pages:GetCurrentPage()

	for _, child in ipairs(scroll:GetChildren()) do
		if child:IsA("Frame") and child.Name ~= "Template" then child:Destroy() end
	end

	local template = scroll:FindFirstChild("Template")
	if not template then return end

	for rank, data in ipairs(entries) do
		local userId = data.key
		local statValue = data.value
		local username = "Unknown"
		pcall(function() username = Players:GetNameFromUserIdAsync(userId) end)

		local row = template:Clone()
		row.Name = "Rank_" .. rank
		local rankText = row:FindFirstChild("RankText")
		local nameText = row:FindFirstChild("NameText")
		local statText = row:FindFirstChild("StatText")
		if rankText and rankText:IsA("TextLabel") then
			rankText.Text = "#" .. rank
			rankText.TextColor3 = rankColor(rank)
		end
		if nameText and nameText:IsA("TextLabel") then nameText.Text = username end
		if statText and statText:IsA("TextLabel") then
			statText.Text = prefix .. Format.Number(statValue) .. suffix
			if statColor then statText.TextColor3 = statColor end
		end
		row.Visible = true
		row.Parent = scroll
	end
end

function GlobalLeaderboard.Init()
	moneyBoard = findBoardFrame(workspace, "MoneyLeaderboard")
	rebirthBoard = findBoardFrame(workspace, "RebirthLeaderboard")
end

function GlobalLeaderboard.Start()
	if not (moneyBoard and rebirthBoard) then
		warn("[GlobalLeaderboard] missing board frames in workspace - skipping refresh loop")
		return
	end
	task.spawn(function()
		while true do
			saveCurrentPlayers()
			updateBoard(MoneyStore, moneyBoard, "$", "", nil)
			updateBoard(RebirthStore, rebirthBoard, "", "", Color3.fromRGB(170, 0, 255))
			task.wait(REFRESH_RATE)
		end
	end)
end

return GlobalLeaderboard
