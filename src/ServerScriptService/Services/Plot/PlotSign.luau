-- Sign GUI: owner name, profile image, rebirth count, multiplier.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local EconomyConfig = require(ReplicatedStorage.Shared.Config.EconomyConfig)
local Maid = require(ReplicatedStorage.Shared.Util.Maid)

local PlotSign = {}

local signMaids = {}

local function setLabel(label, text: string)
	if label and label:IsA("TextLabel") then label.Text = text end
end

local function refreshStats(plot: Model, player: Player)
	if not player.Parent then return end
	local leaderstats = player:FindFirstChild("leaderstats")
	local rebirthsValue = leaderstats and leaderstats:FindFirstChild("Rebirths")
	local rebirths = (rebirthsValue and rebirthsValue.Value) or 0
	local multiplier = EconomyConfig.GetIncomeMultiplier(rebirths, player:GetAttribute("IsVIP") == true)

	local sign = plot:FindFirstChild("Sign")
	if not sign then return end
	local union = sign:FindFirstChild("Union")
	local unionGui = union and union:FindFirstChild("BillboardGui")
	if unionGui then
		setLabel(unionGui:FindFirstChild("RebirthLevel"), "Rebirths: " .. rebirths)
		setLabel(unionGui:FindFirstChild("CashMultiplier"), string.format("Multiplier: %.2fx", multiplier))
	end
end

function PlotSign.Attach(plot: Model, player: Player)
	local sign = plot:FindFirstChild("Sign")
	if not sign then return end

	local maid = Maid.new()
	signMaids[plot] = maid

	for _, side in ipairs({ "Part", "Union" }) do
		local part = sign:FindFirstChild(side)
		local gui = part and part:FindFirstChild("BillboardGui")
		if gui then gui.Enabled = true end
	end

	local part = sign:FindFirstChild("Part")
	local partGui = part and part:FindFirstChild("BillboardGui")
	if partGui then
		setLabel(partGui:FindFirstChild("Name"), "@" .. player.Name)
		local profile = partGui:FindFirstChild("Profile")
		if profile and profile:IsA("ImageLabel") then
			task.spawn(function()
				local ok, content = pcall(function()
					return Players:GetUserThumbnailAsync(player.UserId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size420x420)
				end)
				if ok then profile.Image = content end
			end)
		end
	end

	refreshStats(plot, player)

	local leaderstats = player:FindFirstChild("leaderstats")
	local rebirths = leaderstats and leaderstats:FindFirstChild("Rebirths")
	if rebirths then
		maid:Give(rebirths.Changed:Connect(function() refreshStats(plot, player) end))
	end
end

function PlotSign.Detach(plot: Model)
	local maid = signMaids[plot]
	if maid then maid:Destroy(); signMaids[plot] = nil end

	local sign = plot:FindFirstChild("Sign")
	if not sign then return end

	local part = sign:FindFirstChild("Part")
	local partGui = part and part:FindFirstChild("BillboardGui")
	if partGui then
		partGui.Enabled = false
		setLabel(partGui:FindFirstChild("Name"), "Unclaimed")
		local profileImage = partGui:FindFirstChild("Profile")
		if profileImage and profileImage:IsA("ImageLabel") then profileImage.Image = "" end
	end

	local union = sign:FindFirstChild("Union")
	local unionGui = union and union:FindFirstChild("BillboardGui")
	if unionGui then unionGui.Enabled = false end
end

return PlotSign
