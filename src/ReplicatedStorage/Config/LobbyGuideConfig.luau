--!strict
--@title: LobbyGuideConfig
--[[@description:
	The beats a player is walked through after their first race, and the look of the arrow beam
	that walks them there. Read by Services/Round/Tutorial/LobbyGuideService (server, picks the beat)
	and Controllers/Tutorial/LobbyGuideController (client, draws it).

	Order matters: Steps is walked front to back and the first one not yet satisfied is the live one.
]]

local LobbyGuideConfig = {}

LobbyGuideConfig.Enabled = true

LobbyGuideConfig.ATTR = "LobbyGuide"

-- The arrow the beam is tiled with: a white chevron pair, tinted by Beam.Color below.
--
-- ORIENTATION IS NOT OBVIOUS, and getting it wrong is why the first two attempts here rendered
-- sideways and then backwards. A Beam maps the texture's Y axis ALONG the beam and X ACROSS its
-- width, and +Y runs from Attachment1 back to Attachment0 -- so art that should read as "go that
-- way" has to point DOWN (-Y) in the image. Verified in-world, not from the docs. The original
-- `rbxassetid://79620205916135` pointed sideways for the same reason.
--
-- The tile is 1:3 (128x384). ArrowAspect keeps TextureLength tied to Width so a wider beam does not
-- stretch the chevrons.
LobbyGuideConfig.ArrowTexture = "rbxassetid://137129771162912"
LobbyGuideConfig.ArrowAspect = 3

-- The ability the merchant beat exists to sell. It is pinned onto every stock shelf
-- (StockShopConfig.Pool.Pinned) so this beat can never point at a shelf that isn't selling it.
LobbyGuideConfig.ShopItem = "MiniMode"

-- Floor topped up before the merchant beat opens, so "go buy it" is never advice the player cannot
-- take. Must stay >= the MiniMode Volts price in PriceConfig -- and well clear of it: the same shelf
-- sells crate_basic at 49 (ItemShopConfig), so a floor of exactly 50 let one wheel spin stand a player
-- 1 Volt short of the beat they are being pointed at, with the top-up already spent.
LobbyGuideConfig.MinVolts = 100

-- The wheel the first race pays (LevelRewardConfig[2]) and the one the beat after it opens. Its drop
-- is forced to a spray for that one open (LobbyGuideService.guaranteedSpray), so what the backpack
-- pays is a second colour rather than a rental they cannot see on a kart.
LobbyGuideConfig.WheelItem = "crate_basic"

-- HOW LONG THE KART GETS THE SCREEN once the spray goes on. This beat is the payoff -- it is the
-- first time the player changes something about their own kart -- and an arrow arriving on top of it
-- is onboarding talking over the thing it just built. Nothing is pointed at for this long; they are
-- looking at the kart, which is the point.
LobbyGuideConfig.SprayLookDelay = 5

-- THE SPRAY THE BEAT FALLS BACK ON. The wheel is meant to pay one, and usually does -- but its
-- guaranteed roll skips paints already owned and lands on ONE kart picked by weight, so a player can
-- reach the beat with nothing to wear on the kart the garage opens on. That used to leave the guide
-- standing on a beat nobody could answer, with every beat behind it gated on it.
--
-- A plain Common colour on purpose: it is the tier the starter set is priced at, so this owes nothing
-- and teaches the same thing a rare one would. Set it to nil to turn the fallback off -- the beat is
-- then PASSED when there is nothing to wear, never held.
LobbyGuideConfig.StarterSpray = "Cobalt"

-- HOW MANY OFFERS MAY BE IGNORED. A beat is deferred rather than spent when the player gives it up
-- (PLAY AGAIN), leaves mid-guide, or reaches the game loop the long way round -- most first-timers never
-- saw the shelf at all because every one of those used to mark the guide walked. Deferring with no
-- ceiling is the other failure: an arrow that comes back on the tenth join is nagging somebody who has
-- already answered by not answering. Three is that line.
--
-- IGNORED, not "joined". The run spans two races, so a session can end having done real work with half
-- the beats still ahead of it -- and a counter that spent one per join would cut off the players who
-- were answering, before the half that pays. LobbyGuideService.settle hands the offer back on the way
-- out whenever the session answered a beat, or never got to ask for one (it sat waiting on a gate).
LobbyGuideConfig.MaxSessions = 3

-- Once the purchase lands the wall is a dead end, so the guide points at the panel's close plate and
-- then closes it itself this many seconds later. A first-timer who does not recognise the X still
-- ends up back in the lobby where the next beat's arrow is.
LobbyGuideConfig.ShopCloseDelay = 4

-- HOLD THEM IN THE PURCHASE: off. It pinned the character and made the panel refuse every close while
-- the item was unbought, which is a first minute spent finding out what the game will not let you do.
-- The beat does not need it -- it is answered by ownership, so it simply waits, and the arrow is there
-- again whenever they come back to the lobby.
--
-- Left as a switch rather than deleted: it is one flag, and the machinery behind it (the close guard,
-- the speed capture, LockSeconds) is the same machinery a future guided purchase would want.
LobbyGuideConfig.LockUntilBought = false

-- ...and the ceiling on that, because a hold with no end is a brick. Three minutes is far past any
-- honest attempt at a 50-Volt purchase, so reaching it means something is wrong (a shelf that never
-- drew, a price they cannot meet) -- at which point being stuck is strictly worse than being free.
-- Released once per session: it does not re-arm on the next open.
LobbyGuideConfig.LockSeconds = 180

-- ONE THING AT A TIME: off, and this is the deliberate reversal. The beats used to refuse every menu
-- but their own, the training pad, matchmaking and 1v1s, on the reasoning that a screen the arrow is
-- not on is a screen with no way back. It is -- but a player who opens the garage and is told no has
-- learned something worse than the beat was teaching, and the way back is not actually missing: the
-- beat is answered by state (ownership, a match), so it waits as long as it has to, and the arrow is
-- redrawn the moment they are stood in the lobby with no panel up.
--
-- So the beats now WAIT rather than hold. Nothing is refused; the guide goes quiet in the garage, in
-- training, behind any open panel, and shows itself again on the way out. What survives is the one
-- thing that was never a refusal -- the queue beat still answers its own button (queueMode below).
--
-- Anything that reads this to decide whether to refuse (MatchmakingService, DuelService,
-- TrainingService, all through LobbyGuideService.holding) is therefore open, and the beat is satisfied
-- by whatever the player does instead.
LobbyGuideConfig.HoldLobby = false

-- WHAT THE QUEUE BEAT QUEUES -- the press of PLAY the guide answers itself, so this IS the second race
-- a new player gets. The same 2v2 they were just taught in: dropping them into a 1v1 instead made the
-- shape of the game change the moment the coaching stopped. It fills as fast either way, because the
-- onboarding queues are bot-filled (BotConfig).
LobbyGuideConfig.QueueMode = "2v2"

-- THE ROUND FINDS THEM. On, the queue beat never points at the PLAY button at all: once the merchant
-- beat is answered the server queues the player into QueueMode itself, after AutoQueueDelay of
-- standing in the lobby. The queue card / ready check is the cue that something is happening; a
-- first-timer's first two queues fill instantly (BotConfig onboarding), so the wait is seconds.
-- Off restores the arrow-at-PLAY beat unchanged.
-- OFF: the beat points at PLAY and the player presses it. Pressing the button IS the lesson -- it is
-- the one control every later session starts with, and a round that arrives on its own teaches
-- nothing about how to ask for the next one. On restores the server-side auto-queue unchanged.
LobbyGuideConfig.AutoQueue = false
LobbyGuideConfig.AutoQueueDelay = 3

-- ...and what PLAY AGAIN on the first race's win screen queues. A separate knob from the beat above
-- because the two are different presses, even while they name the same mode.
LobbyGuideConfig.PlayAgainMode = "2v2"

export type Step = {
	id: string,
	-- A WORLD beat: resolved with Workspace:FindFirstChild(landmark, true), and the beam ends on it.
	-- `part` names the descendant BasePart to aim at; where several carry that name the CLOSEST is
	-- taken, which is what makes one step cover eight queue stations.
	landmark: string?,
	part: string?,
	-- A UI beat instead, and the two are exclusive. "Press Play" has nothing in the world to point at,
	-- so there is no beam at all: the click icon is parked on the HUD node itself. `screen` is a UI
	-- registry name, `node` a descendant of it found by name (its `Main` hit target where it has one).
	ui: { screen: string, node: string }?,
	label: string,
	-- Held on the TutorialText line for the whole beat (no timer; the next beat or its end takes it
	-- down). The label above is a one-shot toast; this is the sentence that stays up while they walk.
	banner: string?,
	-- Set where the beat ends in a purchase: while the ability wall is open the guide parks its click
	-- icon on this item's buy button, because a beam that stops at the shelf has nothing to say once
	-- the player is looking at a wall of twenty cards.
	shopItem: string?,
	-- The one menu this beat is about. With HoldLobby off it no longer buys an exemption from anything
	-- (nothing is refused), but it still names the panel the beat lives in: the shelf the click icon
	-- points inside, and the button the step below answers itself.
	allowMenu: string?,
	-- ...unless the beat answers that menu itself. Set here, `allowMenu` is INTERCEPTED rather than
	-- allowed: the open is refused and this mode is queued instead, so the panel never appears.
	queueMode: string?,
	-- WHAT THE BEAT NEEDS BEFORE IT CAN BE ASKED FOR, named for LobbyGuideService.ready. A beat with a
	-- gate is not skipped when the gate is shut -- the guide goes QUIET and waits, because the thing it
	-- is waiting for arrives in a race ("you now hold a wheel", "you now own a spray"). Without it the
	-- wheel beat would point a level-1 player at an empty backpack the moment they left their first
	-- match.
	needs: string?,
	-- The inventory item the beat is about, the way `shopItem` is the shelf item: while the backpack is
	-- open the icon walks from the hotbar onto this item's tile rather than sitting on a button behind
	-- the panel.
	item: string?,
	-- ...and the same for the garage's SPRAYS strip, which is two panels deep: the icon walks from the
	-- hotbar button onto the SPRAYS door and then onto the spray itself, and stops there -- the kart
	-- gets the screen after that. A boolean rather than a strip name because there is one such beat and
	-- inventing a strip vocabulary for it would be a config nobody asked for.
	sprays: boolean?,
	-- The way OUT of the garage, once the spray is on and the kart has had its look: the icon goes on
	-- the garage's own X. Same reason `sprays` is a boolean and not a node path -- there is one such
	-- beat, and the button is found where the garage actually is.
	garageExit: boolean?,
	-- Owed BEFORE the first race rather than after it: TutorialService holds the launch until every one
	-- of these is answered, and everything else carries an implicit gate on the race having happened.
	beforeRace: boolean?,
}

-- THE KART COMES FIRST. A first-timer owns a kart and a starter spray before they have driven
-- anything, so the opening beat is the one that makes the thing on the grid theirs -- then what it can
-- SHOOT, and only then the race. The race used to be beat zero and everything here its tail, which
-- taught the player to drive a car they had no stake in.
LobbyGuideConfig.Steps = {
	-- LobbyGuideService.ensureSprayToWear hands one over: pre-race there is no wheel to have paid it.
	{
		id = "spray",
		ui = { screen = "BottomHotbar", node = "Garage" },
		label = "Put a colour on your kart",
		banner = "This one is yours. Give it a colour!",
		sprays = true,
		allowMenu = "Garage",
		beforeRace = true,
	},
	-- THE WAY OUT. Gated on the kart having had the screen to itself for SprayLookDelay, so the arrow
	-- arrives after the payoff rather than over it. Answered by the garage being shut, however they
	-- shut it.
	{
		id = "leave",
		garageExit = true,
		label = "Close the garage",
		banner = "Looking good. Head back out when you are done.",
		allowMenu = "Garage",
		needs = "look",
		beforeRace = true,
	},
	-- Armin's stand. GroupRing is the floor ring that opens the shelf, so the beam lands on the spot
	-- they have to physically stand in rather than on the mesh behind it. The last beat before the
	-- race, so the ability they just bought is one they get to fire in it.
	{
		id = "merchant",
		landmark = "AbilityShop",
		part = "GroupRing",
		label = "Buy Mini Mode",
		banner = "Abilities win races. Go pick one up!",
		shopItem = LobbyGuideConfig.ShopItem,
		allowMenu = "StockShop",
		beforeRace = true,
	},
	-- ...and the first race happens HERE, launched by TutorialService once the three above are answered.
	-- THE RACE PAYS A WHEEL. It points at the BACKPACK button; the controller walks the icon onto the
	-- wheel's own tile and then its Open button once the panel is up.
	{
		id = "wheel",
		ui = { screen = "BottomHotbar", node = "Backpack" },
		label = "Open your wheel",
		banner = "You won a wheel! Open it up.",
		item = LobbyGuideConfig.WheelItem,
		allowMenu = "Backpack",
		needs = "wheel",
	},
	-- THE PLAY BUTTON, not a queue pad. The pads are a ~100-stud walk across the lobby to one of eight
	-- stations, and the button beside them does the same thing from where the player is already
	-- standing -- so the last thing onboarding teaches is the one control every later session starts
	-- with. The press queues QueueMode outright; the picker it normally opens never appears. Answered
	-- by holding a matchmaking ticket (LobbyGuideService.satisfied), which a pad also produces: a
	-- player who wanders onto one instead has still done the thing.
	{
		id = "queue",
		ui = { screen = "LobbyHUD", node = "Play" },
		label = "Press Play to race",
		banner = "Now go race it for real.",
		allowMenu = "PlayMenu",
		queueMode = LobbyGuideConfig.QueueMode,
	},
} :: { Step }

LobbyGuideConfig.Beam = {
	Width = 2.2,
	-- STUDS per second, not Beam.TextureSpeed (which is tiles/s, and the tile is sized to the distance).
	-- The controller converts. Positive flows player -> objective; negative sends the arrows backwards
	-- at the player, which reads as "come here" and is exactly wrong.
	Speed = 18,
	Color = Color3.fromRGB(255, 214, 82),
	Transparency = 0.15,
	-- Studs above the player's root the beam leaves from. 0 IS the torso -- HumanoidRootPart already
	-- sits at chest height, so anything much above it leaves from the player's head.
	--
	-- Height/TargetHeight are the ONLY lift knobs: Beam.CurveSize is deliberately left at 0, because
	-- its control points run along each attachment's LOOK vector rather than up. GroupRing's look
	-- vector is horizontal, so a curve there bows the whole ribbon sideways instead of arcing it.
	Height = 0,
	TargetHeight = 2,
}

function LobbyGuideConfig.stepById(id: string): Step?
	for _, step in LobbyGuideConfig.Steps do
		if step.id == id then
			return step
		end
	end
	return nil
end

return LobbyGuideConfig
