--!strict
--@title: LobbyGuideController
--[[@description:
	Draws the arrow beam for whichever lobby beat the server put on the player (the LobbyGuide
	attribute, written by Services/Round/Tutorial/LobbyGuideService): chevrons running from the player
	to Armin's shelf ring, then to the nearest queue pad.

	ONE STRAIGHT BEAM, deliberately. It points at the thing; it does not walk you there. A
	PathfindingService version of this existed and was worse -- a route is a chain of beams, every
	joint restarts the chevron tiling, and short legs mangle it. A single beam has no joints, needs no
	re-routing as the player moves, and re-aims itself off its two attachments for free.

	The straight line does pass through lobby geometry on the long queue run. That is the accepted
	trade for a trail that reads cleanly.

	STREAMING. Lobby parts arrive late and are REPLACED each time they re-enter range, so the target is
	re-resolved whenever the attribute changes and re-armed off DescendantAdded -- never once at boot.
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
-- By path, not Import(): the Step type below is read off this module, and Import() hands back `any`.
local LobbyGuideConfig = require(game:GetService("ReplicatedStorage").Config:WaitForChild("LobbyGuideConfig"))
local Notice = Import("Notice")
local IconConfig = Import("Config/IconConfig")
local Pointer = Import("Pointer")
local MenuManager = Import("MenuManager")
local GarageData = Import("GarageData")
local DataController = Import("DataController")
local Log = Import("Scripts/Log")

local LobbyGuideController = {}

local player = Players.LocalPlayer
local BEAM_NAME = "LobbyGuideBeam"
local CFG = LobbyGuideConfig.Beam
-- How often the target is re-checked: it is only a FindFirstChild and a distance compare, and it
-- exists so walking toward a different queue station re-aims at the nearer pad.
local RECHECK = 1

local liveStep: string? = nil
local liveTarget: BasePart? = nil
local pointedNode: GuiObject? = nil
-- Pointer.attention's stop() is the ONLY thing that ends the pulse -- Pointer.clear takes the icon down
-- and leaves the node breathing. Dropping this handle is what kept the bought card animating under the
-- icon that had already moved to the close plate.
local stopAttention: (() -> ())? = nil
-- The item the live beat sent them to buy, HELD past the beat itself: the server advances to the queue
-- step the moment they own it, and the player is still standing in front of the open wall.
local shopItem: string? = nil
local closingAt: number? = nil
local beam: Beam? = nil
local originAttachment: Attachment? = nil
local targetAttachment: Attachment? = nil
local looping = false

local function rootPart(): BasePart?
	local character = player.Character
	return character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
end

-- The part to aim at: the CLOSEST descendant carrying the step's part name, because a landmark like
-- "QUEUE 1" is a folder of eight stations and the useful one is the one they are standing nearest.
-- Returns nil while the lobby chunk is still streaming in.
local function resolveTarget(step: LobbyGuideConfig.Step, root: BasePart): BasePart?
	local landmark = Workspace:FindFirstChild(step.landmark, true)
	if not landmark then
		return nil
	end
	if landmark:IsA("BasePart") and not step.part then
		return landmark
	end
	local best: BasePart? = nil
	local bestDistance = math.huge
	for _, descendant in landmark:GetDescendants() do
		if descendant:IsA("BasePart") and (not step.part or descendant.Name == step.part) then
			local distance = (descendant.Position - root.Position).Magnitude
			if distance < bestDistance then
				best, bestDistance = descendant, distance
			end
		end
	end
	if best then
		return best
	end
	return if landmark:IsA("Model") then landmark.PrimaryPart else nil
end

-- Nothing here holds the wall open: a player who closes it themselves (or has it closed for them)
-- clears `closingAt`, and this then finds its arming stale and does nothing.
local function armAutoClose(item: string)
	local armed = closingAt
	task.delay(LobbyGuideConfig.ShopCloseDelay, function()
		if closingAt ~= armed or shopItem ~= item then
			return
		end
		local StockShop = Import("StockShopController")
		if StockShop.IsOpen() then
			StockShop.close()
		end
	end)
end

-- THE BEAM ENDS AT THE SHELF; the click icon carries it the rest of the way. Once the wall is open the
-- player is looking at twenty cards, and "the one you were sent here for" is not something a beam
-- outside the UI can say.
--
-- Pointer is a SINGLETON shared with the ability picker and the tutorial's touch cues. Every icon this
-- raises is taken down through its own stop(), so the pulse can never outlive the beat that asked for
-- it; a system that took the icon over meanwhile re-points it on its own sweep.
local function updateShopPointer()
	local step = liveStep and LobbyGuideConfig.stepById(liveStep)
	local liveItem = step and step.shopItem
	-- Lazily: the ability wall is a lobby panel that loads well after this controller, and requiring it
	-- at the top would pull the whole shop into this module's boot.
	local StockShop = if liveItem or shopItem then Import("StockShopController") else nil
	local open = StockShop ~= nil and StockShop.IsOpen()
	if not open then
		shopItem, closingAt = liveItem, nil
	else
		shopItem = liveItem or shopItem
	end

	local node: GuiObject? = nil
	local item = shopItem
	if open and item then
		if GarageData.owns("Abilities", item) then
			-- BOUGHT, and the beat is already over server-side. Pointing at the card again would read as
			-- "buy it again", so the icon moves to the way OUT -- and the panel closes itself for a player
			-- who does not recognise the X, because the next beat's arrow is out in the lobby.
			node = StockShop.closeNode()
			if not closingAt then
				closingAt = os.clock() + LobbyGuideConfig.ShopCloseDelay
				armAutoClose(item)
			end
		else
			closingAt = nil
			node = StockShop.reveal(item)
		end
	end
	if node and node == pointedNode and Pointer.isOn(node) then
		return
	end
	if stopAttention then
		stopAttention()
		stopAttention, pointedNode = nil, nil
	end
	if node then
		-- Spotlit: the wall is twenty cards and a first-timer has no way to tell which one the beat
		-- meant. Legal here where it is not in a race -- the player is stood still in a menu.
		stopAttention = Pointer.attention(node, { spotlight = true })
		pointedNode = node
	end
end

local function clearVisuals()
	if beam then
		beam:Destroy()
		beam = nil
	end
	if originAttachment then
		originAttachment:Destroy()
		originAttachment = nil
	end
	if targetAttachment then
		targetAttachment:Destroy()
		targetAttachment = nil
	end
end

local function draw(root: BasePart, target: BasePart)
	clearVisuals()

	local from = Instance.new("Attachment")
	from.Name = BEAM_NAME .. "Origin"
	from.Position = Vector3.new(0, CFG.Height, 0)
	from.Parent = root

	local to = Instance.new("Attachment")
	to.Name = BEAM_NAME .. "Target"
	to.Parent = target
	-- World, not local: the lift has to be world-up, and a target like the shop ring is a rotated union
	-- whose own Y is not.
	to.WorldPosition = target.Position + Vector3.new(0, target.Size.Y * 0.5 + CFG.TargetHeight, 0)

	local made = Instance.new("Beam")
	made.Name = BEAM_NAME
	made.Attachment0, made.Attachment1 = from, to
	made.Texture = LobbyGuideConfig.ArrowTexture
	made.TextureMode = Enum.TextureMode.Wrap
	-- A WHOLE NUMBER OF CHEVRONS, so the far end lands on a complete arrow instead of a clipped one.
	-- Rounded on the RATIO: stretching a chevron to 1.5x and squashing it to 0.75x look equally wrong,
	-- but plain rounding always picks the stretch.
	local span = (to.WorldPosition - from.WorldPosition).Magnitude
	local ideal = CFG.Width * LobbyGuideConfig.ArrowAspect
	local exact = math.max(span, ideal) / ideal
	local lower = math.max(1, math.floor(exact))
	local tiles = if math.abs(math.log(exact / lower)) <= math.abs(math.log(exact / (lower + 1)))
		then lower
		else lower + 1
	made.TextureLength = span / tiles
	-- CFG.Speed is STUDS/s; Beam.TextureSpeed is tiles/s.
	made.TextureSpeed = CFG.Speed / made.TextureLength
	made.Width0, made.Width1 = CFG.Width, CFG.Width
	made.Color = ColorSequence.new(CFG.Color)
	made.Transparency = NumberSequence.new(CFG.Transparency)
	made.FaceCamera = true
	made.LightEmission = 1
	made.LightInfluence = 0
	-- Straight. CurveSize control points run along each attachment's LOOK vector rather than up, so on
	-- a target like the shop ring (look vector horizontal) any curve bows the ribbon sideways.
	made.CurveSize0, made.CurveSize1 = 0, 0
	made.ZOffset = 0.1
	made.Parent = root

	originAttachment, targetAttachment, beam = from, to, made
	liveTarget = target
end

-- The beam re-aims itself off its attachments, so this is not an update loop: it only watches for the
-- target being replaced by streaming, destroyed, or beaten by a nearer one.
local function ensureLoop()
	if looping then
		return
	end
	looping = true
	task.spawn(function()
		while liveStep do
			local root = rootPart()
			local step = liveStep and LobbyGuideConfig.stepById(liveStep)
			if root and step then
				local target = resolveTarget(step, root)
				local stale = beam == nil
					or (liveTarget ~= nil and liveTarget.Parent == nil)
					or (originAttachment ~= nil and originAttachment.Parent ~= root)
				if target and (target ~= liveTarget or stale) then
					draw(root, target)
				end
			end
			-- Here as well as off MenuManager: the wall rebuilds its cards on a shelf rotation, so the
			-- node the icon is parked on can be destroyed under it while the panel stays open.
			updateShopPointer()
			task.wait(RECHECK)
		end
		looping = false
		liveTarget = nil
		clearVisuals()
		updateShopPointer()
	end)
end

local function refresh()
	local stepId = player:GetAttribute(LobbyGuideConfig.ATTR)
	if typeof(stepId) ~= "string" or stepId == "" then
		liveStep = nil
		updateShopPointer()
		return
	end
	local step = LobbyGuideConfig.stepById(stepId)
	if not step then
		Log.printf("[LobbyGuide] unknown step %q", stepId)
		return
	end
	if stepId ~= liveStep then
		liveStep = stepId
		liveTarget = nil
		clearVisuals()
		Notice.ok("Follow the arrows", step.label, { icon = if step.shopItem then IconConfig.SHOP else IconConfig.FLAG })
	end
	ensureLoop()
end

function LobbyGuideController:Init() end

function LobbyGuideController:Start()
	player:GetAttributeChangedSignal(LobbyGuideConfig.ATTR):Connect(refresh)
	-- Immediate, where the loop below is only the safety net: the icon has to be on the card by the
	-- time the open animation settles, not up to a second later.
	MenuManager.observe(function()
		updateShopPointer()
	end)
	-- Same reason: the icon has to leave the card the instant the purchase lands, not on the next sweep.
	DataController:OnReady(function()
		DataController:OnChange("OwnedAbilities", updateShopPointer)
	end)
	player.CharacterAdded:Connect(function()
		task.wait(0.5)
		liveTarget = nil
		clearVisuals()
		refresh()
	end)
	refresh()
end

return LobbyGuideController
