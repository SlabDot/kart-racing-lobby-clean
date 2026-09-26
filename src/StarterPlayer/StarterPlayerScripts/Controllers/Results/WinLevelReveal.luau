--!nonstrict
--@title: WinLevelReveal
--[[@description:
	The XP half of the win screen: the level bar sweeping across the race (WinPanel.Holder.Top) and the
	card that lands when it crosses a level (WinPanel.LevelUp). Split out of WinStatsController, which
	owns the result card and was over the 1000-line cap with both.

	The host decides WHEN (`play(entry, at, live)`) and whether the reveal is still wanted (`live`);
	everything between those two is this module's.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Log = require(ReplicatedStorage.Scripts.Log)
local Progression = require(ReplicatedStorage.Config.Progression)
local LevelRewardConfig = require(ReplicatedStorage.Config.LevelRewardConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Haptics = require(SharedUI:WaitForChild("Haptics"))
local RarityPaint = require(SharedUI:WaitForChild("RarityPaint"))
local AbilityCard = require(SharedUI:WaitForChild("AbilityCard"))
local CountUp = require(SharedUI:WaitForChild("CountUp"))
local PlayerData = require(Controllers:WaitForChild("DataController"):WaitForChild("PlayerData"))

local WinLevelReveal = {}

-- Asked every frame of the roll and before every delayed beat: false retires the reveal where it
-- stands rather than animating a screen that has already gone.
export type Live = () -> boolean

local FADE = 0.2 -- matches the result card's fade; the bar arrives with it

-- Authored widgets draw every string twice, a label and a shadow twin behind it, and both halves must
-- carry the same characters or the shadow shows through as whatever the designer typed.
local function setPair(holder: Instance?, text: string)
	if not holder then
		return
	end
	for _, c in holder:GetChildren() do
		if c:IsA("TextLabel") then
			c.Text = text
		end
	end
end

-- ── the level bar ───────────────────────────────────────────────────────────
-- Authored as Holder.Top: a track with the level you started the race on at its left end and the one
-- you are climbing to at its right, the XP line under it, and a slot advertising what that next level
-- pays (Config/LevelRewardConfig). Both ends of the race ride the result entry -- Match.payout stamps
-- levelBefore/xpBefore and levelAfter/xpAfter -- so the bar animates ACROSS the race instead of
-- seating on the value the profile is already holding by the time this screen opens.
local top: GuiObject? = nil
local fillers: { GuiObject } = {}
local levelBadges: { GuiObject } = {} -- left to right: the level you were on, then the next one
local levelBar: GuiObject? = nil
local xpLine: Instance? = nil
local rewardHolder: GuiObject? = nil
local rewardSlot: GuiObject? = nil
local rewardTitle: TextLabel? = nil

local UNLOCK_AT = 0.62 -- after the celebration has peaked, before the card names the prize
local CHAIN_GAP = 0.5 -- a teaser after a level card waits out the level card's exit
local SLOT_LEAD = 0.26 -- after the card lands, before the prize drops into it
-- Between two prizes LANDING. It used to be the gap after a burst, with a per-tier wait on top of it;
-- with the empty socket gone it is the whole space a prize gets to be read in, so it carries that wait.
local DEAL_GAP = 1.1
local UNLOCK_HOLD = 2.4 -- the last prize alone on screen before the card leaves (WheelReveal.HOLD)

-- How many shockwaves the burst throws, from WheelReveal's per-tier table: a Legendary throws four
-- walls of light where a Common throws one.
local RINGS = { Common = 1, Rare = 2, Epic = 2, Legendary = 3, Mythic = 4 }

-- The WEIGHT tier, which is `suspense` where a tile has one and its colour tier otherwise. A prize
-- with no colour of its own would otherwise burst at the default weight -- and the one prize in the
-- game with no colour is the top of the ladder.
local function tierOf(tile: LevelRewardConfig.Tile): string?
	return tile.suspense or tile.rarity
end

-- The card and its prizes ARRIVE OVERSIZED and spring down, the way the win word and the starting
-- horn do (WinStatsController's RESULT_SLAM, CountdownController's GO). Growing in from 0.85 the way
-- UIAnim.popIn does is a pop; landing from above the resting size is a slam, and a prize is a slam.
-- THE CARD IS HELD AT WELL OVER ITS AUTHORED SIZE for the whole level-up. It is drawn at 0.36 x 0.16
-- of the screen, which is right for a corner card and far too small to BE the moment -- at this hold
-- it spans about 0.82 x 0.36, across the middle of the screen. The authored size still rules the
-- layout; only the moment inflates it, and hideLevelUp parks the scale back on 1.
local CARD_HOLD = 2.3
-- The overshoot ON TOP of that hold, not an absolute size: it arrives 35% past where it settles.
local CARD_SLAM = 1.35
local CARD_ROCK = 7 -- degrees the card is tilted at when it lands, rocked out over CARD_ROCK_TIME
local CARD_ROCK_TIME = 0.5
-- The card fades UP over its own landing rather than being there the frame it starts moving. Kept
-- under the rock so the slam is still watched through it: at 0.1 the card simply appeared.
local CARD_FADE_IN = 0.28
local PRIZE_SLAM = 2.1
local PRIZE_ROCK = 11
local PRIZE_ROCK_TIME = 0.38
local SHINE_SLAM = 1.35
-- The starburst: copies of the authored Shine streak fanned around the card and thrown outward. Its
-- art is the design's own, so the burst can never look like it came from a different game.
local RAYS = 9
local RAY_GROW = 2.4
local RAY_TIME = 0.55
-- The shockwave: the prize slot's own halo, thrown out as a ring on every landing.
local WAVE_GROW = 3.4
local WAVE_TIME = 0.45
-- How white the screen goes behind the card. The card's own arrival is the big one; each prize after
-- it is a smaller pulse, and the last of a hand gets more than the ones before it. Kept well under
-- half: the flash is meant to be felt behind the card, and at 0.62 it read as being flashbanged.
local FLASH_CARD = 0.34
local FLASH_PRIZE = 0.14
local FLASH_LAST = 0.22
-- ...and it RISES to that peak rather than being planted on it, then falls slowly. One frame from
-- clear to white is the whole reason a soft flash still read as a hit; a fast fall makes the same
-- light strobe on the way out. Both halves are now slow enough to read as the screen breathing.
local FLASH_RISE = 0.18
local FLASH_FALL = { 1, 1.8 } -- critically damped and slow: a bounce here is a second flash

-- How long the card is up for these prizes: the lead in, the gap between each landing, and the last
-- prize's own hold. Read by the reveal AND by revealTime, so the rematch buttons cannot fly in over
-- the third thing a level handed you.
local function levelUpHold(tiles: { LevelRewardConfig.Tile }): number
	return SLOT_LEAD + math.max(#tiles - 1, 0) * DEAL_GAP + UNLOCK_HOLD
end

-- The level-up card: StarterGui.WinPanel.LevelUp{ Card{ Main{ Title, Rule, Reward }, Shine } }. Same
-- shape and the same beats as the garage's unlock card (GarageUnlock.showCard), so a level and a kart
-- unlock read as one voice: the headline slides down under a gleam, the rule grows out of nothing, and
-- the reward slot pops in wearing its own tier under a sweeping shine.
--
-- It plays only for a level that PAYS. A card whose centrepiece slot is empty reads as a bug, and a
-- rewardless level is already told by the bar rolling over under it.
local levelUp: GuiObject? = nil
local upCard: GuiObject? = nil
local upTitle: TextLabel? = nil
local upSlot: GuiObject? = nil
local upName: TextLabel? = nil
local upIcon: ImageLabel? = nil
local upGlow: GuiObject? = nil
local upRule: GuiObject? = nil
local upRuleRest: UDim2? = nil -- the authored width the rule grows back out to
local upShine: UIGradient? = nil -- the sweep behind the card; offset, not colour
local upStops: { () -> () } = {}
local slotScroll: (() -> ())? = nil -- the dealt prize's tier ramp; one prize owns it at a time
local dealSeq = 0 -- bumped per prize: an in-flight count-up belonging to the last one must not
-- keep writing the label after the next prize has taken the slot
local upFlash: Frame? = nil
local thrown: { GuiObject } = {} -- live copies the burst threw; swept when the card leaves

local function stopUpMotion()
	for _, stop in upStops do
		stop()
	end
	table.clear(upStops)
	if slotScroll then
		slotScroll()
		slotScroll = nil
	end
	dealSeq += 1 -- retires any count-up still writing the label
end

local function resolveCard(screen: Instance)
	local root = screen:FindFirstChild("LevelUp") :: GuiObject?
	levelUp = root
	local holder = root and root:FindFirstChild("Card")
	local main = holder and holder:FindFirstChild("Main")
	if not (root and holder and holder:IsA("GuiObject") and main) then
		levelUp = nil
		return
	end
	upCard = holder :: GuiObject
	upTitle = main:FindFirstChild("Title") :: TextLabel?
	upRule = main:FindFirstChild("Rule") :: GuiObject?
	upRuleRest = if upRule then upRule.Size else nil
	upSlot = main:FindFirstChild("Reward") :: GuiObject?
	upName = (upSlot and upSlot:FindFirstChild("Name")) :: TextLabel?
	upIcon = (upSlot and upSlot:FindFirstChild("AbilityIcon", true)) :: ImageLabel?
	upGlow = (upSlot and upSlot:FindFirstChild("Glow")) :: GuiObject?
	local shine = holder:FindFirstChild("Shine")
	upShine = (shine and shine:FindFirstChildOfClass("UIGradient")) :: UIGradient?
	-- BUILT, not authored: WinPanel.LevelUp ships no flash frame of its own, and the garage's unlock
	-- card has always had one (GarageUnlock.screenFlash) -- this is the same beat, and one white Frame is
	-- cheaper than asking the design for it. Under the card, over everything else on the screen.
	local white = (root :: GuiObject):FindFirstChild("LevelFlash") :: Frame?
		or Instance.new("Frame") -- reused if bind ever runs twice; two would double the hit
	white.Name = "LevelFlash"
	white.BackgroundColor3 = Color3.new(1, 1, 1)
	white.BackgroundTransparency = 1
	white.BorderSizePixel = 0
	white.Size = UDim2.fromScale(1, 1)
	white.ZIndex = (holder :: GuiObject).ZIndex - 1
	white.Parent = root
	upFlash = white

	-- Pins every transparency in the tree at its authored value BEFORE anything hides it: captured
	-- later, from a card parked invisible, the base would read 1 and it could never fade back in.
	UIAnim.fadeTree(holder :: GuiObject, 1, 0)
	holder.Visible = false
	root.Visible = false
end

-- EVERY kick aimed at the card goes through here. `UIAnim.punch` springs a node back to 1 -- its
-- AUTHORED size -- and the card is deliberately not at its authored size while a level-up is up, so a
-- bare punch on it silently cancels the hold. That is what made the card flash big for a quarter of a
-- second and then snap back to a corner card as the first prize landed.
local function cardPunch(mult: number)
	local c = upCard
	if not c then
		return
	end
	UIAnim.punch(c, CARD_HOLD * mult)
	UIAnim.scaleTo(c, CARD_HOLD) -- re-target the same spring at the hold, not at 1
end

-- An impact ROCKS ITSELF STILL: it starts at full tilt and oscillates down to nothing. Driven rather
-- than sprung, because a spring travels to a target and dies there -- it can overshoot once, but it
-- cannot ring. This is the difference between a card that arrives and a card that lands.
local function rock(node: GuiObject?, degrees: number, seconds: number, live: Live)
	if not node or UIAnim.isReduced() then
		return
	end
	local base = node.Rotation
	task.spawn(function()
		local t0 = os.clock()
		while true do
			RunService.RenderStepped:Wait()
			if not live() or not node.Parent then
				node.Rotation = base
				return
			end
			local a = (os.clock() - t0) / seconds
			if a >= 1 then
				break
			end
			-- cos, not sin: the node is at FULL tilt on the first frame, which is the frame it lands on.
			-- The (1 - a) envelope is what makes it a ring rather than a wobble that stops dead.
			node.Rotation = base + math.cos(a * math.pi * 5) * degrees * (1 - a)
		end
		node.Rotation = base
	end)
end

-- Throw one copy of `art` outward: it starts small and opaque, springs out to `grow` and fades as it
-- goes, then deletes itself. The copy is of the card's OWN art, so a burst is always in the design's
-- language and a re-skin carries it for free.
--
-- It is parented to the ORIGINAL'S OWN PARENT, never to a holder of our own. A scale Size means a
-- fraction of the parent, so re-homing the copy silently rescales it -- the Shine is 2.8x the CARD's
-- height, and the same number under a full-screen holder is a streak nearly three screens tall.
local function throw(art: GuiObject?, grow: number, spin: number, seconds: number)
	if not art or not art.Parent then
		return
	end
	local copy = art:Clone()
	copy.Name = "Thrown"
	copy.AnchorPoint = Vector2.new(0.5, 0.5)
	copy.Position = UDim2.fromScale(0.5, 0.5)
	copy.Rotation = art.Rotation + spin
	copy.Visible = true
	local rest = art.Size
	copy.Size = UDim2.fromScale(rest.X.Scale * 0.35, rest.Y.Scale * 0.35)
	if copy:IsA("ImageLabel") then
		copy.ImageTransparency = 0.15
	end
	copy.Parent = art.Parent
	table.insert(thrown, copy)
	UIAnim.springTo(copy, { Size = UDim2.fromScale(rest.X.Scale * grow, rest.Y.Scale * grow) }, { 0.9, 6 })
	if copy:IsA("ImageLabel") then
		UIAnim.springTo(copy, { ImageTransparency = 1 }, { 0.9, 6 })
	end
	task.delay(seconds, function()
		local at = table.find(thrown, copy)
		if at then
			table.remove(thrown, at)
		end
		copy:Destroy()
	end)
end

-- Nothing thrown may outlive the card: the copies are real instances parented into authored frames,
-- and a screen torn down mid-burst would leave them sitting there for the next race to open onto.
local function sweepThrown()
	for _, copy in thrown do
		copy:Destroy()
	end
	table.clear(thrown)
end

-- The full starburst, once, behind the card as it lands.
local function burstRays()
	local art = upCard and upCard:FindFirstChild("Shine")
	if not (art and art:IsA("GuiObject")) then
		return
	end
	for i = 1, RAYS do
		throw(art, RAY_GROW, (i - 1) * (360 / RAYS), RAY_TIME)
	end
end

-- A hit of white that falls away. Sprung rather than tweened so it obeys the reduced-motion setting
-- like everything else here: a player who asked for less motion should not be flashed at.
local function popFlash(alpha: number)
	local white = upFlash
	if not white or alpha <= 0 then
		return
	end
	UIAnim.reseat(white, "BackgroundTransparency") -- or the next flash starts from the last one's fade
	white.BackgroundTransparency = 1
	UIAnim.springTo(white, { BackgroundTransparency = 1 - alpha }, { 1, 9 })
	task.delay(FLASH_RISE, function()
		if white.Parent then
			UIAnim.springTo(white, { BackgroundTransparency = 1 }, FLASH_FALL)
		end
	end)
end

local function hideLevelUp()
	stopUpMotion()
	local root, c = levelUp, upCard
	if not (root and c and root.Visible) then
		return
	end
	local white = upFlash
	if white then
		UIAnim.reseat(white, "BackgroundTransparency")
		white.BackgroundTransparency = 1
	end
	sweepThrown()
	UIAnim.fadeTree(c, 1, EXIT_FADE, function()
		if root.Parent then
			root.Visible = false
			c.Visible = false
			-- Parked only once it is DOWN: every label on this card is TextScaled, so a UIScale left at the
			-- hold is permanent, and shrinking it while it is still visible reads as the prize retreating.
			UIAnim.punch(c, 1)
		end
	end)
end

-- ONE PRIZE AT A TIME, in the one authored slot. A level can pay two things (a wheel AND a spray at
-- 4, a wheel AND Volts at 40) and the card has a single centrepiece, so they are DEALT: each lands,
-- is held long enough to read, and the next drops onto it. Cloning extra slots was the alternative
-- and it needs a layout the design does not have -- and dealing reads better anyway, because two
-- prizes appearing at once is one prize nobody looks at.
-- A quantity is EARNED, so it is counted rather than printed: 1000 Volts appearing as a finished
-- number is a number, and the same 1000 climbing with a tick under it is a payout. CountUp is the
-- house roller for exactly this -- the wallet pill and the Volts row on this screen already use it,
-- so the level ladder sounds like every other thing the game has ever paid.
--
-- The whole label rolls, not a bare figure: the authored slot has ONE line under it, and "x750" with
-- the name gone reads as a glitch halfway through.
local function countPrize(label: TextLabel, tile: LevelRewardConfig.Tile, mine: number, live: Live)
	CountUp.run(label, 0, tile.amount, {
		format = function(n)
			return `{tile.label} x{n}`
		end,
		alive = function()
			return live() and dealSeq == mine
		end,
	})
end

-- THE SOCKET, ARMED: wearing the prize's own tier with the last one's art cleared out, a frame before
-- the prize lands in it. There is no empty beat any more -- the socket used to sit there pulsing under
-- a drumroll for as long as the tier was "worth waiting for", and a centrepiece with nothing in it
-- reads as art that failed to load rather than as suspense.
--
-- The colour is armed HERE rather than on the landing, or the card arrives in one tier and corrects
-- itself. Stopped first: a scroll still running owns these gradients every frame and would paint the
-- old ramp straight back over the new one.
local function armSocket(tile: LevelRewardConfig.Tile)
	local slot = upSlot
	if not slot then
		return
	end
	if slotScroll then
		slotScroll()
	end
	slotScroll = UIAnim.scroll(AbilityCard.paint(slot, tile.rarity))
	if upIcon then
		(upIcon :: ImageLabel).Visible = false
	end
	if upName then
		(upName :: TextLabel).Text = ""
	end
	slot.Visible = true
end

local function dealPrize(tile: LevelRewardConfig.Tile, index: number, count: number, live: Live)
	local slot = upSlot
	if not slot or not live() then
		return
	end
	Log.printf("[LevelUp] prize %d/%d: %s x%d (%s)", index, count, tile.label, tile.amount,
		tostring(tile.rarity))
	dealSeq += 1
	local mine = dealSeq
	if upIcon then
		local icon = upIcon :: ImageLabel
		icon.Image = tile.image
		icon.Visible = true
	end
	-- THE BURST. The prize lands oversized and springs down, the screen takes a pulse of white, the rim
	-- bursts, the halo swells and the card itself recoils -- the card reacting is what makes the prize
	-- read as dropped INTO it rather than drawn on top of it.
	local last = index == count
	UIAnim.punch(slot, PRIZE_SLAM)
	rock(slot, if index % 2 == 0 then -PRIZE_ROCK else PRIZE_ROCK, PRIZE_ROCK_TIME, live)
	UIAnim.flash(slot)
	-- The FIRST prize adds no flash of its own: the card's is still falling when it lands a quarter of a
	-- second later, and two pulses that close is a strobe rather than two beats. A single-prize card --
	-- every ability unlock, most levels -- therefore flashes exactly once.
	if index > 1 then
		popFlash(if last then FLASH_LAST else FLASH_PRIZE)
	end
	-- One ring per tier step, each wider than the last, so a Legendary throws three walls of light and
	-- a Common throws one.
	local tier = tierOf(tile)
	local rings = (tier and RINGS[tier]) or 1
	for r = 1, rings do
		throw(upGlow, WAVE_GROW * (1 + (r - 1) * 0.22), 0, WAVE_TIME)
	end
	cardPunch(1.06) -- the card recoils as the prize hits it, WITHOUT dropping the hold
	if upGlow then
		UIAnim.punch(upGlow :: GuiObject, 1.45)
	end
	if upName then
		UIAnim.slideIn(upName :: TextLabel, Vector2.new(0, 14), { skipFade = true })
	end
	Haptics.impulse(if last then 0.6 else 0.35)

	-- A single item has nothing to count -- "x1" climbing from zero is one frame of "x0" and a lie about
	-- effort -- so it lands on its cue instead. Anything with a quantity rolls, and CountUp brings its
	-- own rising ticks and its own coin on landing, which is why no cue is played over it here.
	if upName and tile.amount > 1 then
		countPrize(upName :: TextLabel, tile, mine, live)
	else
		if upName then
			(upName :: TextLabel).Text = tile.label
		end
		-- Each prize is pitched above the last: a hand of two should sound like it is building to
		-- something rather than like the same reward twice.
		UiSound.play(UiSound.REWARD, if last then 0.55 else 0.42, 1 + (index - 1) * 0.12)
	end
end

-- THE CARD ITSELF, headline and prizes handed in. A level-up is one caller of it (below); the
-- tutorial's "here is what the shop sells now" tease is the other, and both have to read as the same
-- object -- it is the only card this screen has.
local function showCard(title: string, tiles: { LevelRewardConfig.Tile }, live: Live)
	local root, c = levelUp, upCard
	if not (root and c and tiles[1]) then
		warn(string.format("[LevelUp] card %q not shown: LevelUp=%s Card=%s prizes=%d",
			title, tostring(root ~= nil), tostring(c ~= nil), #tiles))
		return
	end
	Log.printf("[LevelUp] card %q up with %d prize(s)", title, #tiles)
	stopUpMotion()
	if upTitle then
		upTitle.Text = title
	end
	-- The headline wears the tier of the prize the level is REMEMBERED for, which is the first one the
	-- ladder lists. The slot repaints per prize as they are dealt.
	local titleRamp = upTitle and upTitle:FindFirstChildOfClass("UIGradient")
	if titleRamp then
		RarityPaint.ramp(titleRamp, tiles[1].rarity, { scroll = false, keepAngle = true })
		table.insert(upStops, UIAnim.scroll({ titleRamp }))
	end
	-- The streak is the PRIZE'S colour, not the gold it is authored in: a blue item under a yellow
	-- burst reads as two different cards. Painted before the rays are thrown, so the copies carry it.
	--
	-- The Shine SWEEPS rather than scrolling colour -- that is what the layer is for, and a colour
	-- scroll on the same gradient would fight it every frame. `ramp` writes Colour alone, so the sweep
	-- (which drives Transparency) is untouched by it.
	if upShine then
		RarityPaint.ramp(upShine, tiles[1].rarity, { scroll = false, keepAngle = true })
		table.insert(upStops, UIAnim.shine({ upShine }, { amount = 0.55, period = 1.6 }))
	end
	-- The halo turns for as long as the card is up. Started ONCE here rather than per prize: two swirls
	-- on one gradient wind it at the sum of their speeds and neither can put it back.
	local halo = upGlow and upGlow:FindFirstChildOfClass("UIGradient")
	if halo then
		table.insert(upStops, UIAnim.swirl({ halo }, { arc = 360, period = 3.4 }))
	end

	local rest = upRuleRest
	if upRule and rest then
		upRule.Size = UDim2.new(UDim.new(0, 0), rest.Y)
	end
	root.Visible = true
	c.Visible = true
	-- Motion first, fade second: a slide started after the fade cancels it and leaves the card parked
	-- invisible at the end of its travel.
	-- punch sets the scale NOW and springs it to 1; scaleTo immediately re-targets that same spring at
	-- the hold. So the card starts oversized and settles at CARD_HOLD rather than at its authored size.
	cardPunch(CARD_SLAM)
	rock(c, CARD_ROCK, CARD_ROCK_TIME, live)
	UIAnim.fadeTree(c, 0, CARD_FADE_IN)
	popFlash(FLASH_CARD)
	burstRays()
	local shine = c:FindFirstChild("Shine")
	if shine and shine:IsA("GuiObject") then
		UIAnim.punch(shine, SHINE_SLAM) -- the streak blows out with the card and settles behind it
	end
	if upTitle then
		UIAnim.slideIn(upTitle, Vector2.new(0, -22), { skipFade = true, scale = 1.45 })
		table.insert(upStops, (UIAnim.gleam(upTitle, { delay = 0.3, gap = 1.5 })))
	end
	-- Grows back out to the width the design drew, so retuning the rule in Studio retunes the animation.
	if upRule and rest then
		UIAnim.springTo(upRule, { Size = rest }, { 0.7, 3.2 })
	end
	-- THE REVEAL, one prize at a time: each lands in the socket a beat after the headline, and the next
	-- drops onto it once the last has been read. Everything arriving at once is one busy frame nobody
	-- reads; an empty socket waiting for it is a card that looks broken.
	if upSlot then
		(upSlot :: GuiObject).Visible = false
		for i, tile in tiles do
			task.delay(SLOT_LEAD + (i - 1) * DEAL_GAP, function()
				if live() and c.Parent then
					armSocket(tile)
					dealPrize(tile, i, #tiles, live)
				end
			end)
		end
	end
	UiSound.play(UiSound.OPEN, 0.4, 1.2)
	task.delay(levelUpHold(tiles), function()
		if live() then
			hideLevelUp()
		end
	end)
end

local function showLevelUp(level: number, live: Live)
	showCard(`LEVEL {level} REACHED`, LevelRewardConfig.tilesFor(level), live)
end

local function resolveBar(holder: Instance)
	top = holder:FindFirstChild("Top") :: GuiObject?
	local bar = top and top:FindFirstChild("LevelBar")
	if not bar then
		return
	end
	levelBar = bar :: GuiObject
	-- The glow tracks the fill exactly; they are two frames only because the halo needs its own shadow.
	for _, name in { "Filler", "FillerGlowHolder" } do
		local node = bar:FindFirstChild(name)
		if node and node:IsA("GuiObject") then
			table.insert(fillers, node)
		end
	end
	-- BOTH badges are authored as "Level", so they are told apart by where they sit rather than by name.
	for _, child in bar:GetChildren() do
		if child:IsA("GuiObject") and child.Name == "Level" then
			table.insert(levelBadges, child)
		end
	end
	table.sort(levelBadges, function(a, b)
		return a.Position.X.Scale < b.Position.X.Scale
	end)
	xpLine = (top :: GuiObject):FindFirstChild("XP")
	rewardHolder = (top :: GuiObject):FindFirstChild("Rewards") :: GuiObject?
	rewardSlot = (rewardHolder and rewardHolder:FindFirstChild("Slot")) :: GuiObject?
	rewardTitle = (rewardHolder and rewardHolder:FindFirstChild("Title")) :: TextLabel?
end

-- ── the roll ─────────────────────────────────────────────────────────────
-- XP is measured on ONE axis here -- total earned since level 1 -- so a race that crosses two levels
-- is still one number moving, and the bar refilling is a consequence of that number rather than a
-- sequence of hops someone had to choreograph.
local function absXp(level: number, xp: number): number
	local total = xp
	for l = 1, math.floor(level) - 1 do
		total += Progression.xpToNext(l)
	end
	return total
end

-- The (level, progress into it, cost of it) that an absolute XP total lands on.
local function levelAtXp(abs: number): (number, number, number)
	local level, need = 1, Progression.xpToNext(1)
	while abs >= need do
		abs -= need
		level += 1
		need = Progression.xpToNext(level)
	end
	return level, abs, need
end

local shownLevel = 0

local function setBadges(level: number)
	if level == shownLevel then
		return -- the roll paints every frame; the badges only change on a boundary
	end
	shownLevel = level
	if levelBadges[1] then
		setPair(levelBadges[1]:FindFirstChild("Level"), tostring(level))
	end
	if levelBadges[2] then
		setPair(levelBadges[2]:FindFirstChild("Level"), tostring(level + 1))
	end
end

-- Written straight onto Size, not sprung. A spring is a fire-and-forget curve: it lands the bar in
-- ~0.3s whatever the distance (so a whole level and a sliver read identically), it cannot cross a
-- level boundary partway through, and reduced-motion turns it into a hard cut -- the bar simply
-- appears full. The roll below drives it frame by frame, the shape CountUp already uses for a payout.
local function paintBar(alpha: number)
	alpha = math.clamp(alpha, 0, 1)
	for _, fill in fillers do
		fill.Size = UDim2.new(alpha, 0, fill.Size.Y.Scale, fill.Size.Y.Offset)
	end
end

-- What the next rewarded level pays, on the one authored slot. A level with nothing on it points
-- FURTHER up the ladder rather than drawing an empty box, and the title then names the level it is
-- promising -- a reward five levels out must not read as the next race's.
local function paintReward(fromLevel: number)
	local holder, slot = rewardHolder, rewardSlot
	if not (holder and slot) then
		return
	end
	local at = LevelRewardConfig.nextReward(fromLevel + 1)
	local tile = if at then LevelRewardConfig.tilesFor(at)[1] else nil
	holder.Visible = tile ~= nil
	if not (tile and at) then
		return
	end
	local icon = slot:FindFirstChild("AbilityIcon", true) :: ImageLabel?
	if icon then
		icon.Image = tile.image
	end
	local amount = slot:FindFirstChild("Amount") :: TextLabel?
	if amount then
		amount.Text = `x{tile.amount}`
	end
	if rewardTitle then
		rewardTitle.Text = if at == fromLevel + 1 then "Next Reward:" else `Reward at Lv {at}`
	end
	AbilityCard.paint(slot, tile.rarity)
end

-- Both ends of the race. A result with no XP on it -- a spectator's, or a race that paid none -- reads
-- the live profile for both, so the bar still shows where the player stands rather than nothing.
local function levelEnds(entry: any): (number, number, number, number)
	local beforeLv = tonumber(entry.levelBefore) or PlayerData.level()
	local beforeXp = tonumber(entry.xpBefore) or PlayerData.xp()
	return beforeLv,
		beforeXp,
		tonumber(entry.levelAfter) or beforeLv,
		tonumber(entry.xpAfter) or beforeXp
end

-- THE PAYOFF BEAT. The bar sweeps from where the race started to where it ended, the XP figure under
-- it ticking along with it, a tick rising in pitch as it climbs, and the badges rolling over the
-- moment the fill runs off the end. A player has to SEE the distance they moved; a bar already drawn
-- at its new value when the screen opens has told them nothing.
local ROLL_MIN, ROLL_MAX = 0.8, 2 -- a sliver still takes a beat; a triple level-up never drags
local ROLL_PER_XP = 1 / 140 -- about a race's worth of XP per second of sweep
local ROLL_TICK = 0.09

local function levelRollTime(fromLv: number, fromXp: number, toLv: number, toXp: number): number
	local span = math.max(absXp(toLv, toXp) - absXp(fromLv, fromXp), 0)
	return math.clamp(span * ROLL_PER_XP, ROLL_MIN, ROLL_MAX)
end

-- A card to play when the race crossed NO level: the same reveal, its own headline and prizes. The
-- tutorial's is what the shop sells now (WinStatsController), which is where the next arrow points --
-- a first race that ends on a bar going nowhere is the one result screen with nothing to say.
export type Teaser = { title: string, tiles: { LevelRewardConfig.Tile } }

function WinLevelReveal.play(entry: any, at: number, live: Live, teaser: Teaser?)
	local t = top
	if not t then
		warn("[LevelUp] play: no WinPanel.Holder.Top — no bar, and no card can be dealt")
		return
	end
	Log.printf("[LevelUp] play: teaser=%s card=%s slot=%s",
		if teaser then teaser.title else "none", tostring(upCard ~= nil), tostring(upSlot ~= nil))
	local beforeLv, beforeXp, afterLv, afterXp = levelEnds(entry)
	local gained = tonumber(entry.xp) or 0
	-- A result carrying no XP still gets a sweep: filling from empty up to where they stand says "this
	-- is your level" far better than a bar that was simply already there when the screen opened.
	if beforeLv == afterLv and beforeXp == afterXp then
		beforeXp = 0
	end

	shownLevel = 0
	setBadges(beforeLv)
	paintBar(beforeXp / Progression.xpToNext(beforeLv))
	setPair(xpLine, `+{gained} XP ({beforeXp}/{Progression.xpToNext(beforeLv)})`)
	paintReward(beforeLv)
	t.Visible = true
	UIAnim.fadeTree(t, 1, 0)
	-- Travel first, then fade: both stamp the same generation on the node, and a slide started after
	-- the fade cancels it and parks the bar invisible at the end of its travel.
	UIAnim.riseIn(t, 18, nil, { skipFade = true })
	UIAnim.fadeTree(t, 0, FADE)

	Log.printf("[LevelUp] play: level %d (%d xp) -> %d (%d xp), gained %d, roll in %.2fs",
		beforeLv, beforeXp, afterLv, afterXp, gained, at)
	local from = absXp(beforeLv, beforeXp)
	local span = math.max(absXp(afterLv, afterXp) - from, 0)
	local duration = levelRollTime(beforeLv, beforeXp, afterLv, afterXp)

	task.delay(at, function()
		if not live() or not t.Parent then
			return
		end
		task.spawn(function()
			local t0 = os.clock()
			local nextTick = 0
			while true do
				if not live() or not t.Parent then
					return -- the screen went away mid-roll; leave the bar wherever it stood
				end
				local elapsed = os.clock() - t0
				local a = math.min(elapsed / duration, 1)
				local eased = a * a * (3 - 2 * a) -- smoothstep, so it eases onto the total
				local lv, xp, need = levelAtXp(from + span * eased)
				local crossed = shownLevel > 0 and lv > shownLevel
				setBadges(lv)
				paintBar(xp / need)
				setPair(xpLine, `+{gained} XP ({math.floor(xp)}/{need})`)
				if crossed then
					Log.printf("[LevelUp] CROSSED into %d", lv)
					-- The instant the bar runs off the end and starts again a level higher. Everything that
					-- says so fires HERE rather than at the end of the roll, so a double level-up announces
					-- itself twice.
					paintReward(lv)
					if levelBadges[1] then
						UIAnim.punch(levelBadges[1], 1.6)
					end
					for _, fill in fillers do
						UIAnim.flash(fill)
					end
					-- The whole bar takes the hit, not only the badge on the end of it: the thing that just
					-- filled is the thing the player is watching.
					if levelBar then
						UIAnim.punch(levelBar :: GuiObject, 1.12)
					end
					UiSound.play(UiSound.REWARD, 0.45, 1.1)
					Haptics.impulse(0.45)
				end
				if a >= 1 then
					break
				end
				if elapsed >= nextTick then
					nextTick = elapsed + ROLL_TICK
					-- Pitch climbs with the bar: the sweep has somewhere it is going, and a flat tick does
					-- not say so.
					UiSound.play(UiSound.TICK, 0.14, 1.4 + a * 0.5)
				end
				RunService.RenderStepped:Wait()
			end

			paintBar(afterXp / Progression.xpToNext(afterLv))
			setBadges(afterLv)
			paintReward(afterLv)
			if rewardSlot then
				UIAnim.punch(rewardSlot, 1.12) -- what the next one pays, nudged as the bar lands under it
			end
			-- The level goes first where there is one; a teaser follows it rather than talking across it.
			local card: (() -> ())? = nil
			if afterLv > beforeLv then
				card = function()
					showLevelUp(afterLv, live)
					if teaser then
						task.delay(levelUpHold(LevelRewardConfig.tilesFor(afterLv)) + CHAIN_GAP, function()
							if live() then
								showCard(teaser.title, teaser.tiles, live)
							end
						end)
					end
				end
			elseif teaser then
				card = function()
					showCard(teaser.title, teaser.tiles, live)
				end
			end
			Log.printf("[LevelUp] roll done at level %d: %s", afterLv,
				if afterLv > beforeLv then "level card" elseif teaser then "teaser card" else "no card")
			if card then
				task.delay(UNLOCK_AT, function()
					if live() then
						(card :: () -> ())()
					end
				end)
			end
		end)
	end)
end

-- Both frames the reveal lights, for the host's fade-out list and its exclusive-context claims.
function WinLevelReveal.nodes(): { GuiObject }
	local out: { GuiObject } = {}
	for _, node in { top, levelUp } do
		if node then
			table.insert(out, node)
		end
	end
	return out
end

-- `holder` is WinPanel.Holder (the bar lives inside it, and must be resolved BEFORE the host blanks
-- every holder child that is not the result card); `screen` is WinPanel itself.
function WinLevelReveal.bind(holder: Instance, screen: Instance)
	resolveBar(holder)
	resolveCard(screen)
	Log.printf("[LevelUp] bind: bar=%s fillers=%d badges=%d xpLine=%s card=%s slot=%s",
		tostring(top ~= nil), #fillers, #levelBadges, tostring(xpLine ~= nil),
		tostring(upCard ~= nil), tostring(upSlot ~= nil))
	if not top then
		warn("[LevelUp] WinPanel.Holder.Top missing — the XP bar and every level beat are disabled")
	end
end

function WinLevelReveal.hide()
	hideLevelUp()
end

-- How long the whole reveal runs from `at`: the sweep, plus the card and every prize it deals.
function WinLevelReveal.time(entry: any, at: number, teaser: Teaser?): number
	local beforeLv, beforeXp, afterLv, afterXp = levelEnds(entry)
	local total = at + levelRollTime(beforeLv, beforeXp, afterLv, afterXp)
	local levelled = afterLv > beforeLv
	if levelled or teaser then
		total += UNLOCK_AT
	end
	if levelled then
		total += levelUpHold(LevelRewardConfig.tilesFor(afterLv))
	end
	if teaser then
		total += (if levelled then CHAIN_GAP else 0) + levelUpHold(teaser.tiles)
	end
	return total
end

return WinLevelReveal
