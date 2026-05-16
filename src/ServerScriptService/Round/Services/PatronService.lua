--[[
	PatronService — one-shot "Choose Your God" ceremony at match start.

	Set 17 TFT opens the match with a patron pick: every player is whisked
	to the central platform, two random gods are offered, the player walks
	their Little Legend up to one of the altars to pick that god as their
	patron for the rest of the match. The choice is sticky — stored on
	`state.patron`.

	Today the patron is *recorded* but has no mechanical effect; abilities
	tied to the patron will be wired in later. This module exists to lock
	in the identity + the in-world pick moment.

	Reuses the spacegod teleport / altar infrastructure:
	  • `SpaceGodTeleportIn`/`Out` move each human onto the platform.
	  • `GodStage.GetSpawnPosition(slot)` is the per-slot spawn anchor.
	  • Client `AltarVote` polls proximity to the vote anchors and fires
	    `PatronPick(altarIndex)` when in claim radius (the "patron" mode).
	  • `PatronOffer` is the open/close UI signal — payload mirrors
	    `SpaceGodOffer` so the client can render the existing card overlay
	    with a different title.

	Bots auto-assign a random patron from the same two rolled gods so the
	pick distribution feels seeded with personality even in a solo lobby.

	One run per server boot — `MatchLifecycle` calls `RoundManager.Start`
	once, which calls `PatronService.Run` before the planning loop.
--]]

local Players             = game:GetService("Players")
local ReplicatedStorage   = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local Workspace           = game:GetService("Workspace")

local Remotes   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local SpaceGods = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("SpaceGods"))

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local BotManager  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Bot"):WaitForChild("BotManager"))
local Arena       = require(ServerScriptService:WaitForChild("World"):WaitForChild("Arena"))
local GodStage    = require(ServerScriptService:WaitForChild("World"):WaitForChild("GodStage"))

local PatronOffer         = Remotes.Get("PatronOffer")
local PatronPick          = Remotes.Get("PatronPick")
local SpaceGodTeleportIn  = Remotes.Get("SpaceGodTeleportIn")
local SpaceGodTeleportOut = Remotes.Get("SpaceGodTeleportOut")

local PatronService = {}

local context = {}     -- { pushSnapshot, podiumForPlayer } — injected by Main

function PatronService.Init(opts)
	context = opts or {}
end

local function alivePlayers()
	local out = {}
	for _, player in ipairs(Players:GetPlayers()) do
		local s = PlayerState.Get(player)
		if s and not s.eliminated and (s.health or 0) > 0 then
			table.insert(out, player)
		end
	end
	return out
end

local function aliveBots()
	local out = {}
	for _, bot in ipairs(BotManager.All()) do
		local s = PlayerState.Get(bot)
		if s and not s.eliminated and (s.health or 0) > 0 then
			table.insert(out, bot)
		end
	end
	return out
end

local function colorTuple(rgb)
	rgb = rgb or { 255, 255, 255 }
	return { rgb[1] / 255, rgb[2] / 255, rgb[3] / 255 }
end

-- Build the client-safe card payload for one god. Same shape SpaceGodPicker
-- already renders — no offer label since the patron pick is purely about
-- identity (the title sits in for the body text).
local function cardFor(godId)
	local god = SpaceGods.Get(godId)
	if not god then return nil end
	return {
		godId   = godId,
		godName = god.name,
		title   = god.title,
		color   = colorTuple(god.color),
		icon    = god.icon,
		label   = "Pledge to " .. (god.name or "this god"),
	}
end

local function assignPatron(player, godId)
	local state = PlayerState.Get(player)
	if not state then return end
	state.patron = godId
	-- Patron pledge also counts as one tick of god affinity — gives players
	-- a head start toward Stage-5 alignment (they only need one more X-4
	-- pick of the same god to lock in the boon).
	state.godAffinity = state.godAffinity or {}
	state.godAffinity[godId] = (state.godAffinity[godId] or 0) + 1
	-- Spawn the figurine on the player's podium patron pedestal so the
	-- choice reads at a glance in-world. Works for bots too — both have
	-- podium entries through the same lookup.
	local podium = context.podiumForPlayer and context.podiumForPlayer(player)
	if podium then
		Arena.SetPatronStatue(podium, godId, { slot = "self" })
	end
	if context.pushSnapshot and not BotManager.IsBot(player) then
		context.pushSnapshot(player)
	end
end

-- One run = the start-of-match patron ceremony. Blocks the caller until
-- every alive human has picked OR the deadline fires.
function PatronService.Run(durationSeconds)
	durationSeconds = durationSeconds or 18
	local players = alivePlayers()
	local bots    = aliveBots()
	if #players == 0 and #bots == 0 then return end

	-- Roll the two gods globally (same model as SpaceGodService — everyone
	-- sees the same pair). Bail gracefully if the roster is too small.
	local gods = SpaceGods.RollGods(2, math.random)
	if #gods < 2 then
		print("[PATRON] roster too small (<2 gods); skipping ceremony")
		return
	end

	local endsAt = Workspace:GetServerTimeNow() + durationSeconds

	-- Light up the two altars with the rolled gods so the platform reads at a
	-- glance. The plaque shows the god name + title (no per-player offer text
	-- here — it's a patron pick, not an offer roll).
	local function altarEntry(godId)
		local g = SpaceGods.Get(godId)
		if not g then return nil end
		return {
			godId      = godId,
			godName    = g.name,
			title      = g.title,
			color      = colorTuple(g.color),
			icon       = g.icon,
			offerLabel = g.title or "",
		}
	end
	Arena.ShowGods({ altarEntry(gods[1]), altarEntry(gods[2]) })

	-- Teleport every human onto the voting platform (client-driven snap).
	for _, player in ipairs(players) do
		local state = PlayerState.Get(player)
		local slot = state and state.slot
		local spawnPos = slot and GodStage.GetSpawnPosition(slot)
		if spawnPos then
			SpaceGodTeleportIn:FireClient(player, { position = spawnPos })
		end
	end

	-- Move every bot onto the platform too — they have no client to drive
	-- the snap, so the server pivots their prefab directly, then sets them
	-- wandering randomly so the arena feels alive rather than full of
	-- statues frozen on spawn anchors.
	for _, bot in ipairs(bots) do
		local state = PlayerState.Get(bot)
		local slot = state and state.slot
		local spawnPos = slot and GodStage.GetSpawnPosition(slot)
		if spawnPos then
			local toCentre = Vector3.new(-spawnPos.X, 0, -spawnPos.Z)
			if toCentre.Magnitude < 1e-3 then toCentre = Vector3.new(0, 0, 1) end
			Arena.PivotSeatedTo(bot, spawnPos, toCentre.Unit)
			Arena.StartWander(bot, {
				centre = Vector3.new(0, spawnPos.Y, 0),
				radius = 35,
				speed  = 12 + math.random() * 8,
			})
		end
	end

	-- Open the pick UI. SpaceGodPicker can render this since the card shape
	-- matches — the client uses payload.mode to swap its title.
	for _, player in ipairs(players) do
		PatronOffer:FireClient(player, {
			phase  = "open",
			mode   = "patron",
			endsAt = endsAt,
			cards  = { cardFor(gods[1]), cardFor(gods[2]) },
		})
	end

	-- Track who picked.
	local pickedBy = {}    -- [participant] = 1|2
	local pendingN = #players + #bots

	local allDone = Instance.new("BindableEvent")
	local conn
	conn = PatronPick.OnServerEvent:Connect(function(player, cardIndex)
		if pickedBy[player] then return end
		if cardIndex ~= 1 and cardIndex ~= 2 then return end
		local godId = gods[cardIndex]
		if not godId then return end
		assignPatron(player, godId)
		pickedBy[player] = cardIndex
		PatronOffer:FireClient(player, { phase = "close", pickedIndex = cardIndex })
		pendingN = pendingN - 1
		if pendingN <= 0 then allDone:Fire() end
	end)

	-- Bots auto-pick after a short stagger so the room doesn't end instantly.
	-- They split roughly 50/50 between the two gods — no strategic preference.
	local active = true
	task.spawn(function()
		for _, bot in ipairs(bots) do
			task.wait(0.6 + math.random() * 1.4)
			if not active then return end
			if pickedBy[bot] then continue end
			local idx = math.random(1, 2)
			assignPatron(bot, gods[idx])
			pickedBy[bot] = idx
			pendingN = pendingN - 1
			if pendingN <= 0 and active then allDone:Fire() end
		end
	end)

	-- Deadline race.
	task.spawn(function()
		local left = endsAt - Workspace:GetServerTimeNow()
		if left > 0 then task.wait(left) end
		allDone:Fire()
	end)

	allDone.Event:Wait()
	active = false
	if conn then conn:Disconnect() end

	-- Anyone who timed out gets the first god by default — better than
	-- leaving them patronless for the rest of the match.
	for _, player in ipairs(players) do
		if not pickedBy[player] then
			assignPatron(player, gods[1])
			pickedBy[player] = 1
			PatronOffer:FireClient(player, { phase = "close", pickedIndex = 1, autoPicked = true })
		end
	end

	allDone:Destroy()

	-- Send everyone back to their podium and dim the altars.
	for _, player in ipairs(players) do
		SpaceGodTeleportOut:FireClient(player, {})
	end
	for _, bot in ipairs(bots) do
		Arena.StopWander(bot)
		Arena.PivotSeatedHome(bot)
	end
	Arena.HideGods()
end

return PatronService
