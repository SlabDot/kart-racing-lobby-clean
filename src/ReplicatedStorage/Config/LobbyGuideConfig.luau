--!strict
--@title: LobbyGuideConfig
--[[@description:
	The two beats a player is walked through after their first race, and the look of the arrow beam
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
-- take. Must stay >= the MiniMode Volts price in PriceConfig.
LobbyGuideConfig.MinVolts = 50

-- Once the purchase lands the wall is a dead end, so the guide points at the panel's close plate and
-- then closes it itself this many seconds later. A first-timer who does not recognise the X still
-- ends up back in the lobby where the next beat's arrow is.
LobbyGuideConfig.ShopCloseDelay = 4

-- HOLD THEM IN THE PURCHASE. While the guided shelf is open and the item is still unbought, the panel
-- refuses to close and the player cannot walk off: the whole beat is one purchase, and a first-timer
-- who wanders out of it is left in a lobby with an arrow pointing back at a wall they have already
-- decided is not for them.
--
-- Every way out is covered by MenuManager's close guard rather than by hiding the X -- the close key
-- and the gamepad's B go through the same door, and on a pad that door is the only one there is.
LobbyGuideConfig.LockUntilBought = true

-- ...and the ceiling on that, because a hold with no end is a brick. Three minutes is far past any
-- honest attempt at a 50-Volt purchase, so reaching it means something is wrong (a shelf that never
-- drew, a price they cannot meet) -- at which point being stuck is strictly worse than being free.
-- Released once per session: it does not re-arm on the next open.
LobbyGuideConfig.LockSeconds = 180

-- ONE THING AT A TIME, until the beats are walked. A player who is being pointed at a shelf can open
-- the garage, the backpack, the settings, or wander into the training area -- and every one of those
-- is a screen the arrow is not on, with no way back to the beat except the arrow they just left.
--
-- The lock is SESSION-LIVE, never a profile flag: it lasts exactly as long as the guide is running on
-- this server, so nothing can outlive the run that raised it.
LobbyGuideConfig.HoldLobby = true

-- WHAT PRESSING PLAY QUEUES. A first-timer answering the last beat is put straight into this mode
-- instead of being handed the mode picker: nine tiles is a decision, and the beat is teaching a
-- control. 1v1 because it is the smallest match in the game and so the one that fills fastest -- the
-- worst possible answer to "press Play" is a search that never finds anybody.
LobbyGuideConfig.QueueMode = "1v1"

-- ...and what PLAY AGAIN queues, which is NOT the same answer. That press is somebody who has just
-- raced a 2v2 with a partner and asked for another one, so it gives them the mode they actually
-- played; the beat above is teaching a control to somebody who has not asked for anything yet, and
-- wants the fastest fill in the game instead.
LobbyGuideConfig.PlayAgainMode = "2v2"

-- ...except the ONE menu the live beat is asking for, named per step below: the guided shelf has to
-- open or the merchant beat cannot be answered, and the picker has to open or the play beat cannot.
-- Per step rather than one global list, so a beat only unlocks the screen it is pointing at.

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
	-- Set where the beat ends in a purchase: while the ability wall is open the guide parks its click
	-- icon on this item's buy button, because a beam that stops at the shelf has nothing to say once
	-- the player is looking at a wall of twenty cards.
	shopItem: string?,
	-- The one menu this beat is about, while the lobby is held shut: opening it is allowed, everything
	-- else refused.
	allowMenu: string?,
	-- ...unless the beat answers that menu itself. Set here, `allowMenu` is INTERCEPTED rather than
	-- allowed: the open is refused and this mode is queued instead, so the panel never appears.
	queueMode: string?,
}

LobbyGuideConfig.Steps = {
	-- Armin's stand. GroupRing is the floor ring that opens the shelf, so the beam lands on the spot
	-- they have to physically stand in rather than on the mesh behind it.
	{
		id = "merchant",
		landmark = "AbilityShop",
		part = "GroupRing",
		label = "Buy Mini Mode",
		shopItem = LobbyGuideConfig.ShopItem,
		allowMenu = "StockShop",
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
