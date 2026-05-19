-- Lucky-block unbox: spin animation + winner resolution.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local BrainrotConfig = require(ReplicatedStorage.Shared.Config.BrainrotConfig)
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local Assets = require(game.ServerScriptService.Lib.Assets)

local LuckyBlock = {}

local SPIN_COUNT = 8
local SPIN_INTERVAL = 0.25
local unboxNotifEvent = Remotes.UnboxNotifEvent

local templatesFolder

function LuckyBlock.Init()
	templatesFolder = Assets.WaitForBrainrots()
end

local function resolveTargetFolder(luckyRarity: string): (string, string?)
	local mutation
	local target = luckyRarity

	if luckyRarity ~= "Secret" and luckyRarity ~= "Meme" then
		local roll = math.random() * 100
		for _, mut in ipairs(BrainrotConfig.Mutations) do
			if roll <= mut.threshold then
				local folderName = luckyRarity .. " " .. mut.name
				if templatesFolder and templatesFolder:FindFirstChild(folderName) then
					mutation = mut.name
					target = folderName
				end
				break
			end
		end
	end

	if not (templatesFolder and templatesFolder:FindFirstChild(target)) then
		target = luckyRarity
	end
	if not (templatesFolder and templatesFolder:FindFirstChild(target)) then
		target = "Common"
	end
	return target, mutation
end

local function styleAsBlack(model: Instance)
	for _, desc in ipairs(model:GetDescendants()) do
		if desc:IsA("BasePart") then
			desc.Color = Color3.new(0, 0, 0)
			desc.Material = Enum.Material.Neon
			desc.Transparency = 0
			desc.Reflectance = 0
			desc.CastShadow = false
			if desc:IsA("MeshPart") then desc.TextureID = "" end
		elseif desc:IsA("SpecialMesh") then
			desc.TextureId = ""
		elseif desc:IsA("Decal") or desc:IsA("Texture") then
			desc:Destroy()
		end
	end
end

local function spinFrame(folder: Folder, standPad: BasePart, pitch: number)
	local children = folder:GetChildren()
	if #children == 0 then return end
	local template = children[math.random(1, #children)]
	local dummy = template:Clone()
	dummy.Parent = standPad.Parent

	styleAsBlack(dummy)
	if dummy:IsA("Model") then
		dummy:PivotTo(standPad.CFrame * CFrame.new(0, (standPad.Size.Y / 2) + 2.5, 0))
	elseif dummy:IsA("BasePart") then
		dummy.CFrame = standPad.CFrame * CFrame.new(0, (standPad.Size.Y / 2) + 2.5, 0)
	end

	local soundHost = dummy:IsA("Model") and (dummy.PrimaryPart or dummy:FindFirstChildWhichIsA("BasePart")) or dummy
	if soundHost and soundHost:IsA("BasePart") then
		local sfx = Instance.new("Sound")
		sfx.SoundId = "rbxassetid://130119081561391"
		sfx.Pitch = pitch
		sfx.Parent = soundHost
		sfx:Play()
	end

	if dummy:IsA("Model") then
		local targetScale = dummy:GetScale() * 0.9
		dummy:ScaleTo(targetScale * 0.001)
		local proxy = Instance.new("NumberValue")
		proxy.Value = targetScale * 0.001
		proxy.Changed:Connect(function(v) if dummy and dummy.Parent then dummy:ScaleTo(v) end end)
		TweenService:Create(proxy, TweenInfo.new(0.2, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Value = targetScale }):Play()
		task.wait(SPIN_INTERVAL)
		proxy:Destroy()
	else
		task.wait(SPIN_INTERVAL)
	end
	dummy:Destroy()
end

-- Synchronous (yields). Returns: winnerName, targetFolderName, mutation, trueBaseIncome.
function LuckyBlock.Unbox(player: Player, luckyRarity: string, standPad: BasePart):
	(string?, string?, string?, number?)

	if not templatesFolder then return nil end

	-- Meme jackpot upgrade
	if luckyRarity == "Meme" and math.random(1, 100) <= BrainrotConfig.MemeJackpotChance then
		luckyRarity = "Secret"
		print(string.format("[LuckyBlock] %s's Meme block jackpotted to Secret", player.Name))
	end

	local targetFolderName, mutation = resolveTargetFolder(luckyRarity)
	local targetFolder = templatesFolder:FindFirstChild(targetFolderName)
	if not targetFolder then return nil end

	local available = targetFolder:GetChildren()
	if #available == 0 then return nil end

	local winnerName = available[math.random(1, #available)].Name

	for i = 1, SPIN_COUNT do
		if not standPad.Parent then return nil end
		spinFrame(targetFolder, standPad, 1 + (i / 10))
	end

	local explosion = Instance.new("Explosion")
	explosion.Position = standPad.Position + Vector3.new(0, 3, 0)
	explosion.BlastRadius = 0
	explosion.Parent = workspace

	unboxNotifEvent:FireClient(player, winnerName, luckyRarity, mutation)

	local baseIncome = BrainrotConfig.GetIncome(winnerName, luckyRarity)
	return winnerName, targetFolderName, mutation, baseIncome
end

return LuckyBlock
