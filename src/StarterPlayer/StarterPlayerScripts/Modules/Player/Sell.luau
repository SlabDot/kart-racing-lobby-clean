-- SellMan dialog: sell held brainrot, sell all, or quote a value.
-- Uses the same income math as the server for UI consistency.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local BrainrotConfig = require(ReplicatedStorage.Shared.Config.BrainrotConfig)
local EconomyConfig = require(ReplicatedStorage.Shared.Config.EconomyConfig)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local Sell = {}

local SELL_REBIRTH_MULT_PER_REBIRTH = 0.5
local SECONDS_OF_VALUE = 60

local DialogModule
local sellZoneReset

local function rebirthMultiplier(player)
	local leaderstats = player:FindFirstChild("leaderstats")
	local rebirths = leaderstats and leaderstats:FindFirstChild("Rebirths")
	return 1 + (((rebirths and rebirths.Value) or 0) * SELL_REBIRTH_MULT_PER_REBIRTH)
end

local function getHeldTool(player)
	local char = player.Character
	if not char then return nil end
	local tool = char:FindFirstChildWhichIsA("Tool")
	if tool and tool:GetAttribute("BaseIncome") then return tool end
	return nil
end

local function sellValue(tool, player)
	local baseIncome = tool:GetAttribute("BaseIncome") or 0
	local level = tool:GetAttribute("UpgradeLevel") or 1
	local folder = tool:GetAttribute("SourceFolder") or "Common"
	if baseIncome <= 0 then return 0 end
	local mut = BrainrotConfig.GetMutationMultiplier(folder)
	local trueIncome = EconomyConfig.GetUpgradedIncome(baseIncome, mut, level)
	return math.floor(trueIncome * SECONDS_OF_VALUE * rebirthMultiplier(player))
end

local function setupDialog(player, npc, prompt)
	if not DialogModule then return end
	local head = npc:WaitForChild("Head", 5)
	if not head then return end
	local gui = head:WaitForChild("gui", 5)
	if not gui then return end
	gui:WaitForChild("dialog", 2); gui:WaitForChild("name", 2); gui:WaitForChild("arrow", 2)

	local sellThis = Remotes.SellThisBrainRot
	local sellAll = Remotes.SellAllBrainRots
	local soundsFolder = ReplicatedStorage:WaitForChild("Sounds", 5)
	local purchaseSound = soundsFolder and soundsFolder:WaitForChild("Purchase", 2)

	local dialogObject = DialogModule.new("Showcase NPC", npc, nil, nil, 15)
	dialogObject:addDialog("Yo! What do you need?", {
		"I wanna sell this brainrot",
		"I wanna sell everything",
		"What is this brainrot worth?",
		"Goodbye.",
	})

	dialogObject.responded:Connect(function(responseNum, dialogNum)
		if dialogNum ~= 1 then return end

		if responseNum == 1 then
			local tool = getHeldTool(player)
			if tool then
				local value = sellValue(tool, player)
				sellThis:FireServer()
				if purchaseSound then purchaseSound:Play() end
				dialogObject:hideGui("Sold for $" .. Format.Number(value) .. "!", false)
			else
				dialogObject:hideGui("Where's your brainrot?", false)
			end
		elseif responseNum == 2 then
			local total = 0
			local hasAny = false
			local char = player.Character
			if char then
				local t = char:FindFirstChildWhichIsA("Tool")
				if t and t:GetAttribute("BaseIncome") then total += sellValue(t, player); hasAny = true end
			end
			for _, t in ipairs(player.Backpack:GetChildren()) do
				if t:IsA("Tool") and t:GetAttribute("BaseIncome") then
					total += sellValue(t, player); hasAny = true
				end
			end
			if hasAny then
				sellAll:FireServer()
				if purchaseSound then purchaseSound:Play() end
				dialogObject:hideGui("Sold everything for $" .. Format.Number(total) .. "!", false)
			else
				dialogObject:hideGui("You don't have any brainrots!", false)
			end
		elseif responseNum == 3 then
			local tool = getHeldTool(player)
			if tool then
				dialogObject:hideGui("This is worth $" .. Format.Number(sellValue(tool, player)) .. ".", false)
			else
				dialogObject:hideGui("You're not holding anything!", false)
			end
		elseif responseNum == 4 then
			dialogObject:hideGui("See ya!", false)
			if sellZoneReset then sellZoneReset:Fire() end
		end

		task.delay(2.5, function() prompt.Enabled = true end)
	end)

	return dialogObject
end

function Sell.Init()
	local dm = ReplicatedStorage:WaitForChild("DialogModule", 5)
	if dm then
		DialogModule = require(dm)
	else
		warn("[Sell] DialogModule missing from ReplicatedStorage — SellMan dialog disabled")
	end
	sellZoneReset = ReplicatedStorage:WaitForChild("SellZoneReset", 5)
end

function Sell.Start()
	local player = Players.LocalPlayer
	local npc = workspace:WaitForChild("SellMan", 10)
	if not npc then
		warn("[Sell] SellMan NPC missing from workspace — sell dialog disabled")
		return
	end
	local prompt = npc:WaitForChild("Prompt", 5)
	if not prompt then
		warn("[Sell] SellMan.Prompt missing — sell dialog disabled")
		return
	end

	local dialogObject

	local function init()
		dialogObject = nil
		task.spawn(function() dialogObject = setupDialog(player, npc, prompt) end)
	end

	player.CharacterAdded:Connect(init)
	if player.Character then init() end

	prompt.Triggered:Connect(function()
		if not dialogObject then return end
		prompt.Enabled = false
		dialogObject.dialogs[1].text = "Yo! What do you need?"
		dialogObject:triggerDialog(player, 1)
		task.spawn(function()
			repeat task.wait() until not dialogObject.active and not dialogObject.talking
			if not prompt.Enabled then prompt.Enabled = true end
		end)
	end)

	if sellZoneReset then
		sellZoneReset.Event:Connect(function() prompt.Enabled = true end)
	end
end

return Sell
