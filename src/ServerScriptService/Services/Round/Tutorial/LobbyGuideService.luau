--!strict
--@title: LobbyGuideService
--[[@description:
	What happens AFTER the first race. The player lands in a public lobby knowing how to drive and
	nothing else, so they are walked through two beats: buy Mini Mode off Armin's shelf (which is
	where they learn abilities are a thing you own), then press PLAY (which is what the Volts they
	just spent are earned back on, and the control every later session starts with).

	This file only decides WHICH beat is live and stamps it on the player as the LobbyGuide attribute;
	Controllers/Tutorial/LobbyGuideController draws it -- a beam to the shelf, the click icon on the
	button. Beats are satisfied by state the rest of the game already writes -- ownership for the
	shelf, a matchmaking ticket for the queue -- so nothing here has to be told when the player is
	done. The one thing it IS told is a give-up: `skip`, the end screen's PLAY AGAIN -- which also
	arrives the other way round, as an `autoQueue` mode in the teleport data of a player coming home
	from the tutorial place, since that server cannot form a queue itself.

	A GIVE-UP DEFERS, IT DOES NOT SPEND. PLAY AGAIN, a session that dies mid-beat and a player who
	reaches the queue without buying all leave the profile alone, so the beats are offered again on the
	next join -- up to LobbyGuideConfig.MaxSessions, after which they are marked walked. Every one of
	those used to write the guide off on the spot, which is why most first-timers never saw the shelf.

	The merchant beat tops the player up to LobbyGuideConfig.MinVolts before it opens: pointing a new
	player at a 50-Volt purchase they cannot afford is worse than not pointing at all. Pair it with
	StockShopConfig.Pool.Pinned, which keeps Mini Mode on every shelf.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Zones = require(ReplicatedStorage.Scripts.Zones)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Network = require(ReplicatedStorage.Scripts.Network)
local Log = require(ReplicatedStorage.Scripts.Log)
local LobbyGuideConfig = require(ReplicatedStorage.Config.LobbyGuideConfig)
local KartShopConfig = require(ReplicatedStorage.Config.KartShopConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")
local MatchService = Import("MatchService")

local LobbyGuideService = {}

local ATTR = LobbyGuideConfig.ATTR
local PROFILE_KEY = "Tutorial"
local PROFILE_FIELD = "Guide"
local TRIES_FIELD = "GuideTries"
local TOPPED_FIELD = "GuideToppedUp"
local DONE = "done"
local POLL = 1
-- Told to the client so it can say WHY the server refused something (the training pad and the queue
-- pads are walk-into triggers: nothing on those paths is client-side to notice).
local BLOCK_REMOTE = "LobbyGuideBlocked"
-- The admin overhead view (Controllers/Tutorial/OnboardingDebug). Answers the whole server at once
-- because that is the question -- who is stuck -- and re-checks admin here: the client's IsAdmin
-- attribute only stops a non-admin bothering to ask.
local ROSTER_REMOTE = "OnboardingRoster"
-- The end screen's PLAY AGAIN, which gives up the beats to go straight back into a real race.
local SKIP_REMOTE = "LobbyGuideSkip"
local PROFILE_WAIT = 20
-- Consecutive failed polls before the guide lets the player go. See the loop in `start`.
local TICK_STRIKES = 5

-- Funnel step per beat: the step a beat reports when it is ANSWERED. The arrows going up used to be
-- steps too (`Merchant`, `Queue`) and reported 100% forever, because the guide raises each of them in
-- the same tick as the step before it -- see AnalyticsConfig.LobbyGuide. What a beat's arrow could not
-- get done is a custom event instead, where a player who never did it is honestly absent.
local FUNNEL_NAME = "LobbyGuide"
local FUNNEL = { merchant = "Bought", queue = "Queued", wheel = "Opened", spray = "Wore",
	leave = "Left", race = "Raced" }
local SKIPPED_EVENT = "GuideSkipped"
local UNBOUGHT_EVENT = "GuideQueuedUnbought"
local LEFT_EVENT = "GuideLeft"

type Guide = {
	player: Player,
	step: string?,
	toppedUp: boolean,
	fired: { [string]: boolean },
	met: { [string]: boolean },
	startedAt: number,
	-- The match the player was in when the guide OPENED, so the tutorial race they are still sitting
	-- in when TutorialService.complete hands over here is not read as the beat's own answer.
	originMatchId: string?,
	stop: boolean,
	autoQueueAt: number?,
	autoQueueRetry: number?,
	-- WHAT THIS OFFER IS WORTH, settled on the way out (see `settle`). `asked` means an arrow actually
	-- went up; `given` is what was already true when the guide opened, so `answered` can mean something
	-- the player did rather than something they walked in owning.
	-- WHEN THE SPRAY WENT ON, so the kart can have the screen to itself before the last arrow (see the
	-- `look` gate). Set once, on the tick that first sees it worn.
	woreAt: number?,
	-- ...and when it was WON, for the same reason one beat earlier: the reveal is still playing when the
	-- crate grants it (see the `spray` gate).
	wonAt: number?,
	asked: boolean,
	answered: boolean,
	-- Gates that have opened at least once, so one that is spent by being answered stays open.
	open: { [string]: boolean },
	-- The spray beat has looked for something to wear once (see `ensureSprayToWear`). One attempt per
	-- guide: it either handed one over or the beat was passed, and neither wants re-running every tick.
	sprayChecked: boolean,
	given: { [string]: boolean }?,
	settled: boolean,
}
local guides: { [Player]: Guide } = {}
-- Given up for THIS session only (see `defer`). Session-local rather than a profile field because
-- that is exactly what it means: the beats stand down until the player comes back.
local deferred: { [Player]: boolean } = {}

local function profile(player: Player, field: string): any
	return DataService:Get(player, { PROFILE_KEY, field })
end

local function setProfile(player: Player, field: string, value: any)
	DataService:Set(player, { PROFILE_KEY, field }, value)
end

local function fire(guide: Guide, step: string?)
	if not step or guide.fired[step] then
		return
	end
	guide.fired[step] = true
	Analytics.funnel(guide.player, FUNNEL_NAME, step)
end

local function matchIdOf(player: Player): string?
	local match = Import("MatchManager"):MatchOf(player)
	return if match then match.id else nil
end

-- Does the player own a spray -- any spray, on any kart? The wheel beat is answered by one appearing
-- and the spray beat needs one to exist before it can ask for anything, and both are the same read.
local function ownsAnySpray(player: Player): boolean
	local owned = DataService:Get(player, "OwnedKartSkins")
	return type(owned) == "table" and next(owned) ~= nil
end

-- Is a spray actually ON one of their karts? What the spray beat is asking for. Read off the equip map
-- rather than off a click, so wearing one from anywhere answers it.
--
-- OWNED as well as equipped, which is not belt and braces: an equip row outlives the ownership behind
-- it (a revoke, a migration), and the garage already refuses to WEAR one it does not own
-- (GarageData.equippedSkinOf answers "Default"). Reading the row alone would finish the beat over a
-- kart the player is looking at wearing nothing.
local function wearingSpray(player: Player): boolean
	local worn = DataService:Get(player, "EquippedKartSkins")
	if type(worn) ~= "table" then
		return false
	end
	local KartShop = Import("KartShopService")
	for kartId, skinId in worn do
		if type(skinId) == "string" and skinId ~= "" and skinId ~= "Default"
			and KartShop.ownsSkin(player, skinId, tostring(kartId))
		then
			return true
		end
	end
	return false
end

-- The kart the garage will open on, which is the one the spray has to be on to be findable: the strip
-- lists the FOCUSED kart, and a paint sitting on some other kart is a beat asking the player to wear
-- something that is not on the screen in front of them.
local function guideKart(player: Player): string?
	local equipped = DataService:Get(player, "EquippedKart")
	if type(equipped) == "string" and equipped ~= "" then
		return equipped
	end
	return Import("KartShopService").ownedDrivableKarts(player)[1]
end

-- THE BEAT HAS TO BE ANSWERABLE, and left to the wheel alone it often is not. The guaranteed paint
-- only fires while the wheel beat is live (`guaranteedSpray`), the roll skips rows already owned, and
-- what it pays unlocks on ONE kart picked by weight -- which need not be the kart the garage opens on.
-- Any of those leaves a player standing in the garage being asked to wear a spray that is not there,
-- and every beat after this one is gated behind it: the onboarding simply never ends.
--
-- So the beat hands one over itself rather than hoping. Returns whether there is now something to
-- wear; false is the caller's cue to PASS the beat rather than hold the player on it.
local function ensureSprayToWear(player: Player): boolean
	local KartShop = Import("KartShopService")
	local kartId = guideKart(player)
	if not kartId then
		return false -- no kart to paint: nothing this beat asks for can be done
	end
	local owned = DataService:Get(player, "OwnedKartSkins")
	if type(owned) == "table" then
		for _, entry in owned do
			if type(entry) == "string" then
				local id = string.match(entry, "^.*:(.+)$") or entry
				if id ~= "Default" and KartShop.ownsSkin(player, id, kartId) then
					return true -- already something on this kart to put on
				end
			end
		end
	end
	local skinId = LobbyGuideConfig.StarterSpray
	if not (type(skinId) == "string" and KartShopConfig.skinById(skinId)) then
		warn(`[LobbyGuide] LobbyGuideConfig.StarterSpray ({tostring(skinId)}) is not a KartShopConfig paint; the spray beat will be passed`)
		return false
	end
	-- Scoped to the kart, exactly like the wheel's own payout: the guide is teaching what a spray is,
	-- not handing out the shop's outright unlock.
	KartShop.GrantSkin(player, skinId, AnalyticsConfig.RewardSource.Tutorial, kartId)
	local ok = KartShop.ownsSkin(player, skinId, kartId)
	if ok then
		Log.printf("[LobbyGuide] %s had no spray to wear; granted %s on %s", player.Name, skinId, kartId)
	end
	return ok
end

-- CAN THIS BEAT BE ASKED FOR YET? A gated beat waits rather than being skipped: what it is waiting for
-- arrives in a race, so the guide goes quiet until it does (see `nextStep`). Everything ungated is
-- ready by definition.
--
-- LATCHED once open, like `satisfied` and for a sharper reason: a gate says when a beat may first be
-- ASKED, not whether it is still being asked. The wheel gate is a crate sitting in the backpack, and
-- answering that beat is what spends it -- unlatched, the beat would stop being askable in the same
-- tick it was answered and the guide would sit waiting on a crate that is never coming back.
local function ready(guide: Guide, step: LobbyGuideConfig.Step): boolean
	local gate = step.needs
	if not gate or guide.open[step.id] then
		return true
	end
	local open = false
	if gate == "wheel" then
		open = Import("InventoryService"):GetCount(guide.player, LobbyGuideConfig.WheelItem) > 0
	elseif gate == "spray" then
		-- Not the moment they own it: the crate is spent before its card has finished opening, and an
		-- arrow to the garage over that card is onboarding reading the reveal out from under them.
		local won = guide.wonAt
		open = won ~= nil and os.clock() - won >= LobbyGuideConfig.WheelRevealDelay
	elseif gate == "look" then
		-- The kart gets the screen. Nothing is pointed at for SprayLookDelay after the spray goes on -- an
		-- arrow arriving on top of the payoff is onboarding talking over the moment it just built.
		local wore = guide.woreAt
		open = wore ~= nil and os.clock() - wore >= LobbyGuideConfig.SprayLookDelay
	else
		warn(`[LobbyGuide] step {step.id} names an unknown gate {gate}; treating it as open`)
		open = true
	end
	if open then
		guide.open[step.id] = true
	end
	return open
end

-- Has the beat already been answered? Read off state other systems own, never off a flag this file
-- would have to be told to set -- but LATCHED once seen, because most of that state is momentary.
local function satisfied(guide: Guide, stepId: string): boolean
	if guide.met[stepId] then
		return true
	end
	local player = guide.player
	local done = true
	if stepId == "merchant" then
		done = Import("AbilityService").ownsAbility(player, LobbyGuideConfig.ShopItem)
	elseif stepId == "queue" then
		-- A TICKET, however they got one. The beat points at the PLAY button, which queues through
		-- MatchmakingService and never touches the pad flag -- but a player who walks onto a pad
		-- instead has still done the thing the beat is asking for, so both count.
		--
		-- ...and BEING IN A MATCH counts as well, which is the only test that survives the fill. A
		-- first-timer's first two queues fill instantly (BotConfig onboarding), so the ticket can be
		-- gone again before the 1s poll below ever sees it -- and a duel or a party pull never makes
		-- one at all. Every one of those left the beat unanswered, paused for the race by the
		-- lobby-side check, and pointing at PLAY again the moment the player walked back into the
		-- lobby: the arrow still up on somebody who had just finished a match.
		local id = matchIdOf(player)
		done = Import("MatchmakingService").HasTicket(player.UserId)
			or player:GetAttribute(Zones.QUEUE_ATTR) == true
			or player:GetAttribute(Zones.ATTR) == Zones.Zone.Queue
			or (id ~= nil and id ~= guide.originMatchId)
	elseif stepId == "wheel" then
		-- The SPRAY, not the missing crate: a wheel can be sold or gifted away, and the beat is about
		-- what came out of it. Its drop is forced to a spray while this beat is live (guaranteedSpray),
		-- so opening one is the only way this becomes true.
		done = ownsAnySpray(player)
	elseif stepId == "spray" then
		done = wearingSpray(player)
	elseif stepId == "leave" then
		-- The garage is shut, by the X or the back button or anything else. Nothing here asks HOW: a
		-- player who closed it during the look delay has already done the thing.
		--
		-- Only once the spray is ON, though. `satisfied` runs for every beat on every pass and latches,
		-- so without that half this beat would answer itself on the first tick of the session -- the
		-- garage is shut for a player who has never opened it.
		done = guide.met.spray == true and player:GetAttribute(Zones.GARAGE_ATTR) ~= true
	elseif stepId == "race" then
		-- The same question the queue beat asks, on its own latch: that one was answered two races ago,
		-- and this beat is asking for the race AFTER the spray went on.
		local raceId = matchIdOf(player)
		done = Import("MatchmakingService").HasTicket(player.UserId)
			or player:GetAttribute(Zones.QUEUE_ATTR) == true
			or player:GetAttribute(Zones.ATTR) == Zones.Zone.Queue
			or (raceId ~= nil and raceId ~= guide.originMatchId)
	end
	if done then
		guide.met[stepId] = true
	end
	return done
end

-- EVERY beat is tested each pass, not just the live one. Returning at the first unanswered beat meant
-- `satisfied` never ran for the ones behind it, so a player who walked past the shelf and pressed PLAY
-- had answered the queue beat in a way nothing ever looked at: stood on the merchant beat for the rest
-- of the session, beamed back at the shelf after every match, and reported as lost at `Bought` despite
-- being in the game loop the beats exist to reach.
-- Returns the live beat, and whether the guide is WAITING on a gate rather than done. The two
-- nils mean opposite things: waiting keeps the guide open with no arrow up (the thing it needs
-- arrives in a race), finished walks it off.
local function nextStep(guide: Guide): (LobbyGuideConfig.Step?, boolean)
	local live: LobbyGuideConfig.Step? = nil
	local waiting = false
	for _, step in LobbyGuideConfig.Steps do
		-- THE GATE IS ASKED FIRST, and a shut one skips `satisfied` entirely. A beat nobody is being asked
		-- cannot be answered by accident -- the last beat wants the race AFTER the spray went on, and
		-- every earlier race would otherwise latch it before the guide had drawn a single arrow for it.
		local open = ready(guide, step)
		if not open then
			waiting = waiting or not live
		elseif not satisfied(guide, step.id) and not live then
			live = step
		end
	end
	return live, waiting
end

-- IN ORDER, AND NO FURTHER. Roblox backfills every step below the one you report, so a `Queued` from a
-- player who never bought would invent the purchase -- which is the whole reason the out-of-order path
-- in `tick` is a custom event rather than a step.
local function reportAnswered(guide: Guide)
	for _, step in LobbyGuideConfig.Steps do
		if not guide.met[step.id] then
			break
		end
		fire(guide, FUNNEL[step.id])
	end
end

-- "Go buy it" has to be advice they can take. ONCE PER PROFILE, not once per session: the guide is
-- re-offered on the next join (up to MaxSessions), so a session-scoped flag paid a player who took the
-- top-up, spent it on the wheel the same shelf sells, and rejoined -- three times over.
local function ensureVolts(guide: Guide)
	if guide.toppedUp or profile(guide.player, TOPPED_FIELD) == true then
		return
	end
	guide.toppedUp = true
	setProfile(guide.player, TOPPED_FIELD, true)
	local volts = tonumber(DataService:Get(guide.player, "Coins")) or 0
	local short = LobbyGuideConfig.MinVolts - volts
	if short <= 0 then
		return
	end
	DataService:Increment(guide.player, "Coins", short)
	Analytics.earnedVolts(guide.player, short, AnalyticsConfig.Transaction.GuideTopUp)
	Log.printf("[LobbyGuide] %s topped up %d Volts for the merchant beat", guide.player.Name, short)
end

local function finish(guide: Guide)
	guide.stop = true
	guide.player:SetAttribute(ATTR, nil)
	setProfile(guide.player, PROFILE_FIELD, DONE)
	Log.printf("[LobbyGuide] %s finished the lobby guide", guide.player.Name)
end

-- WHAT AN OFFER IS SPENT ON. `GuideTries` is the ceiling on how many times the beats may be raised at
-- all, and it only means "asked enough" if it counts the offers that ASKED and got nothing back.
--
-- A run spans two races now. A session that buys the ability, queues and races is real progress even
-- though the wheel beat is still a race away -- and spending it identically to a session the player
-- ignored is how somebody who IS answering gets cut off before the half of the guide that pays. The
-- other end is the same unfairness upside down: a guide that spent the whole session waiting on a gate
-- never asked for anything, so there was nothing to refuse.
--
-- So the offer is handed back on the way out when either holds: nothing was ever asked, or something
-- was answered that was not already true when it opened. Still counted UP FRONT (see `start`), so a
-- server that dies with the guide open spends one rather than asking forever.
local function settle(guide: Guide)
	if guide.settled then
		return
	end
	guide.settled = true
	if guide.asked and not guide.answered then
		return -- asked, ignored: exactly what the ceiling is counting
	end
	local tries = tonumber(profile(guide.player, TRIES_FIELD)) or 0
	if tries > 0 then
		setProfile(guide.player, TRIES_FIELD, tries - 1)
		Log.printf("[LobbyGuide] %s keeps offer %d/%d (%s)", guide.player.Name, tries,
			LobbyGuideConfig.MaxSessions, if guide.answered then "answered a beat" else "never asked")
	end
end

-- STAND DOWN, DO NOT SPEND. The difference from `finish` is the whole point: nothing is written to the
-- profile, so `start` offers the beats again on the next join until MaxSessions says it has been asked
-- enough. Every give-up runs through here -- PLAY AGAIN, a queue reached without buying -- because the
-- thing they all have in common is that the player did something ELSE, not that they refused.
local function defer(player: Player, why: string)
	local guide = guides[player]
	if guide then
		settle(guide)
		guide.stop = true
		guides[player] = nil
	end
	deferred[player] = true
	player:SetAttribute(ATTR, nil)
	Log.printf("[LobbyGuide] %s: beats stand down (%s) — offered again next join", player.Name, why)
end

local function tick(guide: Guide)
	local player = guide.player
	local step, waiting = nextStep(guide)
	reportAnswered(guide)
	-- Taken AFTER the first nextStep, which is what latches everything already true into `met`: a player
	-- who walks in owning Mini Mode has not answered that beat, they simply never owed it.
	if guide.met.wheel and not guide.wonAt then
		guide.wonAt = os.clock()
	end
	if guide.met.spray and not guide.woreAt then
		guide.woreAt = os.clock()
	end
	if not guide.given then
		guide.given = table.clone(guide.met)
	elseif not guide.answered then
		local given = guide.given :: { [string]: boolean }
		for id in guide.met do
			if not given[id] then
				guide.answered = true
				break
			end
		end
	end
	if not step then
		if waiting then
			-- The beat it owes needs something a race hands over. Stand the arrow down and keep the guide
			-- open: finishing here would spend the whole run on the walk back to the lobby.
			guide.step = nil
			player:SetAttribute(ATTR, nil)
			return
		end
		finish(guide)
		return
	end

	-- They got to the game loop the long way round: queued without ever buying. Stop asking. An arrow
	-- still pointing at a shelf once the player has started racing is onboarding talking over the game,
	-- and the beat cannot be answered later anyway -- the guide is one session and this is it.
	if step.id == "merchant" and guide.met.queue then
		Analytics.custom(player, UNBOUGHT_EVENT)
		defer(player, "queued without buying")
		return
	end
	guide.step = step.id

	if step.id == "merchant" then
		ensureVolts(guide)
	end

	-- NOTHING TO WEAR IS NOT A REASON TO STOP, and BOTH spray beats can land there. The wheel beat is
	-- answered by owning a spray, not by opening the crate -- so a wheel that paid something else (its
	-- guaranteed paint skips rows already owned) leaves the arrow on a backpack that no longer holds a
	-- wheel, which is the hang this whole block exists to stop. The beat after it is the same problem one
	-- step later. Either the player leaves here with a spray on the kart the garage opens on, or both
	-- beats are marked answered and the guide walks on to the race. What it must never do is stand here.
	local wheelSpent = step.id == "wheel"
		and Import("InventoryService"):GetCount(player, LobbyGuideConfig.WheelItem) <= 0
	if (step.id == "spray" or wheelSpent) and not guide.sprayChecked then
		guide.sprayChecked = true
		if not ensureSprayToWear(player) then
			guide.met.wheel = true
			guide.met.spray = true
			Log.printf("[LobbyGuide] %s: no spray to wear and none could be granted — both spray beats passed", player.Name)
			return
		end
	end

	-- Paused, not finished: a player who is racing or in the garage still owes this beat, they just
	-- must not be shown a beam across a world they are not standing in.
	local zone = player:GetAttribute(Zones.ATTR)
	if typeof(zone) == "string" and not Zones.isLobbySide(zone) then
		player:SetAttribute(ATTR, nil)
		return
	end

	-- THE ROUND FINDS THEM (LobbyGuideConfig.AutoQueue): no arrow, no button lesson -- once the
	-- merchant beat is answered the server queues the player itself. The beat still answers the same
	-- way (`satisfied` sees the ticket), so a formed match walks the guide to finish exactly as a
	-- press would have. Enqueue is retried on a throttle rather than trusted: a refusal (a duel
	-- prompt up, a queue the player just left) costs one quiet retry, never a stuck guide.
	if (step.id :: string) == "queue" and LobbyGuideConfig.AutoQueue then
		player:SetAttribute(ATTR, nil)
		local now = os.clock()
		if not guide.autoQueueAt then
			guide.autoQueueAt = now + LobbyGuideConfig.AutoQueueDelay
		end
		if now >= (guide.autoQueueAt :: number) and now >= (guide.autoQueueRetry or 0) then
			guide.autoQueueRetry = now + 5
			Import("MatchmakingService").EnqueueGroup({ player }, LobbyGuideConfig.QueueMode)
		end
		return
	end

	guide.asked = true -- an arrow is going up: this offer has now asked for something
	player:SetAttribute(ATTR, step.id)
end

-- Waits for a profile rather than assuming one: this runs on join, and the guide's every decision is
-- a profile read.
local function waitForProfile(player: Player): boolean
	local deadline = os.clock() + PROFILE_WAIT
	while os.clock() < deadline do
		if DataService:GetProfile(player) then
			return true
		end
		if not player.Parent then
			return false
		end
		task.wait(0.5)
	end
	return false
end

function LobbyGuideService.start(player: Player, force: boolean?)
	if guides[player] then
		guides[player].stop = true
	end
	if not LobbyGuideConfig.Enabled and not force then
		return
	end
	-- THE BEATS ARE LOBBY-SIDE, and this is not a preference. A reserved match server has no shelf, no
	-- PLAY button and nobody to race; what it does have is TutorialService.complete calling us the
	-- moment the first race ends, which ran a whole guide there and — the flag being written when a
	-- guide STARTED, as it was then — sent the player home already marked `done`. The lobby beats then
	-- never played for anyone whose tutorial teleported, which is everyone outside Studio.
	if not MatchService:IsHubServer() then
		return
	end
	task.spawn(function()
		-- KEPT WAITING, not given up on. This was a single 20s window, and missing it ended the guide for
		-- that player's whole session: `start` is called once on PlayerAdded, nothing calls it again, and
		-- the tries counter is only spent further down — so a profile that arrived at 21 seconds read
		-- afterwards as "guide never ran", with no record of why. On a busy server a slow profile load is
		-- exactly the thing that runs long. The player leaving is the only exit (waitForProfile returns
		-- false the moment `player.Parent` goes nil), so this cannot spin on nobody.
		local waited = 0
		while not waitForProfile(player) do
			if not player.Parent then
				return
			end
			waited += PROFILE_WAIT
			warn(string.format("[LobbyGuide] %s profile still not loaded after %ds; the beats are waiting",
				player.Name, waited))
		end
		-- The guide is the tutorial's tail, so it needs the tutorial to have happened. `force` is the
		-- admin command replaying it.
		if not force then
			if profile(player, "Completed") ~= true then
				return
			end
			if profile(player, PROFILE_FIELD) == DONE then
				return
			end
			-- Deferred THIS session, and the only reason this is checked here: `leaveFirstRace` skips and
			-- then completes, and completing hands straight over to us. Without it PLAY AGAIN would give
			-- up the beats and be handed them back a tick later, on the one server where the tutorial
			-- runs in-lobby.
			if deferred[player] then
				return
			end
			-- OFFERED, not walked. Counted at the top so a session that dies mid-beat still spends one:
			-- the alternative is a player who crashes at the shelf every time being asked forever. It is
			-- handed back on the way out where the offer earned it -- see `settle`, which is what makes
			-- this a ceiling on being IGNORED rather than on how many joins a two-race guide may take.
			local tries = (tonumber(profile(player, TRIES_FIELD)) or 0) + 1
			if tries > LobbyGuideConfig.MaxSessions then
				setProfile(player, PROFILE_FIELD, DONE)
				Log.printf("[LobbyGuide] %s was offered the beats %d times without answering — done asking",
					player.Name, LobbyGuideConfig.MaxSessions)
				return
			end
			setProfile(player, TRIES_FIELD, tries)
		end

		local guide: Guide = { player = player, step = nil, toppedUp = false, fired = {}, met = {},
			startedAt = os.clock(), originMatchId = matchIdOf(player), stop = false,
			asked = false, answered = false, given = nil, settled = false, woreAt = nil, wonAt = nil,
			open = {}, sprayChecked = false }
		guides[player] = guide
		-- Opened up front rather than left to step 1. A player who already owns Mini Mode starts on the
		-- QUEUE beat, whose first report is step 3 -- and a recurring step above 1 with no open session
		-- is dropped on the floor, so those runs would have logged nothing.
		Analytics.beginSession(player, FUNNEL_NAME)
		-- Step 1 is the RETURN itself, reported the moment a finished profile is seen lobby-side. It is
		-- what makes "the race lost them on the way home" visible: Tutorial's last step is recorded on
		-- the match server, and everything after it happens over here.
		fire(guide, "Returned")
		-- A THROW IN HERE IS A PLAYER LOCKED OUT OF THE LOBBY, so the loop never takes one on the chin:
		-- the beat's every test is a call into another service (ownership, tickets, the live match), and
		-- an error in any of them would kill this thread with the attribute still stamped and `guides`
		-- still holding the player -- arrow up, menus held, nothing left running to clear either. Let go
		-- rather than retry forever: whatever is broken is not going to fix itself in another second.
		local strikes = 0
		while not guide.stop and player.Parent do
			local ok, err = pcall(tick, guide)
			if ok then
				strikes = 0
			else
				strikes += 1
				warn(`[LobbyGuide] beat poll failed for {player.Name}: {err}`)
				if strikes >= TICK_STRIKES then
					finish(guide)
					break
				end
			end
			task.wait(POLL)
		end
		if guides[player] == guide then
			guides[player] = nil
		end
	end)
end

-- IS THIS OPEN THE GUIDED ONE? The wheel beat sends a player who has never opened one to the backpack,
-- and the beat AFTER it points at the garage and asks them to wear what came out -- so the drop is
-- forced to a spray for exactly this open (InventoryService.rollOne). A rental or an ability skin is a
-- fine pull and a dead end here: there is nothing to put on a kart, and the next arrow would point at
-- a garage with nothing new in it.
--
-- Live beat only, never a profile flag: the moment they own a spray the beat is answered and every
-- later wheel rolls the real table.
function LobbyGuideService.guaranteedSpray(player: Player): boolean
	local guide = guides[player]
	-- The BEAT, not the live step: `guide.step` is nil for as long as the player is off in a race or
	-- standing behind a gate, and the crate can land in either. Open-and-unanswered is the window the
	-- beat is actually asking about.
	return guide ~= nil and guide.open.wheel == true and not guide.met.wheel
end

-- PLAY AGAIN on the first race's end screen. They are going straight back into a real match, which is
-- what the beats exist to get them to -- so pointing them at a shelf afterwards is asking them to walk
-- back out of the thing they just asked for. Marks the guide walked whether or not it is running yet:
-- on a teleport this press lands before the hub has started one.
function LobbyGuideService.skip(player: Player)
	local guide = guides[player]
	if guide then
		-- A WIN that reads exactly like a quit: the beats stop where they stand, so the funnel's last
		-- word on this player is whichever step they had reached. Counted here instead.
		Analytics.custom(player, SKIPPED_EVENT, 1, { guide.step or "starting" })
	end
	-- DEFERRED, NOT SPENT, and this is the single biggest reason the shelf went unseen: PLAY AGAIN is
	-- the end screen's primary button, it lands here, and it used to write the guide off for good --
	-- so most first-timers were never once shown Armin. The press means "not now, I asked for a race",
	-- which is answered by giving them the race and putting the arrow back up when they next stand in
	-- the lobby.
	defer(player, "play again")
end

-- CLOSE THE BEATS WITHOUT RUNNING THEM, for a player they are no longer about: the back-fill in
-- TutorialService for an account that raced its way past onboarding with an unfinished first race.
-- `skip` cannot do this job any more -- it defers, which is the point of it.
function LobbyGuideService.dismiss(player: Player)
	local guide = guides[player]
	if guide then
		guide.stop = true
		guides[player] = nil
	end
	deferred[player] = nil
	player:SetAttribute(ATTR, nil)
	setProfile(player, PROFILE_FIELD, DONE)
end

-- PLAY AGAIN, from this side. The press happens on the tutorial's own reserved server, where there is
-- no queue to join at all (MatchmakingConfig.IsTutorialPlace refuses every launch), so the mode rides
-- home in the teleport data and is formed here the moment they land. Returns whether this player
-- arrived on one, so the join does not ALSO start the beats they just declined.
--
-- Retried rather than fired once: a player who is still arriving can be refused for a reason that
-- clears a second later (a MatchId the old server has not finished dropping, a character that has not
-- spawned), and a press that answers with nothing is the whole bug this replaces.
local AUTO_QUEUE_FIELD = "autoQueue"
local AUTO_QUEUE_WAIT = 30

local function autoQueueOnArrival(player: Player): boolean
	local ok, joinData = pcall(function()
		return player:GetJoinData()
	end)
	local td = if ok and typeof(joinData) == "table" then joinData.TeleportData else nil
	local mode = if typeof(td) == "table" then td[AUTO_QUEUE_FIELD] else nil
	if typeof(mode) ~= "string" then
		return false
	end
	task.spawn(function()
		if not waitForProfile(player) then
			return
		end
		LobbyGuideService.skip(player)
		local deadline = os.clock() + AUTO_QUEUE_WAIT
		while player.Parent and os.clock() < deadline do
			if Import("MatchmakingService").EnqueueGroup({ player }, mode) then
				Log.printf("[LobbyGuide] %s came back on PLAY AGAIN and is queued for %s", player.Name, mode)
				return
			end
			task.wait(1)
		end
		warn(`[LobbyGuide] {player.Name} came back on PLAY AGAIN but could not be queued for {mode}`)
	end)
	return true
end

-- `/lobbyguide reset`: clears the completion so the beats run again from the top.
function LobbyGuideService.reset(player: Player)
	local guide = guides[player]
	if guide then
		guide.stop = true
		guides[player] = nil
	end
	deferred[player] = nil
	player:SetAttribute(ATTR, nil)
	setProfile(player, PROFILE_FIELD, "")
	setProfile(player, TRIES_FIELD, 0)
end

-- Is this player mid-guide RIGHT NOW? Session-live on purpose: the profile flag says only that the
-- beats are finished for good, and a player who owes them can be stood in the garage or mid-race with
-- no live guide at all. Anything that wants to hold the lobby shut asks this instead, and it dies with
-- the session that raised it.
function LobbyGuideService.holding(player: Player): boolean
	if not (LobbyGuideConfig.Enabled and LobbyGuideConfig.HoldLobby) then
		return false
	end
	local guide = guides[player]
	return guide ~= nil and not guide.stop
end

-- ...and the narrower one, for the things the LAST beat is trying to get them to do. Racing is held
-- shut while they are being sent to the shelf and opens on the queue beat, because that beat IS
-- "press Play" -- a gate that stayed shut there would refuse the button it is pointing at.
function LobbyGuideService.holdingRace(player: Player): boolean
	local guide = guides[player]
	return LobbyGuideService.holding(player) and (guide == nil or guide.step ~= "queue")
end

-- Say why something was refused. The client owns the wording (NoticeConfig.Text.TutorialFirst); this only
-- names what was blocked, so a second caller cannot invent a second sentence for the same rule.
function LobbyGuideService.refuse(player: Player, what: string)
	Network:FireClient(BLOCK_REMOTE, player, what)
	Log.printf("[LobbyGuide] refused %s for %s: still walking the beats", what, player.Name)
end

export type Stage = { name: string, stage: string, owns: boolean, races: number, matchmade: number,
	volts: number, lesson: string?, lessonShort: string?, racing: boolean, session: string }

-- Where onboarding thinks this player is: profile first, live guide on top. Answers for a player who
-- never started a guide as well as one stood mid-beat, which is what makes it a roster row rather
-- than a debug print for the guide alone.
function LobbyGuideService.stageOf(player: Player): Stage
	local guide = guides[player]
	local step = if guide and not guide.stop then guide.step or "starting" else nil
	local stage
	if profile(player, "Completed") ~= true then
		stage = if profile(player, "Done") == true then "FIRST RACE (unfinished)" else "before the first race"
	elseif step then
		stage = `guide beat: {step}`
	elseif profile(player, PROFILE_FIELD) == DONE then
		stage = "onboarded"
	else
		local tries = tonumber(profile(player, TRIES_FIELD)) or 0
		stage = if tries > 0
			then `guide deferred ({tries}/{LobbyGuideConfig.MaxSessions} offers)`
			else "guide never ran"
	end
	-- Mid-first-race, the STAGE is the same word for the whole race ("FIRST RACE (unfinished)") and the
	-- interesting question is which lesson they are stuck on. Only a coached player has one.
	local coached = Import("TutorialService").debugOf(player)
	return {
		name = player.Name,
		stage = stage,
		owns = Import("AbilityService").ownsAbility(player, LobbyGuideConfig.ShopItem),
		races = tonumber(DataService:Get(player, "Races")) or 0,
		matchmade = tonumber(DataService:Get(player, "MatchmadeRaces")) or 0,
		volts = tonumber(DataService:Get(player, "Coins")) or 0,
		-- PAST THE LAST LESSON THERE IS NO LESSON NUMBER, only a score. The cursor sits one past the end
		-- once the sequence finishes, so printing it as an index read "lesson 4/3" for the whole rest of
		-- the race -- a number that cannot exist, next to an ability name that had gone blank.
		lesson = if not coached then nil
			elseif coached.done then string.format("lessons done — %d/%d answered", coached.taught, coached.of)
			else string.format("lesson %d/%d (%s) — %s — %d answered", coached.lesson, coached.of,
				coached.ability or "-", coached.waiting, coached.taught),
		-- The same fact at card width. The admin panel draws one row per person in a half-panel card,
		-- where the sentence above scales down to nothing.
		lessonShort = if not coached then nil
			elseif coached.done then string.format("done %d/%d", coached.taught, coached.of)
			else string.format("lesson %d/%d %s", coached.lesson, coached.of, coached.ability or ""),
		racing = MatchLayer.isMatch(player:GetAttribute(MatchLayer.KART_ATTR)),
		-- HOW THE SESSION IS GOING, next to where onboarding has them. "Left at the shelf" means one
		-- thing from someone who has been here twenty minutes and another from someone whose client
		-- took half a minute to load and then saw two races -- and answering that used to mean reading
		-- the WatchDog lines and this roster side by side.
		session = Import("WatchDog").sessionLine(player),
	}
end

function LobbyGuideService.summaryOf(player: Player): string
	local row = LobbyGuideService.stageOf(player)
	return string.format("%s — %s%s | %s %s | races %d (matchmade %d) | %d Volts | %s", row.name,
		row.stage, if row.lesson then " | " .. row.lesson else "",
		LobbyGuideConfig.ShopItem, if row.owns then "owned" else "NOT owned", row.races, row.matchmade,
		row.volts, row.session)
end

function LobbyGuideService.roster(): { string }
	local rows = {}
	for _, player in Players:GetPlayers() do
		table.insert(rows, LobbyGuideService.summaryOf(player))
	end
	return rows
end

local BEAT_MEANING: { [string]: string } = {
	starting = "left before the first arrow went up",
	merchant = "left at the shelf, never bought",
	queue = "bought, then left without ever queueing",
	wheel = "left with the wheel unopened",
	spray = "opened the wheel, left without wearing the spray",
	race = "wore the spray, left without racing it",
}

-- A leave mid-beat is the drop-off the funnel cannot tell from a player who stayed and ignored the
-- arrow. Shaped like TutorialService.auditLeave on purpose, including the split: the Log line carries
-- WHO and HOW LONG, and the warn/error row beside it carries NEITHER, because the log view collapses
-- identical messages into one row with a count -- which is the only way to read "how many quit at the
-- shelf" off a live server. Anything per-player makes every line unique and the tally is gone.
local function logAbandon(guide: Guide)
	local beat = guide.step or "starting"
	local where = BEAT_MEANING[beat] or beat
	Log.printf("[LobbyGuide] LEAVE %s | %s | %ds into the beats", guide.player.Name, where,
		math.floor(os.clock() - guide.startedAt))
	Analytics.custom(guide.player, LEFT_EVENT, 1, { beat })
	if guide.met.merchant then
		warn(string.format("[LobbyGuide] LEFT | %s", where))
	else
		-- Nothing bought and nothing queued: onboarding got NOTHING done, which is the row worth
		-- ranking. Same treatment TutorialService gives a player who left before the lights -- own
		-- thread at level 0, because this is a report rather than a fault in the caller, and
		-- PlayerRemoving must still finish.
		task.spawn(error, string.format("[LobbyGuide] ABANDONED | %s", where), 0)
	end
end

function LobbyGuideService.stateOf(player: Player): (string?, boolean)
	local guide = guides[player]
	return (guide and guide.step), profile(player, PROFILE_FIELD) == DONE
end

function LobbyGuideService:Init()
	Network.getRemoteEvent(BLOCK_REMOTE)
	Network.getRemoteFunction(ROSTER_REMOTE).OnServerInvoke = function(caller: Player)
		if not Import("AdminAuth").isAdmin(caller) then
			return {}
		end
		local rows = {}
		for _, other in Players:GetPlayers() do
			rows[tostring(other.UserId)] = LobbyGuideService.stageOf(other)
		end
		return rows
	end
	-- Nothing to validate and nothing to exploit: the only thing it can do is give up the player's own
	-- beats, which they can also do by simply not walking them.
	Network.OnServerEvent(SKIP_REMOTE):Connect(function(player: Player)
		LobbyGuideService.skip(player)
	end)
end

function LobbyGuideService:Start()
	-- No `Enabled` gate here: `start` carries it, and the PLAY AGAIN arrival below has to be answered
	-- whether or not the beats are switched on — the queue they came home for is not a beat.
	local function onPlayer(player: Player)
		if not autoQueueOnArrival(player) then
			LobbyGuideService.start(player)
		end
	end
	for _, player in Players:GetPlayers() do
		onPlayer(player)
	end
	Players.PlayerAdded:Connect(onPlayer)
	Players.PlayerRemoving:Connect(function(player)
		deferred[player] = nil
		local guide = guides[player]
		if guide then
			if not guide.stop then
				logAbandon(guide)
			end
			-- The profile is still loaded here (it is released after PlayerRemoving), so an offer this
			-- session did not deserve to spend is handed back on the way out like any other exit.
			settle(guide)
			guide.stop = true
			guides[player] = nil
		end
	end)
end

return LobbyGuideService
