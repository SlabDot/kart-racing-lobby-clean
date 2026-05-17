--[[
	AnvilService — picker flow for Item / Component Anvils.

	When a loot orb of kind "item_anvil" / "component_anvil" is picked up,
	PickupService defers the grant by calling AnvilService.OfferTo. We roll
	a random set of choices (5 completed items for Item Anvil, 9 components
	for Component Anvil), fire the AnvilOffer remote so the client UI opens,
	and await the player's AnvilPick. The picked option is then applied to
	their bench.

	If the player walks away or the session ends, the offer expires and
	the chosen-index-1 result auto-applies as a fallback.

	Pure data flow — no world objects. The anvil "object" itself is just
	the orb that triggered the pickup; AnvilService doesn't spawn its own
	visual.
--]]

local Players             = game:GetService("Players")
local ReplicatedStorage   = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local Workspace           = game:GetService("Workspace")

local Items   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))
local Remotes = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))

local AnvilService = {}

local context = {}
function AnvilService.Init(opts)
	context = opts or {}
end

-- Active offers, keyed by stable anvil id. Each entry:
--   { player, kind, choices = {id, ...}, expiresAt, applied = false }
local offers = {}
local nextAnvilId = 0
local function newAnvilId()
	nextAnvilId = nextAnvilId + 1
	return nextAnvilId
end

-- ─── Choice rolling ────────────────────────────────────────────────────────

local function shuffleSlice(list, n)
	-- Fisher-Yates partial shuffle, returns the first n shuffled elements.
	local copy = {}
	for i, v in ipairs(list) do copy[i] = v end
	local out = {}
	for i = 1, math.min(n, #copy) do
		local j = i + math.floor(math.random() * (#copy - i + 1))
		if j > #copy then j = #copy end
		copy[i], copy[j] = copy[j], copy[i]
		out[i] = copy[i]
	end
	return out
end

local function rollItemChoices()
	-- TFT Item Anvil shows 5 random completed items.
	return shuffleSlice(Items.AllCompleted(), 5)
end

local function rollComponentChoices()
	-- Component Anvil shows all 9 components (TFT-faithful).
	return shuffleSlice(Items.AllComponents(), 9)
end

local function offerPayload(anvilId, kind, choices, endsAt)
	local cards = {}
	for i, id in ipairs(choices) do
		local def = Items.Get(id)
		if def then
			cards[i] = {
				id          = def.id,
				name        = def.name,
				description = Items.FormatStats(def),
				color       = { def.color.R, def.color.G, def.color.B },
			}
		end
	end
	return {
		phase   = "open",
		anvilId = anvilId,
		kind    = kind,
		endsAt  = endsAt,
		cards   = cards,
	}
end

-- ─── Grant ─────────────────────────────────────────────────────────────────

local function grantItem(state, itemId)
	if not state.itemBench then return false end
	for i = 1, Items.BenchSize do
		if state.itemBench[i] == nil then
			state.itemBench[i] = itemId
			return true
		end
	end
	return false
end

local function applyChoice(entry, choiceIndex)
	if entry.applied then return end
	entry.applied = true

	local state = PlayerState.Get(entry.player)
	if not state then return end

	local pickedId = entry.choices[choiceIndex]
	if not pickedId then pickedId = entry.choices[1] end
	if not pickedId then return end

	local ok = grantItem(state, pickedId)
	if not ok then
		-- Bench full — fallback to a small gold compensation so the orb
		-- isn't lost entirely. Matches the augment "no slot" path.
		state.gold = (state.gold or 0) + (entry.kind == "completedItem" and 5 or 2)
	end

	if context.pushSnapshot then context.pushSnapshot(entry.player) end
	Remotes.Get("AnvilOffer"):FireClient(entry.player, {
		phase   = "close",
		anvilId = entry.anvilId,
		pickedId = pickedId,
	})
end

-- ─── Public ────────────────────────────────────────────────────────────────

-- kind: "completedItem" → 5 items; "component" → 9 components.
-- Returns the anvilId (for callers that want to track timeouts externally).
function AnvilService.OfferTo(player, kind)
	if not Players:FindFirstChild(player.Name) then return nil end
	local state = PlayerState.Get(player)
	if not state then return nil end

	local choices
	if kind == "completedItem" then
		choices = rollItemChoices()
	elseif kind == "component" then
		choices = rollComponentChoices()
	else
		warn("[AnvilService] Unknown anvil kind: " .. tostring(kind))
		return nil
	end
	if #choices == 0 then return nil end

	local anvilId    = newAnvilId()
	local duration   = 30
	local expiresAt  = Workspace:GetServerTimeNow() + duration
	offers[anvilId]  = {
		player    = player,
		kind      = kind,
		choices   = choices,
		expiresAt = expiresAt,
		applied   = false,
	}

	Remotes.Get("AnvilOffer"):FireClient(player, offerPayload(anvilId, kind, choices, expiresAt))

	-- Auto-pick first option if the player doesn't pick in time.
	task.delay(duration + 0.5, function()
		local entry = offers[anvilId]
		if entry and not entry.applied then
			applyChoice(entry, 1)
		end
		offers[anvilId] = nil
	end)

	return anvilId
end

-- Wire pick-handler at module load so the remote is hot from boot.
Remotes.Get("AnvilPick").OnServerEvent:Connect(function(player, anvilId, choiceIndex)
	if type(anvilId) ~= "number" or type(choiceIndex) ~= "number" then return end
	local entry = offers[anvilId]
	if not entry then return end
	if entry.player ~= player then return end
	if entry.applied then return end
	if choiceIndex < 1 or choiceIndex > #entry.choices then return end
	applyChoice(entry, choiceIndex)
end)

return AnvilService
