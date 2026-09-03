--@title: RarityPaint
--[[@description:
	The one place a tier becomes colour on the client. There are exactly TWO looks, and every surface
	in the game wants one of them:

	  card(root, tier)  the three-layer card -- a dark body with the tier blooming through it, the ramp
	                    on its rim and halo. For anything with an icon and a name laid over it: the
	                    ability bar, the garage rail, the shop shelves, the unlock plate.
	  ramp(host, tier)  the tier's ramp itself, at full brightness, on ONE thing -- a word, a row plate,
	                    a band, a ring. For anything that IS the colour rather than carrying art.

	Both come off RarityConfig (cardArt / tierRamp), so the same Legendary reads the same everywhere.
	Before this, five surfaces each picked their own: the hourly shelf put the raw ramp on a card body
	(bright where every other card was dark), and the kill feed, the odds sheet, the backpack ring and
	RarityText each wrote their own copy of the whiten-gradient-scroll dance.

	An item with no tier -- a kart paint, whose colour IS the product -- passes `accent` instead and
	gets the same shapes re-hued.

	Rotation: `card` leaves the art's angle unless given one (a tile and a card rake differently);
	`ramp` lays flat along the sheet's own angle unless told to keep the art's, because a raked ramp on
	a short word crosses it diagonally and reads as a slanted gradient rather than as the tier.
]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RarityConfig = Import("Config/RarityConfig")
local UIAnim = Import("UIAnim")

local RarityPaint = {}

local WHITE = Color3.new(1, 1, 1)

-- The same three roles in each surface's own vocabulary, used only when the caller pins nothing.
local BODY = { "Main", "BG", "Background" }
local RIM = { "InnerStroke", "Outline" }
-- `Shine` is the gloss laid over a shop card. It takes the RIM ramp, not the body: it is a highlight,
-- and the body's whole job is to stay dark enough to read an icon through.
local GLOW = { "Glow", "OuterGlow", "Shine" }
local WORD = "Rarity"

type Nodes = Instance | { Instance }

export type CardOpts = {
	body: Nodes?,
	rim: Nodes?,
	glow: Nodes?,
	rotation: number?, -- nil keeps whatever angle the art shipped
	accent: Color3?, -- paint by accent instead of by tier
	trim: Color3?, -- a two-colour item: the body runs accent -> trim and the tier sits it out
	word: boolean?, -- true also paints a `Rarity` label; off by default, since most surfaces name their tier elsewhere
}

export type RampOpts = {
	rotation: number?, -- defaults to the sheet's own angle for this ramp
	keepAngle: boolean?, -- leave the authored angle alone (a band whose rake carries an edge fade)
	accent: Color3?, -- no tier: the rim shape re-hued
	scroll: boolean?, -- false for a ramp that should sit still; defaults to scrolling
	ensure: boolean?, -- add a UIGradient if the host has none (a stroke, a label)
	-- A ramp that belongs to no tier (RAINBOW_RAMP, EXCLUSIVE_RAMP), so the rails can come through the
	-- same door as everything else instead of keeping a second copy of this function.
	ramp: any?,
}

-- Shallow first, deep only if nothing shallow answers. A shop card's Buy button ships its OWN `Main`,
-- so a straight deep search for the body found the buy plate and the card itself never changed colour
-- -- the bug that kept the hourly shelf off the shared painter in the first place.
local function byName(root: Instance, names: { string }): { Instance }
	-- EVERY shallow match, not the first: a shop card wears its halo on two children (`Glow` and the
	-- `Shine` gloss over it), and stopping at one left the other holding last tier's ramp.
	local out: { Instance } = {}
	for _, name in names do
		local node = root:FindFirstChild(name)
		if node then
			table.insert(out, node)
		end
	end
	if #out > 0 then
		return out
	end
	local wanted: { [string]: boolean } = {}
	for _, name in names do
		wanted[name] = true
	end
	for _, node in root:GetDescendants() do
		if wanted[node.Name] then
			table.insert(out, node)
		end
	end
	return out
end

local function resolve(root: Instance, pinned: Nodes?, names: { string }): { Instance }
	if typeof(pinned) == "Instance" then
		return { pinned }
	elseif type(pinned) == "table" then
		return pinned :: { Instance }
	end
	return byName(root, names)
end

function RarityPaint.card(root: GuiObject, rarity: string?, opts: CardOpts?): { UIGradient }
	local o = opts or {}
	local art = if rarity then RarityConfig.cardArt(rarity) else nil
	local accent = o.accent or RarityConfig.color(rarity)
	local painted: { UIGradient } = {}

	local function write(node: Instance?, seq: ColorSequence)
		local gradient = node and node:FindFirstChildOfClass("UIGradient")
		if gradient then
			-- Stop first, as `ramp` does: a scroll already running owns this gradient's colour every
			-- frame and would paint the OLD tier back over the ramp written here. Whoever wants motion
			-- re-arms it from the list returned below, so the only thing dropped is a stale rail whose
			-- owner is gone -- the world stand's card, repainted by whichever bind adopted it.
			UIAnim.unscroll(gradient)
			gradient.Color = seq
			if o.rotation then
				gradient.Rotation = o.rotation
			end
			table.insert(painted, gradient)
		end
	end

	local body = if o.trim
		then ColorSequence.new(accent, o.trim)
		elseif art then art.body
		else RarityConfig.cardGradient(accent)
	local bodies = resolve(root, o.body, BODY)
	for _, node in bodies do
		write(node, body)
	end

	-- The sheet gives the rim and the halo ONE ramp; only the accent path has a glow of its own.
	local rim = if art then art.rim else RarityConfig.rimGradient(accent)
	local rims = resolve(root, o.rim, RIM)
	if o.rim == nil and #rims == 0 then
		-- Nothing named like an outline: the rim IS the body's own stroke, which is how the ability card
		-- is drawn. Only guessed when the caller pinned NOTHING -- pinning an empty list is a surface
		-- saying it has no rim, and its body's stroke is then someone else's to own.
		for _, node in bodies do
			write(node:FindFirstChildOfClass("UIStroke"), rim)
		end
	end
	for _, node in rims do
		write(node, rim)
		-- An `Outline` frame carries its stroke as a CHILD (Outline.Inner), so the rim is two gradients
		-- deep on the shop's card and one on the ability card's.
		for _, inner in node:GetChildren() do
			if inner:IsA("UIStroke") then
				write(inner, rim)
			end
		end
	end

	local glow = if art then art.rim else RarityConfig.glowGradient(accent)
	for _, node in resolve(root, o.glow, GLOW) do
		write(node, glow)
	end

	-- The tier WORD is text, so it goes through `ramp` -- flat and scrolling -- rather than taking the
	-- card's rake, and it stays out of the returned list, because that scroll is already a writer on it.
	local word = if o.word then root:FindFirstChild(WORD) else nil
	if word and word:IsA("TextLabel") and rarity then
		RarityPaint.ramp(word, rarity)
	end

	return painted
end

-- Weak keys: a host destroyed mid-scroll (a kill-feed line ageing out, a rebuilt odds row) has to drop
-- its entry without the caller saying so, and UIAnim.cycle prunes its own rail the same way.
local scrolling: { [UIGradient]: () -> () } = setmetatable({}, { __mode = "k" }) :: any

-- A UIGradient MULTIPLIES what it sits on, so a ramp only reads true over white -- a tint left on the
-- label, the image or the plate darkens every stop that passes under it. Which property carries that
-- tint is the only thing that differs per class.
local function whiten(host: Instance)
	if host:IsA("TextLabel") or host:IsA("TextButton") or host:IsA("TextBox") then
		(host :: any).TextColor3 = WHITE
	elseif host:IsA("ImageLabel") or host:IsA("ImageButton") then
		(host :: any).ImageColor3 = WHITE
	elseif host:IsA("UIStroke") then
		(host :: UIStroke).Color = WHITE
	elseif host:IsA("GuiObject") then
		(host :: GuiObject).BackgroundColor3 = WHITE
	end
end

-- `host` is the thing being coloured -- a label, a plate, a stroke -- or the UIGradient itself when the
-- caller already holds it. Returns the gradient it wrote, so a caller can hand it to UIAnim.shine.
function RarityPaint.ramp(host: Instance?, rarity: string?, opts: RampOpts?): UIGradient?
	if not host then
		return nil
	end
	local o = opts or {}
	local gradient: UIGradient?
	if host:IsA("UIGradient") then
		gradient = host :: UIGradient
	else
		gradient = host:FindFirstChildOfClass("UIGradient")
		if not gradient and o.ensure then
			local made = Instance.new("UIGradient")
			made.Parent = host
			gradient = made
		end
		if not gradient then
			return nil
		end
		whiten(host)
	end
	local lit = gradient :: UIGradient

	-- Stop first: a repaint has to hand the gradient back its resting ramp BEFORE the new one is
	-- written, or the "base" the next scroll captures is whatever frame the last one died on.
	local previous = scrolling[lit]
	if previous then
		previous()
		scrolling[lit] = nil
	end

	local tier = o.ramp or (if rarity then RarityConfig.tierRamp(rarity) else nil)
	lit.Color = if tier then tier.color else RarityConfig.rimGradient(o.accent or RarityConfig.color(rarity))
	if not o.keepAngle then
		lit.Rotation = o.rotation or (if tier then tier.rotation else 0)
	end
	lit.Enabled = true
	-- Only a TIER scrolls. An accent belongs to one item and has no ladder to travel along.
	if tier and o.scroll ~= false then
		scrolling[lit] = UIAnim.cycle(lit, tier.cycle)
	end
	return lit
end

-- Hand a gradient back its resting ramp. Only for one that OUTLIVES its animation -- a rail losing its
-- tag, a card repainted to a static accent. A destroyed gradient drops off the rail by itself.
function RarityPaint.release(gradient: UIGradient)
	local stop = scrolling[gradient]
	if stop then
		scrolling[gradient] = nil
		stop()
	end
end

return RarityPaint
