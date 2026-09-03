--!strict
--@title: ChatAnnounce
--[[@description:
	Economy news in the chat window: what someone just unboxed, or was gifted. One composer for every
	surface, so the wording can't drift and the client half is a printer.

	BUYING IS NOT NEWS. A pull is luck and reads as news; a purchase is a price anyone could have paid,
	and announcing it turned the feed into a receipt printer for the shop.

	RARITY picks the audience. A normal pull is news in THIS server (FireAllClients); anything at
	GLOBAL_RARITY or above rides Broadcast into the chat of every live server -- that is what makes a
	1% Mothership read as a 1%. Below MIN_RARITY (Epic) nothing is said at all: the basic wheel is 84%
	Common and Rare sprays, and a feed that fires for most pulls is one nobody reads by the time the
	Mythic line lands in it. GIFTS are the exception: always this server, always pink -- they are
	between two people who share one, and nobody else needs telling.

	The line is composed here, rich text and all. ONE colour per line, the reward's own tier off the
	same RarityConfig ramp the cards use -- the rarity is the message, and a line built out of three
	differently coloured words says it three times over. It says WHO, WHAT and WHERE-FROM and stops:
	no tier in words, no price. Both are in the shop where they can be trusted, and a line carrying
	all of it reads as a receipt instead of as news.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RarityConfig = require(Config.RarityConfig)
local CatalogKinds = require(Config.CatalogKinds)
local ItemConfig = require(Config.ItemConfig)
local Broadcast = require(script.Parent.Broadcast)

local ChatAnnounce = {}

local REMOTE = "ChatAnnounce"
local TOPIC = "ChatAnnounce"

-- Epic up in the server that saw it; only Mythic is worth interrupting the other servers for. The
-- floor is not squeamishness about noise alone -- a line that fires for most pulls stops being read,
-- and then the Mythic one lands in a wall of text nobody is looking at.
local MIN_RARITY = "Epic"
local GLOBAL_RARITY = "Mythic"

-- The shop sells WHEELS; ItemConfig still calls them crates, and chat has to use the name on the
-- button the player just pressed. An id with no row here falls back to its item name.
local CRATE_NAME = {
	crate_basic = "Basic Skin Wheel",
	crate_gold = "Exclusive Skin Wheel",
}

-- Only the line that LEFT this server is marked. A tag on every other line would be saying "this
-- happened here" to people who are here -- the tag exists to explain why you are hearing about a
-- stranger.
local TAG_GLOBAL = "<b>[GLOBAL]</b>"

-- A gift is its own thing, not a tier: same pink whatever changed hands, so "someone gave someone
-- something" reads at a glance in a wall of rarity-coloured lines.
local GIFT_COLOR = Color3.fromRGB(255, 110, 199)

-- A name or an authored item name lands inside rich-text markup, so a stray `<` would eat the rest of
-- the line.
local function escape(text: string): string
	return (text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

-- The RARITY is the colour of the WHOLE line -- tag, name and all (announce wraps it). Nothing picks
-- a second colour, so what stands out is which line it is, not which word in it. Bold is all this
-- adds.
local function tint(text: string): string
	return `<b>{escape(text)}</b>`
end

export type Who = Player | string

-- How a person is named depends on WHO IS READING. A line that stays in this server names them the
-- way the rest of the game does -- the DisplayName over their head. A GLOBAL line lands in servers
-- where nobody can see that head and where a display name is not unique, so it carries the
-- (@Username) you can actually search for. A plain string is a name with no player behind it any
-- more (an offline gift's sender) and is printed as stored.
local function person(who: Who, global: boolean?): string
	if typeof(who) ~= "Instance" then
		return tint(who :: string)
	end
	local player = who :: Player
	return if global then tint(`(@{player.Name})`) else tint(player.DisplayName)
end

-- What the line is about, in the feed's own voice: the NAME, caps and bold, quoted. Nothing else --
-- the tier is what the colour says and the price is what the shop says, and a line carrying all
-- three read as a receipt rather than as news.
local function prize(label: string): string
	return tint(`"{string.upper(label)}"`)
end

-- Set by withPreview: every line goes to this one screen instead of the server. /testchat has to be
-- able to show a [Global] line without actually putting it in front of every live server.
local previewTo: Player? = nil

-- `always` skips the rarity floor, for the lines whose rarity nothing can look up (a Robux gift knows
-- only its product name). `here` keeps a line in this server whatever it rolled -- a gift is between
-- two people who share a server, and it is not news anywhere else. `color` overrides the tier ramp.
-- `global` forces the line out to every server whatever it rolled, for the handful of things whose
-- rarity is not what makes them news.
type Opts = { always: boolean?, here: boolean?, color: Color3?, global: boolean? }

local function announce(who: Who, body: string, rarity: string?, opts: Opts?)
	local o: Opts = opts or {}
	local rank = RarityConfig.rank(rarity)
	if not o.always and rank < RarityConfig.rank(MIN_RARITY) then
		return
	end
	local global = o.global == true
		or (not (o.always or o.here) and rank >= RarityConfig.rank(GLOBAL_RARITY))
	local tag = if global then `{TAG_GLOBAL} ` else ""
	-- Every line ends on the "!": this feed is here to celebrate, and the callers write the sentence
	-- without one so no line can end on two.
	local line = `{tag}{person(who, global)} {body}!`
	local text = `<font color="#{(o.color or RarityConfig.color(rarity)):ToHex()}">{line}</font>`
	if previewTo then
		Network:FireClient(REMOTE, previewTo, text)
	elseif global then
		Broadcast.publish(TOPIC, { text = text })
	else
		Network:FireAllClients(REMOTE, text)
	end
end

-- What the line is ABOUT: a drop can hand over several things at once, and the rarest is the one
-- worth a chat line. A Volts payout is Common, so it loses to anything and is filtered out by
-- MIN_RARITY when it's all there was.
local function headline(rewards: { CatalogKinds.Reward }): (CatalogKinds.Reward?, CatalogKinds.Look?)
	local best, bestLook, bestRank = nil, nil, -1
	for _, reward in rewards do
		local look = CatalogKinds.look(reward)
		local rank = RarityConfig.rank(look.rarity)
		if rank > bestRank then
			best, bestLook, bestRank = reward, look, rank
		end
	end
	return best, bestLook
end

local function crateName(crateId: string): string
	local item = ItemConfig.get(crateId)
	return CRATE_NAME[crateId] or (if item then item.name else crateId)
end

-- A wheel bought in the shop is announced as a wheel, not as the crate item behind it. The ×N stays,
-- so a bulk buy still reads as one.
local function labelOf(look: CatalogKinds.Look, kind: string, id: string, qty: number?): string
	if kind ~= "Items" or not CRATE_NAME[id] then
		return look.name
	end
	return CRATE_NAME[id] .. (if (qty or 1) > 1 then ` ×{qty}` else "")
end

-- The PLAYER goes in, not a name: which of their two names the line uses isn't known until the tier
-- has decided whether it is leaving this server (see `person`).
function ChatAnnounce.unboxed(player: Player, rewards: { CatalogKinds.Reward }, crateId: string)
	local _, look = headline(rewards)
	if not look then
		return
	end
	announce(player, `just unboxed {prize(look.name)} from {prize(crateName(crateId))}`, look.rarity)
end

-- `kind` is a CatalogKinds kind, or "Items" / "Volts".
-- A gift never leaves this server, so BOTH names in it are display names.
function ChatAnnounce.gifted(gifter: Player, recipient: Who, kind: string, id: string, qty: number?)
	local look = CatalogKinds.look({ kind = kind, id = id, qty = qty })
	announce(gifter, `just gifted {prize(labelOf(look, kind, id, qty))} to {person(recipient)}`, look.rarity, {
		here = true,
		color = GIFT_COLOR,
	})
end

-- The Robux gift path never resolves to a (kind, id) -- a receipt carries a product NAME -- so this
-- one is said as-is. The sender is a stored name (they may have left, or never been here at all for
-- an inbox delivery), which is why this one takes strings.
function ChatAnnounce.giftedNamed(gifterName: string, recipient: Who, itemName: string)
	announce(gifterName, `just gifted {prize(itemName)} to {person(recipient)}`, nil, {
		always = true,
		here = true,
		color = GIFT_COLOR,
	})
end

-- A personal kart changing hands. Global whatever the skin's own tier says: it is the one thing in
-- the game nobody can buy, and the only proof it happened is somebody hearing about it.
function ChatAnnounce.kartWon(winner: Player, loser: Player, skinName: string, rarity: string?)
	announce(winner, `just won {prize(skinName)} off {person(loser, true)} in a 1v1`, rarity, {
		always = true,
		global = true,
	})
end

-- MATCH NEWS, said only to the people it happened to. Not the same feed as a pull: nothing here is
-- luck, so there is no rarity, no tier colour and no global hop. A race is only news to the racers
-- and the people watching it. One amber for every line, so a system line is told apart from a
-- player's chat at a glance rather than by reading it.
local SYSTEM_COLOR = Color3.fromRGB(255, 196, 84)

-- `body` is plain text and is escaped whole: these lines carry player names, and none of them wants
-- markup of its own.
function ChatAnnounce.system(recipients: { Player }, body: string)
	local text = `<font color="#{SYSTEM_COLOR:ToHex()}"><b>[SYSTEM]</b> {escape(body)}</font>`
	if previewTo then
		Network:FireClient(REMOTE, previewTo, text)
		return
	end
	for _, player in recipients do
		Network:FireClient(REMOTE, player, text)
	end
end

-- Aim everything `fn` announces at ONE screen (/testchat). Same composer, same colours, same
-- [Server] / [Global] tag -- only the delivery changes, so looking at the wording can't spam a live
-- server. Nothing inside may yield: the redirect is a plain upvalue, not per-thread state.
function ChatAnnounce.withPreview(player: Player, fn: () -> ())
	previewTo = player
	local ok, err = pcall(fn)
	previewTo = nil
	if not ok then
		warn(`[ChatAnnounce] preview failed: {err}`)
	end
end

function ChatAnnounce:Init()
	Network.getRemoteEvent(REMOTE)
end

function ChatAnnounce:Start()
	-- publish() dispatches locally before it leaves, so this one subscriber prints both our own global
	-- lines and everyone else's -- and never twice.
	Broadcast.subscribe(TOPIC, function(msg)
		if type(msg) == "table" and type(msg.text) == "string" then
			Network:FireAllClients(REMOTE, msg.text)
		end
	end)
end

return ChatAnnounce
