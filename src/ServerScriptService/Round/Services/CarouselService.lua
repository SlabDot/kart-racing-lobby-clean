--[[
	CarouselService — TFT-style shared champion+component carousel.

	Each carousel round, we roll a ring of pedestals (one per alive player
	+ one extra, so the last picker still has a choice). Each pedestal holds
	a champion of the round's tier + an item component. Players race to
	claim — first CarouselPick from a given player gets the pedestal they
	requested if it's still free.

	No physical walking yet (deferred); the UI is a row of clickable cards.
	When we add the in-world ring, the *physical* claim (LL touching a
	pedestal) just becomes another path that calls the same Claim() logic.

	Picks are server-validated (one per player, no double-claim) and
	broadcast to all clients on every state change so everyone sees who
	took what in real time.
--]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local Workspace         = game:GetService("Workspace")

local BotManager = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Bot"):WaitForChild("BotManager"))

local Champions    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Items        = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))
local Remotes      = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local PlayerState  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local Arena        = require(ServerScriptService:WaitForChild("World"):WaitForChild("Arena"))

local CarouselOffer = Remotes.Get("CarouselOffer")
local CarouselPick  = Remotes.Get("CarouselPick")

local CarouselService = {}

local context = {}      -- { pushSnapshot, grantChampionById, grantComponent }

function CarouselService.Init(opts)
	context = opts or {}
end

-- Champion-cost ramp by stage. Stage 1 = cost-1 champs; later stages
-- offer higher tiers. Past stage 4 we cap at 4 to keep economies sane.
local function carouselCostForStage(stage)
	if stage <= 1 then return 1 end
	if stage == 2 then return 2 end
	if stage == 3 then return 3 end
	return 4
end

local function rollChampionForStage(stage)
	local cost = carouselCostForStage(stage)
	local pool = Champions.ByCost and Champions.ByCost[cost]
	if not pool or #pool == 0 then
		-- Fallback: any champion at all so the carousel doesn't blank out.
		for c = 1, 5 do
			local p = Champions.ByCost and Champions.ByCost[c]
			if p and #p > 0 then return p[math.random(1, #p)].id end
		end
		return nil
	end
	return pool[math.random(1, #pool)].id
end

local function rollComponent()
	local components = Items.AllComponents()
	if #components == 0 then return nil end
	return components[math.random(1, #components)]
end

local function alivePlayers()
	local out = {}
	for _, player in ipairs(Players:GetPlayers()) do
		local s = PlayerState.Get(player)
		if s and not s.eliminated and s.health > 0 then
			table.insert(out, player)
		end
	end
	for _, bot in ipairs(BotManager.All()) do
		local s = PlayerState.Get(bot)
		if s and not s.eliminated and s.health > 0 then
			table.insert(out, bot)
		end
	end
	return out
end

local function buildPedestals(alive, stage)
	-- One extra pedestal vs. player count so the last picker has a choice.
	-- Floor at 3 so the carousel feels like one even in solo dev runs.
	local count = math.max(3, #alive + 1)
	local pedestals = {}
	for i = 1, count do
		pedestals[i] = {
			index       = i,
			championId  = rollChampionForStage(stage),
			componentId = rollComponent(),
			claimedBy   = nil,    -- userId once claimed
			claimedName = nil,    -- displayName once claimed
		}
	end
	return pedestals
end

-- Strip internal fields for the wire so the client just sees what it needs.
local function snapshotPedestals(pedestals)
	local out = {}
	for i, p in ipairs(pedestals) do
		out[i] = {
			index       = p.index,
			championId  = p.championId,
			componentId = p.componentId,
			claimedBy   = p.claimedBy,
			claimedName = p.claimedName,
		}
	end
	return out
end

local function broadcastUpdate(pedestals)
	CarouselOffer:FireAllClients({
		phase     = "update",
		pedestals = snapshotPedestals(pedestals),
	})
end

local function applyClaim(player, ped)
	if not ped then return end
	local isBot = BotManager.IsBot(player)

	-- Champion → player's bench (ShopService handles the model spawn).
	local champOk = true
	if ped.championId and context.grantChampionById then
		champOk = context.grantChampionById(player, ped.championId) and true or false
	end
	if ped.componentId and context.grantComponent then
		context.grantComponent(player, ped.componentId)
	end
	if not champOk and not isBot then
		local state = PlayerState.Get(player)
		local def = ped.championId and Champions.Get(ped.championId)
		local fallback = (def and def.cost or 1) * 4
		if state then state.gold = (state.gold or 0) + fallback end
		Remotes.Get("MoveRejected"):FireClient(player, {
			reason = "bench_full",
			extra  = { fallbackGold = fallback, source = "carousel" },
		})
	end
	-- For bots: also register the champion in the brain's inventory so it
	-- shows up on the board in future rounds (bench is not used by BotBrain).
	if isBot and ped.championId and player.brainProfile then
		local inv = player.brainProfile.inventory
		if inv then
			if not inv[ped.championId] then inv[ped.championId] = {0, 0, 0} end
			local slot = inv[ped.championId]
			slot[1] = slot[1] + 1
			while slot[1] >= 3 do slot[1] = slot[1] - 3; slot[2] = slot[2] + 1 end
			while slot[2] >= 3 do slot[2] = slot[2] - 3; slot[3] = slot[3] + 1 end
		end
	end
	if context.pushSnapshot and not isBot then
		context.pushSnapshot(player)
	end
end

-- One run = one carousel round. Blocks the caller until every alive player
-- has either picked or the deadline fires.
function CarouselService.Run(durationSeconds)
	durationSeconds = durationSeconds or 14
	local alive = alivePlayers()
	if #alive == 0 then return end

	-- Stage is read off the first alive player's state. All players share a
	-- stage in normal play, so this is fine.
	local stage = (PlayerState.Get(alive[1]) and PlayerState.Get(alive[1]).stage) or 1
	local pedestals = buildPedestals(alive, stage)

	local endsAt   = Workspace:GetServerTimeNow() + durationSeconds
	local pickedBy = {}    -- [userId] = pedestalIndex
	local pendingN = #alive

	-- Light up the central ring with placeholder champion + item visuals.
	-- Same `pedestals` table that drives the UI cards so the two stay in
	-- sync. Re-rendered on every claim via Arena.MarkCarouselClaimed below.
	Arena.ShowCarousel(snapshotPedestals(pedestals))

	-- Initial offer: every client sees the same ring layout.
	CarouselOffer:FireAllClients({
		phase     = "open",
		mode      = "carousel",
		pedestals = snapshotPedestals(pedestals),
		endsAt    = endsAt,
	})

	local allDone = Instance.new("BindableEvent")
	local conn
	conn = CarouselPick.OnServerEvent:Connect(function(player, pedestalIndex)
		if type(pedestalIndex) ~= "number" then return end
		if pickedBy[player.UserId] then return end   -- one pick per player

		-- Player must still be alive to claim.
		local state = PlayerState.Get(player)
		if not state or state.eliminated then return end

		local ped = pedestals[pedestalIndex]
		if not ped or ped.claimedBy then return end  -- gone

		ped.claimedBy   = player.UserId
		ped.claimedName = player.DisplayName
		pickedBy[player.UserId] = pedestalIndex
		applyClaim(player, ped)
		broadcastUpdate(pedestals)
		Arena.MarkCarouselClaimed(pedestalIndex, player.DisplayName)

		pendingN = pendingN - 1
		if pendingN <= 0 then allDone:Fire() end
	end)

	-- Deadline race.
	task.spawn(function()
		local left = endsAt - Workspace:GetServerTimeNow()
		if left > 0 then task.wait(left) end
		allDone:Fire()
	end)

	-- Bots auto-claim a random unclaimed pedestal after a short stagger.
	for _, participant in ipairs(alive) do
		if BotManager.IsBot(participant) then
			local bot = participant
			task.delay(1 + math.random() * 5, function()
				if pickedBy[bot.UserId] then return end
				for _, ped in ipairs(pedestals) do
					if not ped.claimedBy then
						ped.claimedBy   = bot.UserId
						ped.claimedName = bot.DisplayName
						pickedBy[bot.UserId] = ped.index
						applyClaim(bot, ped)
						broadcastUpdate(pedestals)
						Arena.MarkCarouselClaimed(ped.index, bot.DisplayName)
						pendingN = pendingN - 1
						if pendingN <= 0 then allDone:Fire() end
						break
					end
				end
			end)
		end
	end

	allDone.Event:Wait()
	if conn then conn:Disconnect() end

	-- Auto-assign anyone who didn't pick: walk the ring, give them the
	-- first un-claimed pedestal so nobody leaves empty-handed.
	for _, player in ipairs(alive) do
		if not pickedBy[player.UserId] then
			for _, ped in ipairs(pedestals) do
				if not ped.claimedBy then
					ped.claimedBy   = player.UserId
					ped.claimedName = player.DisplayName
					pickedBy[player.UserId] = ped.index
					applyClaim(player, ped)
					Arena.MarkCarouselClaimed(ped.index, player.DisplayName)
					break
				end
			end
		end
	end

	-- Final broadcast + close.
	broadcastUpdate(pedestals)
	CarouselOffer:FireAllClients({ phase = "close" })

	-- Tear down the physical ring contents.
	Arena.HideCarousel()

	allDone:Destroy()
end

return CarouselService
