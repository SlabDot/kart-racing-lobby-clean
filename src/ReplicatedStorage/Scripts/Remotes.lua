local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FOLDER_NAME = "Remotes"

-- Events that go server -> client(s)
local EVENT_NAMES = {
	"SlotAssigned",
	"StateChanged",         -- snapshot of the recipient's PlayerState
	"LeaderboardChanged",   -- { [slot] = { name, level, health, eliminated } }
	"CarouselOffer",        -- { phase = "open"|"update"|"close", pedestals = {{ index, championId, componentId, claimedBy?, claimedName? }}, endsAt? }
	"AugmentOffer",         -- { phase = "open"|"close", augments = [{ id, name, description, rarity, icon, color }], endsAt? }
	"SpaceGodOffer",        -- { phase = "open"|"close", stage, endsAt, cards = [{ godId, godName, title, color, icon, kind, label }, …] }
	"SpaceGodTeleportIn",   -- { position = Vector3 }  — server tells client to snap its LL to the voting platform
	"SpaceGodTeleportOut",  -- {}                       — server tells client to snap its LL back to its podium
	"PatronOffer",          -- { phase = "open"|"close", endsAt?, cards = [{ godId, godName, title, color, icon }, …], pickedIndex? }
	"BoonAwakened",         -- { godId, godName, title, color = {r,g,b}, icon, boonDesc } — fired once at Stage 5 when an aligned boon activates
	"ProfileSync",          -- sanitized PlayerProfile snapshot; fired on load and on every Update
	"RoundIntro",           -- { stage, round, label, kind, stageName }  — fired at the START of each planning phase
	"MoveRejected",         -- { reason, from, target, extra? }  — server bounces an illegal MoveUnit back to the originating client
	"MatchEnded",           -- { winnerSlot, winnerName, placements = { [1..N] = { slot, name, placement } } }
	"CombatOpponentSet",    -- { name, kind }  — server→client at combat start; kind = "pvp" | "pve"
	"CombatResultFX",       -- { won, damage, bannerPos, avatarPos }  — server→client when results applied
	"CombatStatsReport",    -- { units = [{ championId, star, damageDealt, damageTaken, healingDone }], playerName, playerHealth }
	"GunGoddessOffer",      -- { phase = "open"|"close", mode = "gunGoddess", choices = [{id, name, desc}, ...] }
	"ArbiterOffer",         -- { phase = "open"|"close", mode = "arbiter", choices = [{id, name, desc}, ...] }
	"NovaStrikerOffer",     -- { phase = "open"|"close", mode = "novaStriker", choices = [{id, name, desc}, ...] }
	"MatchLobbyState",      -- { phase = "waiting"|"loading"|"countdown"|"running", secondsLeft, readyCount, readyNeeded, presentCount, localReady, slots = { [1..8] = { status = "empty"|"joining"|"ready", name?, userId?, isBot?, ready?, level?, wins?, totalMatches?, bestPlacement? } } } — pre-match lobby snapshot
	"AnvilOffer",           -- { phase = "open"|"close", anvilId, kind = "completedItem"|"component", endsAt, cards = [{ id, name, description, color = {r,g,b} }, …] } — picker UI for Item / Component Anvil
}

-- Events that go client -> server (RemoteEvent, fire-and-forget)
local REQUEST_NAMES = {
	"BuyShop",          -- args: shop slot index (1..ShopSize)
	"Refresh",
	"BuyXP",
	"SellUnit",         -- args: unitId
	"MoveUnit",         -- args: unitId, target = { kind = "bench", index } | { kind = "board", col, row }
	"ToggleShopLock",   -- no args; flips state.shopLocked
	"EquipItem",        -- args: itemBenchIndex (number), unitUid (number)
	"CarouselPick",     -- args: pedestalIndex (number)
	"AugmentPick",      -- args: augmentId (string)
	"SpaceGodPick",     -- args: cardIndex (1 or 2)
	"PatronPick",       -- args: cardIndex (1 or 2) — start-of-match god pick
	"PickupOrb",        -- args: orbId (number) — client fires when its Little Legend walks within an orb's pickup radius
	"GunGoddessPick",   -- args: choiceIndex (1..3) — Miss Fortune mode selection
	"ArbiterPick",      -- args: choiceIndex (1..3) — divine law selection
	"NovaStrikerPick",  -- args: choiceIndex (1..3) — N.O.V.A. Striker champion selection
	"ToggleReady",      -- no args; pre-match lobby Ready toggle. Server flips this player's ready state; once half of present players are ready the match begins (bots fill empty slots).
	"AnvilPick",        -- args: anvilId (number), choiceIndex (1..N) — pick one of the offered items / components
}

local Remotes = {}

local function ensureFolder()
	local folder = ReplicatedStorage:FindFirstChild(FOLDER_NAME)
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = FOLDER_NAME
		folder.Parent = ReplicatedStorage
	end
	return folder
end

if RunService:IsServer() then
	local folder = ensureFolder()
	for _, name in ipairs(EVENT_NAMES) do
		if not folder:FindFirstChild(name) then
			local ev = Instance.new("RemoteEvent")
			ev.Name = name
			ev.Parent = folder
		end
	end
	for _, name in ipairs(REQUEST_NAMES) do
		if not folder:FindFirstChild(name) then
			local ev = Instance.new("RemoteEvent")
			ev.Name = name
			ev.Parent = folder
		end
	end
end

function Remotes.Get(name)
	local folder = ReplicatedStorage:WaitForChild(FOLDER_NAME, 10)
	assert(folder, "Remotes folder missing")
	return folder:WaitForChild(name, 10)
end

return Remotes
