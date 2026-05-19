-- Per-player overhead BillboardGui showing DPS, $/s income from owned plot, name, VIP badge.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local BrainrotConfig = require(ReplicatedStorage.Shared.Config.BrainrotConfig)
local EconomyConfig = require(ReplicatedStorage.Shared.Config.EconomyConfig)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local PlotRegistry = require(script.Parent.Parent.Plot.PlotRegistry)

local OverheadUI = {}

local RETRO_FONT = Font.fromName("PressStart2P", Enum.FontWeight.Bold)

local function makeLabel(parent, name, color, order)
	local lbl = Instance.new("TextLabel")
	lbl.Name = name
	lbl.Size = UDim2.new(1, 0, 0.25, 0)
	lbl.BackgroundTransparency = 1
	lbl.TextScaled = true
	lbl.FontFace = RETRO_FONT
	lbl.TextColor3 = color
	lbl.LayoutOrder = order
	lbl.Parent = parent

	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(0, 0, 0)
	stroke.Thickness = 2
	stroke.Parent = lbl
	return lbl
end

local function totalPlotIncome(plot)
	local total = 0
	for _, item in ipairs(plot:GetDescendants()) do
		local baseIncome = item:GetAttribute("BaseIncome")
		local folder = item:GetAttribute("SourceFolder")
		local level = item:GetAttribute("UpgradeLevel") or 1
		if baseIncome and folder then
			local mult = BrainrotConfig.GetMutationMultiplier(folder)
			total += EconomyConfig.GetUpgradedIncome(baseIncome, mult, level)
		end
	end
	return total
end

local function attachOverhead(player, character)
	local head = character:WaitForChild("Head", 5)
	if not head then return end

	local gui = Instance.new("BillboardGui")
	gui.Name = "OverheadUI"
	gui.Size = UDim2.new(4.5, 0, 2.4, 0)
	gui.StudsOffset = Vector3.new(0, 2.5, 0)
	gui.AlwaysOnTop = false
	gui.MaxDistance = 75
	gui.Parent = head

	local frame = Instance.new("Frame")
	frame.Size = UDim2.new(1, 0, 1, 0)
	frame.BackgroundTransparency = 1
	frame.Parent = gui

	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	layout.Padding = UDim.new(0, 0)
	layout.Parent = frame

	local strengthLabel = makeLabel(frame, "StrengthLabel", Color3.fromRGB(255, 150, 0), 1)
	strengthLabel.Text = "25 DPS"
	local moneyLabel = makeLabel(frame, "MoneyLabel", Color3.fromRGB(85, 255, 127), 2)
	moneyLabel.Text = "$0/s"
	local nameLabel = makeLabel(frame, "NameLabel", Color3.fromRGB(255, 255, 255), 3)
	nameLabel.Text = player.DisplayName
	local vipLabel = makeLabel(frame, "VIPLabel", Color3.fromRGB(255, 215, 0), 4)
	vipLabel.Text = "👑 VIP"
	vipLabel.Visible = false

	task.spawn(function()
		while character and character.Parent and gui.Parent do
			local isVIP = player:GetAttribute("IsVIP") == true
			vipLabel.Visible = isVIP

			local upgrades = player:FindFirstChild("Upgrades")
			if upgrades then
				local strLevel = upgrades:FindFirstChild("StrengthLevel")
				local drillMulti = upgrades:FindFirstChild("DrillMultiplier")
				if strLevel and drillMulti then
					local baseDPS = 25 * (1.0424 ^ strLevel.Value)
					local actualDPS = math.floor(baseDPS * drillMulti.Value)
					strengthLabel.Text = Format.Number(actualDPS) .. " DPS"
				end
			end

			local plot = PlotRegistry.GetPlot(player.UserId)
			local plotIncome = plot and totalPlotIncome(plot) or 0

			local leaderstats = player:FindFirstChild("leaderstats")
			local rebirths = leaderstats and leaderstats:FindFirstChild("Rebirths")
			local rebirthValue = (rebirths and rebirths.Value) or 0
			local mult = EconomyConfig.GetIncomeMultiplier(rebirthValue, isVIP)
			local final = math.floor(plotIncome * mult)
			moneyLabel.Text = "$" .. Format.Number(final) .. "/s"

			task.wait(1)
		end
	end)
end

function OverheadUI.Init() end

function OverheadUI.Start()
	Players.PlayerAdded:Connect(function(player)
		player.CharacterAdded:Connect(function(char) attachOverhead(player, char) end)
	end)
	for _, player in ipairs(Players:GetPlayers()) do
		player.CharacterAdded:Connect(function(char) attachOverhead(player, char) end)
		if player.Character then task.spawn(attachOverhead, player, player.Character) end
	end
end

return OverheadUI
