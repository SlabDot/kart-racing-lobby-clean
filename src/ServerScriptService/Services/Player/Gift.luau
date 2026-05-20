-- Hold-E gift flow with cooldown + per-session cap to block farming chains.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local Gift = {}

local GIFT_COOLDOWN_SECONDS = 60
local GIFT_MAX_PER_SESSION = 3

local pending = {}
local requestCounter = 0
local lastGiftAt = {}
local giftsSentCount = {}

local giftRequest
local giftResponse
local notify

local function getHeldBrainrot(player)
	local char = player.Character
	if not char then return nil end
	for _, item in ipairs(char:GetChildren()) do
		if item:IsA("Tool") and item:GetAttribute("BaseIncome") then return item end
	end
	return nil
end

local function fireNotify(player, msg)
	if notify then notify:FireClient(player, msg) end
end

local function addGiftPrompt(character)
	local torso = character:WaitForChild("UpperTorso", 3)
		or character:WaitForChild("Torso", 3)
		or character:WaitForChild("HumanoidRootPart", 3)
	if not torso then return end

	local old = torso:FindFirstChild("GiftPrompt")
	if old then old:Destroy() end

	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "GiftPrompt"
	prompt.ActionText = "Gift Brainrot"
	prompt.HoldDuration = 1.5
	prompt.MaxActivationDistance = 15
	prompt.RequiresLineOfSight = false
	prompt.Parent = torso

	prompt.Triggered:Connect(function(giver)
		local recipient = Players:GetPlayerFromCharacter(character)
		if not recipient or giver == recipient then return end

		local tool = getHeldBrainrot(giver)
		if not tool then
			fireNotify(giver, "You need to be holding a Brainrot to gift!")
			return
		end

		local now = os.clock()
		local last = lastGiftAt[giver.UserId]
		if last and (now - last) < GIFT_COOLDOWN_SECONDS then
			fireNotify(giver, string.format("Gift cooldown: %ds remaining.", math.ceil(GIFT_COOLDOWN_SECONDS - (now - last))))
			return
		end
		if (giftsSentCount[giver.UserId] or 0) >= GIFT_MAX_PER_SESSION then
			fireNotify(giver, string.format("Gift limit reached (%d/server).", GIFT_MAX_PER_SESSION))
			return
		end

		for id, req in pairs(pending) do
			if req.from == giver then pending[id] = nil end
		end

		requestCounter += 1
		local reqId = requestCounter
		pending[reqId] = { from = giver, to = recipient, toolName = tool.Name }
		if giftRequest then giftRequest:FireClient(recipient, reqId, giver.Name, tool.Name) end
		task.delay(15, function() pending[reqId] = nil end)
	end)
end

local function onCharacterAdded(character)
	task.delay(0.5, function()
		if character.Parent then addGiftPrompt(character) end
	end)
end

function Gift.Init()
	giftRequest = Remotes.GiftRequest
	giftResponse = Remotes.GiftResponse
	-- Was looking up a ReplicatedStorage child that never existed, so every
	-- validation failure ("not holding a brainrot", "cooldown", "limit") was
	-- silent — players assumed gifting was broken. Use the real Notification
	-- remote instead.
	notify = Remotes.Notification
end

function Gift.Start()
	Players.PlayerAdded:Connect(function(player)
		player.CharacterAdded:Connect(onCharacterAdded)
	end)
	for _, player in ipairs(Players:GetPlayers()) do
		player.CharacterAdded:Connect(onCharacterAdded)
		if player.Character then task.spawn(addGiftPrompt, player.Character) end
	end

	if not giftResponse then return end
	giftResponse.OnServerEvent:Connect(function(recipient, reqId, accepted)
		local req = pending[reqId]
		if not req or req.to ~= recipient then return end
		pending[reqId] = nil
		if not accepted then return end

		local giver = req.from
		if not (giver and giver.Parent and giver.Character) then return end

		local tool
		for _, item in ipairs(giver.Character:GetChildren()) do
			if item:IsA("Tool") and item.Name == req.toolName then tool = item; break end
		end
		if not tool then fireNotify(recipient, "The gift is no longer available."); return end

		local recipientBp = recipient:FindFirstChild("Backpack")
		local recipientGear = recipient:FindFirstChild("StarterGear")
		local giverGear = giver:FindFirstChild("StarterGear")
		if not recipientBp then return end

		lastGiftAt[giver.UserId] = os.clock()
		giftsSentCount[giver.UserId] = (giftsSentCount[giver.UserId] or 0) + 1

		tool.Parent = recipientBp
		if recipientGear then tool:Clone().Parent = recipientGear end
		if giverGear then
			local old = giverGear:FindFirstChild(tool.Name)
			if old then old:Destroy() end
		end

		fireNotify(recipient, "You received " .. req.toolName .. " from " .. giver.Name .. "!")
		fireNotify(giver, recipient.Name .. " accepted your gift!")
	end)

	Players.PlayerRemoving:Connect(function(player)
		for id, req in pairs(pending) do
			if req.from == player or req.to == player then pending[id] = nil end
		end
		lastGiftAt[player.UserId] = nil
		giftsSentCount[player.UserId] = nil
	end)
end

return Gift
