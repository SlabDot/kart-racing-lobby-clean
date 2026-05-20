-- Steal-from-hand: when a player is carrying a brainrot tool, every OTHER
-- player can press E on them to open a Robux steal prompt for the tool's
-- tier. Mirrors the plot-stand steal flow, but the target is a Tool held by
-- the victim rather than a display sitting on a stand.
--
-- Coexists with Gift: gift's torso prompt remains for the giver-has-brainrot
-- case; this adds a second prompt that activates only while the target is
-- the one holding a brainrot.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local StealBrainrot = require(script.Parent.Parent.Economy.StealBrainrot)

local StealHeld = {}

-- Find the brainrot tool the player is actively holding (equipped to character).
local function getHeldBrainrot(player: Player): Tool?
	local char = player.Character
	if not char then return nil end
	for _, item in ipairs(char:GetChildren()) do
		if item:IsA("Tool") and item:GetAttribute("BaseIncome") then return item end
	end
	return nil
end

-- Find the player's currently active drill (parented to workspace.SpawnedVehicles
-- with Owner = userId, set by AutoDrill).
local function findPlayerDrill(player: Player): Model?
	local folder = workspace:FindFirstChild("SpawnedVehicles")
	if not folder then return nil end
	for _, drill in ipairs(folder:GetChildren()) do
		if drill:IsA("Model") and drill:GetAttribute("Owner") == player.UserId then
			return drill
		end
	end
	return nil
end

-- Brainrots that have been carved into the player's drill but not yet
-- deposited to their backpack. CarvingSystem spawns these as descendants of
-- the drill's "Dropzone" child with SourceFolder + BaseIncome attributes.
local function getDrillBrainrots(player: Player): { Instance }
	local drill = findPlayerDrill(player)
	if not drill then return {} end
	local dropzone = drill:FindFirstChild("Dropzone", true)
	if not dropzone then return {} end
	local items = {}
	for _, child in ipairs(dropzone:GetChildren()) do
		if child:GetAttribute("SourceFolder") and child:GetAttribute("BaseIncome") then
			table.insert(items, child)
		end
	end
	return items
end

local function attachStealPrompt(player: Player, character: Model)
	local torso = character:WaitForChild("UpperTorso", 3)
		or character:WaitForChild("Torso", 3)
		or character:WaitForChild("HumanoidRootPart", 3)
	if not torso then return end

	local old = torso:FindFirstChild("StealHeldPrompt")
	if old then old:Destroy() end

	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "StealHeldPrompt"
	prompt.ActionText = "Steal Brainrot"
	prompt.ObjectText = player.Name
	prompt.HoldDuration = 1.5
	prompt.MaxActivationDistance = 12
	prompt.RequiresLineOfSight = false
	prompt:SetAttribute("OwnerId", player.UserId)
	prompt:SetAttribute("PromptKind", "PlayerHeldSteal")
	-- Start disabled; gets enabled below whenever the player picks up a brainrot.
	prompt.Enabled = false
	prompt.Parent = torso

	-- Pick the highest-value brainrot in their drill's dropzone, if any.
	-- Used both to gate prompt visibility and to choose what to steal.
	local function topDrillBrainrot()
		local items = getDrillBrainrots(player)
		if #items == 0 then return nil end
		local best, bestIncome = nil, 0
		for _, item in ipairs(items) do
			local inc = item:GetAttribute("BaseIncome") or 0
			if inc >= bestIncome then bestIncome = inc; best = item end
		end
		return best
	end

	-- Steal and Gift are mutually exclusive: when the target has *anything*
	-- stealable (held tool OR brainrots in their drill), we show Steal and
	-- hide Gift. When they're empty in both, Gift comes back.
	local function refresh()
		local tool = getHeldBrainrot(player)
		local drillItem = topDrillBrainrot()
		local giftPrompt = torso:FindFirstChild("GiftPrompt")

		if tool then
			prompt.ObjectText = tool.Name
			prompt.Enabled = true
			if giftPrompt then giftPrompt.Enabled = false end
		elseif drillItem then
			prompt.ObjectText = drillItem.Name
			prompt.Enabled = true
			if giftPrompt then giftPrompt.Enabled = false end
		else
			prompt.Enabled = false
			if giftPrompt then giftPrompt.Enabled = true end
		end
	end

	refresh()
	character.ChildAdded:Connect(function(child)
		if child:IsA("Tool") then refresh() end
	end)
	character.ChildRemoved:Connect(function(child)
		if child:IsA("Tool") then refresh() end
	end)
	-- Drill brainrots don't fire character events. Poll while the character is
	-- alive so dropzone changes (carved a new ice block / autoDeposit emptied
	-- the dropzone) get picked up within ~0.5s.
	task.spawn(function()
		while character.Parent and torso.Parent do
			refresh()
			task.wait(0.5)
		end
	end)

	prompt.Triggered:Connect(function(stealer: Player)
		if stealer == player then return end  -- can't steal from yourself

		-- Prefer the held tool (more visible to the victim, more "fair").
		-- Fall back to a brainrot in the drill dropzone.
		local tool = getHeldBrainrot(player)
		local drillItem = not tool and topDrillBrainrot() or nil

		if not tool and not drillItem then
			print(string.format("[StealHeld] %s tried to steal from %s but they have nothing stealable",
				stealer.Name, player.Name))
			return
		end

		local sourceFolder, baseIncome, upgradeLevel, toolName
		if tool then
			sourceFolder = tool:GetAttribute("SourceFolder")
			baseIncome = tool:GetAttribute("BaseIncome")
			upgradeLevel = tool:GetAttribute("UpgradeLevel")
			toolName = tool.Name
		else
			sourceFolder = drillItem:GetAttribute("SourceFolder")
			baseIncome = drillItem:GetAttribute("BaseIncome")
			upgradeLevel = drillItem:GetAttribute("UpgradeLevel")
			toolName = drillItem.Name
		end
		if not sourceFolder then return end

		local tier = StealBrainrot.RarityToTier(sourceFolder)
		if not tier then
			warn(string.format("[StealHeld] cannot steal %s — unknown rarity '%s'",
				toolName, tostring(sourceFolder)))
			return
		end
		local productId = StealBrainrot.TIER_PRODUCT_IDS[tier]
		if not productId then return end

		StealBrainrot.SetTarget(stealer, {
			kind = tool and "held" or "dropzone",
			tool = tool,
			instance = drillItem,
			toolName = toolName,
			sourceFolder = sourceFolder,
			baseIncome = baseIncome,
			upgradeLevel = upgradeLevel,
			victimUserId = player.UserId,
		})
		print(string.format("[StealHeld] %s wants to steal %s (%s, %s) from %s — prompting tier %d",
			stealer.Name, toolName, sourceFolder, tool and "held" or "drill", player.Name, tier))
		Remotes.OpenStealPrompt:FireClient(stealer, productId)
	end)
end

function StealHeld.Init() end

function StealHeld.Start()
	local function wirePlayer(player: Player)
		player.CharacterAdded:Connect(function(character)
			task.delay(0.5, function()
				if character.Parent then attachStealPrompt(player, character) end
			end)
		end)
		if player.Character then
			task.delay(0.5, function()
				if player.Character == player.Character then
					attachStealPrompt(player, player.Character)
				end
			end)
		end
	end

	Players.PlayerAdded:Connect(wirePlayer)
	for _, player in ipairs(Players:GetPlayers()) do wirePlayer(player) end
end

return StealHeld
