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

-- ...except these. The guided shelf has to open or the beat it is running cannot be answered.
LobbyGuideConfig.AllowedMenus = { StockShop = true }

-- What the refusal says. Kept here because it is the one sentence the player reads twice.
LobbyGuideConfig.HoldTitle = "Finish the tutorial first"
LobbyGuideConfig.HoldBody = "Follow the arrow"

export type Step = {
	id: string,
	-- Resolved with Workspace:FindFirstChild(landmark, true). `part` names the descendant BasePart to
	-- aim at; where several carry that name the CLOSEST is taken, which is what makes one queue step
	-- cover eight stations.
	landmark: string,
	part: string?,
	label: string,
	-- Set where the beat ends in a purchase: while the ability wall is open the guide parks its click
	-- icon on this item's buy button, because a beam that stops at the shelf has nothing to say once
	-- the player is looking at a wall of twenty cards.
	shopItem: string?,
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
	},
	-- A Teleporter volume is the artist saying "a player stands here" (see Scripts/QueueLayout), so
	-- the pads are aimed at through those rather than through the station's art.
	{ id = "queue", landmark = "QUEUE 1", part = "Teleporter", label = "Race here" },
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
