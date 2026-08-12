--@title: PolicyGate
--[[@description:
	Asks Roblox what each player's account policy allows and stamps the one answer this game acts on
	-- ArePaidRandomItemsRestricted -- onto the player as PolicyConfig.ATTR. Everything that sells,
	gifts or draws a crate reads that attribute; nothing else calls PolicyService.

	It is an ATTRIBUTE rather than a remote because it replicates with the player, arrives before any
	shop can open, and can be re-asserted for a test (/policy) without a second channel that could
	disagree with the first.

	FAILING CLOSED. A player whose policy we could not read is treated as restricted. Showing a loot
	box to someone Roblox says must not see one is a policy breach; hiding one from someone who could
	have bought it is lost revenue. Only after every retry, and it says so in the console.
]]

local Players = game:GetService("Players")
local PolicyService = game:GetService("PolicyService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local PolicyConfig = require(ReplicatedStorage.Config.PolicyConfig)

local PolicyGate = {}

local ATTEMPTS = 3
local RETRY_WAIT = 2
local FAIL_CLOSED = true

-- userId -> forced answer, set by /policy. Held separately from the real one so clearing the
-- override restores what Roblox actually said without asking again.
local override: { [number]: boolean } = {}
local actual: { [number]: boolean } = {}

local function apply(player: Player)
	local forced = override[player.UserId]
	local answer = if forced ~= nil then forced else actual[player.UserId]
	player:SetAttribute(PolicyConfig.ATTR, answer == true)
end

local function resolve(player: Player)
	for attempt = 1, ATTEMPTS do
		local ok, info = pcall(function()
			return PolicyService:GetPolicyInfoForPlayerAsync(player)
		end)
		if ok and type(info) == "table" then
			actual[player.UserId] = info.ArePaidRandomItemsRestricted == true
			apply(player)
			return
		end
		if not player.Parent then
			return -- left mid-retry
		end
		warn(`[PolicyGate] policy lookup for {player.Name} failed (attempt {attempt}): {info}`)
		task.wait(RETRY_WAIT)
	end
	actual[player.UserId] = FAIL_CLOSED
	apply(player)
	warn(`[PolicyGate] {player.Name}: no policy answer after {ATTEMPTS} tries; treating as restricted`)
end

-- True when this player must not be offered paid random items. The attribute is the answer, so a
-- /policy override is honoured here exactly as it is in the UI.
function PolicyGate.restricted(player: Player): boolean
	return PolicyConfig.restricted(player)
end

-- nil clears the override and puts the real answer back. Returns what the player now reads as.
function PolicyGate.setOverride(player: Player, value: boolean?): boolean
	override[player.UserId] = value
	apply(player)
	return PolicyConfig.restricted(player)
end

function PolicyGate.overrideOf(player: Player): boolean?
	return override[player.UserId]
end

function PolicyGate.actualOf(player: Player): boolean?
	return actual[player.UserId]
end

function PolicyGate:Start()
	local function watch(player: Player)
		-- Restricted until proven otherwise: the lookup is a web call and a shop can be opened before
		-- it lands, so the permissive answer must never be the one that is up while we wait.
		player:SetAttribute(PolicyConfig.ATTR, true)
		task.spawn(resolve, player)
	end
	Players.PlayerAdded:Connect(watch)
	for _, player in Players:GetPlayers() do
		watch(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		override[player.UserId] = nil
		actual[player.UserId] = nil
	end)
end

return PolicyGate
