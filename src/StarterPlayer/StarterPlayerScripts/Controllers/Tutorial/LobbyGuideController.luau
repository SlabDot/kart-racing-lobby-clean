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
local Network = Import("Scripts/Network")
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
-- THE HOLD. `lockedAt` is when it started (LobbyGuideConfig.LockSeconds is measured off it) and
-- `lockSpent` is set when that ran out, so a beat that has already been let go is never re-locked.
-- `frozen` remembers the humanoid's real speeds so the thaw restores THEM rather than zeroes.
local lockedAt: number? = nil
local lockSpent = false
local frozen: { hum: Humanoid, walk: number, jumpPower: number, jumpHeight: number }? = nil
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

-- ONE THING AT A TIME. While a beat is live every other panel is refused: the garage, the backpack,
-- the settings and the rest are all screens the arrow is not on, and a first-timer who opens one has
-- no way back to the beat except the arrow they just walked away from.
--
-- The refusal SAYS SO. A button that does nothing reads as broken, which is a worse first minute than
-- a button that tells you why.
local lastRefusalAt = 0
local function refused(what: string?)
	-- Throttled: a player mashing the hotbar would otherwise stack a column of identical toasts.
	if os.clock() - lastRefusalAt < 2 then
		return
	end
	lastRefusalAt = os.clock()
	Notice.fail(LobbyGuideConfig.HoldTitle, LobbyGuideConfig.HoldBody, { icon = IconConfig.FLAG })
	Log.printf("[LobbyGuide] refused %s: a beat is still live", tostring(what))
end

local function holdMenus(on: boolean)
	if not LobbyGuideConfig.HoldLobby then
		return
	end
	if not on then
		MenuManager.setOpenGuard(nil)
		return
	end
	MenuManager.setOpenGuard(function(id: string): boolean
		if LobbyGuideConfig.AllowedMenus[id] then
			return true
		end
		refused(id)
		return false
	end)
end

local function humanoid(): Humanoid?
	local character = player.Character
	return character and character:FindFirstChildOfClass("Humanoid")
end

-- Pin the character where it stands. Both jump properties, because which one the humanoid obeys is a
-- Workspace setting; writing the inactive one is free and means this does not break if it changes.
local function freeze()
	if frozen then
		return
	end
	local hum = humanoid()
	-- Never capture a zero as "their real speed": something else already owns this humanoid (a kart
	-- mount, another panel), and restoring our capture later would write its freeze back over them.
	if not hum or hum.WalkSpeed <= 0 then
		return
	end
	frozen = { hum = hum, walk = hum.WalkSpeed, jumpPower = hum.JumpPower, jumpHeight = hum.JumpHeight }
	hum.WalkSpeed, hum.JumpPower, hum.JumpHeight = 0, 0, 0
end

local function thaw()
	local held = frozen
	frozen = nil
	-- Only if it is still the character we pinned: a respawn we missed already handed the player a
	-- humanoid with its own speeds, and writing ours onto it would be the restore doing the damage.
	if held and held.hum.Parent then
		held.hum.WalkSpeed, held.hum.JumpPower, held.hum.JumpHeight =
			held.walk, held.jumpPower, held.jumpHeight
	end
end

-- ONE PURCHASE, ONE BEAT. While the guided shelf is open and unbought there is nowhere else to be:
-- the panel refuses every close (MenuManager's guard covers the X, the close key and the pad's B at
-- once) and the character is pinned so they cannot simply walk out from under it.
--
-- Never a hold without an end: LockSeconds releases everything and marks the hold spent, because at
-- that point whatever is wrong is worse than the player being free.
local function setLock(on: boolean)
	if not LobbyGuideConfig.LockUntilBought or lockSpent then
		on = false
	end
	if on == (lockedAt ~= nil) then
		return
	end
	if on then
		lockedAt = os.clock()
		MenuManager.setCloseGuard("StockShop", function()
			return false
		end)
		freeze()
		Log.printf("[LobbyGuide] holding the purchase: panel locked and player pinned")
	else
		lockedAt = nil
		MenuManager.setCloseGuard("StockShop", nil)
		thaw()
	end
end

-- Called from the same 1s sweep that re-aims the beam, so the hold cannot outlive its ceiling even if
-- nothing else about the beat changes.
local function expireLock()
	if not lockedAt or lockSpent then
		return
	end
	if os.clock() - lockedAt < LobbyGuideConfig.LockSeconds then
		return
	end
	lockSpent = true
	setLock(false)
	Log.printf("[LobbyGuide] purchase hold timed out after %ds; letting the player go",
		LobbyGuideConfig.LockSeconds)
	Notice.ok("Take your time", "Come back to the shop whenever", { icon = IconConfig.SHOP })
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
	-- The hold is exactly "the guided shelf is open and the thing is not bought yet". Both halves are
	-- already computed here, so it can never disagree with what the icon is pointing at.
	setLock(open and item ~= nil and not GarageData.owns("Abilities", item))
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
			expireLock()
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
		-- Dropped with the beat, which the server also clears whenever the player is not lobby-side --
		-- so a race or the garage lifts this on its own rather than needing to know about it.
		holdMenus(false)
		updateShopPointer()
		return
	end
	holdMenus(true)
	local step = LobbyGuideConfig.stepById(stepId)
	if not step then
		Log.printf("[LobbyGuide] unknown step %q", stepId)
		return
	end
	if stepId ~= liveStep then
		liveStep = stepId
		liveTarget = nil
		clearVisuals()
		Notice.ok("Follow the arrows", step.label, { icon = if step.shopItem then IconConfig.SHOP else IconConfig.FLAG, ambient = true })
	end
	ensureLoop()
end

function LobbyGuideController:Init() end

function LobbyGuideController:Start()
	player:GetAttributeChangedSignal(LobbyGuideConfig.ATTR):Connect(refresh)
	-- The server refuses things this side never sees: the training pad and the queue pads are
	-- walk-into triggers, so the only thing the player would otherwise notice is a pad that did
	-- nothing.
	task.spawn(function()
		Network.OnClientEvent("LobbyGuideBlocked"):Connect(refused)
	end)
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
		-- The humanoid we pinned is gone, so the capture describes nothing. Dropped rather than
		-- restored: writing old speeds onto a fresh character is how a freeze outlives its panel.
		frozen = nil
		if lockedAt then
			freeze()
		end
		liveTarget = nil
		clearVisuals()
		refresh()
	end)
	refresh()
end

return LobbyGuideController
