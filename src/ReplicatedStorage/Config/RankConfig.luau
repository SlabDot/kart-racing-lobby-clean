--!strict
--@title: RankConfig
--[[@description:
	The ranked ladder: tiers and their thresholds, per-tier trophy gain/loss, the one-time reward each
	tier pays, and the placement-match ladder a new or returning player is placed with.
	Shared so a rank badge can be drawn from the same thresholds the server settles on; the ledger
	itself lives in Round/Ranked/RankService, which is the only writer.
]]

local ShopConfig = require(script.Parent.ShopConfig)
local ItemConfig = require(script.Parent.ItemConfig)
local IconConfig = require(script.Parent.IconConfig)

export type Tier = {
	id: string,
	label: string,
	min: number, -- inclusive; the tier runs to the next row's `min` - 1
	win: number,
	lose: number,
	-- Paid ONCE, the first time the player reaches this tier. nil where the catalogue has nothing to
	-- express the promised reward with -- see `note`.
	grant: ShopConfig.Grant?,
	-- Which RankConfig.Badges cell this tier wears. The three Bronzes share one badge, as do the
	-- Silvers and the Golds -- the numeral is the label's job, not the art's.
	badge: string?,
	-- A standalone image, for a tier that ever gets art of its own outside the sheet. Wins over `badge`.
	icon: string?,
	-- The designed reward, written out where `grant` cannot pay it yet. RankService warns on these at
	-- boot rather than letting a tier quietly pay nothing.
	note: string?,
	-- A reward that is a DIFFERENT thing per player ("a random kart skin"), so it cannot be a list of
	-- ids: the CatalogKinds kind RankService rolls one unowned entry of at pay time. `grant` is then
	-- the fallback, paid only when there is nothing left to draw.
	roll: string?,
}

local RankConfig = {}

-- Bumped when the ladder resets. A profile stamped with an older season is soft-reset back into
-- placements on its next ranked settle (see `Placement.SoftResetTiers`).
RankConfig.Season = 1

-- THE MASTER SWITCH. Off ships the ladder dark: the Play menu tile wears its authored COMING SOON
-- badge and cannot be pressed, neither ranked screen registers a menu, the server refuses a ranked
-- queue however it is asked, and nothing settles trophies. Everything below stays wired and inert, so
-- turning ranked on is this one boolean rather than a re-integration.
RankConfig.Enabled = true

-- Which MatchModes ids settle trophies. Adding an id here is what makes a mode ranked -- nothing
-- threads a flag through matchmaking, and a mode listed here queues on its own key by virtue of the
-- id being its own.
RankConfig.RankedModes = {
	ranked1v1 = true,
	ranked2v2 = true,
	ranked3v3 = true,
} :: { [string]: boolean }

-- The tiles the ranked queue modal offers, in the order the art lays them out. `tile` is the authored
-- button's label (and its name plus "Button"), which is the SHORT form -- the mode's own label carries
-- the "Ranked" the panel already says at the top.
RankConfig.Queue = {
	{ id = "ranked1v1", tile = "1v1" },
	{ id = "ranked2v2", tile = "2v2" },
	{ id = "ranked3v3", tile = "3v3" },
} :: { { id: string, tile: string } }

-- THE BAN VOTE, run at the head of Selection. Each SIDE takes one ability out of the match before
-- anyone picks a loadout: whoever on a team presses first spends that team's vote, and both sides are
-- choosing at the same time. Ranked only -- a casual race is where you get to use what you bought.
RankConfig.Ban = {
	Enabled = true,
	Time = 12, -- added to the Selection phase clock, ahead of the picker
	OpenRemote = "BanVoteOpen", -- S->C: { duration, candidates, blocked, banned, taken }
	PickRemote = "BanVotePick", -- C->S: abilityId
	StateRemote = "BanVoteState", -- S->C: { banned, bans, selectionTime }
	-- The beat between the last vote landing and the loadout picker taking the screen. The bans are
	-- stamped and READ in it: dropping straight into the picker meant the only thing that ever said
	-- what the other side took was an ability quietly missing from the grid.
	-- Spent out of the Selection clock, which is already running by then, so it is not free time.
	RevealSeconds = 1.6,
	-- EXTRA cushion on top of a full rack, beyond the votes still to be spent. BanVote already reserves
	-- one ability per side that has not banned yet, so 0 already means "nobody is left under three".
	-- Raise it only to make the ban refuse cards that are merely close to stranding someone.
	Headroom = 0,
	-- A side with nobody home still bans, after a beat, so racing the AI ladder is the same ritual as
	-- racing a person rather than a screen where only you are asked anything.
	BotDelay = { 0.8, 2.6 },
}

-- What ranked asks for before it will queue you: an account level, and nothing else. A ladder whose
-- bottom rung is a player's first race ranks nobody. Server-enforced in MatchmakingService; the queue
-- modal reads the same profile field so it can say so before the press.
RankConfig.Unlock = {
	MinLevel = 5,
}

-- Why ranked is refused, or nil when it isn't. One answer for the modal, the toast and the server;
-- `level` is the ACCOUNT level, not a kart's.
function RankConfig.lockReason(level: number): string?
	return if level < RankConfig.Unlock.MinLevel then "level" else nil
end

-- Art the ladder screen paints with. The trophy mark is the one the authored Requirements rows ship
-- with -- named here so the progress bar, the ladder cards and the leaderboard rows cannot drift onto
-- three different trophies.
RankConfig.Art = {
	Trophy = "rbxassetid://118492100264276",
	TierIcon = "rbxassetid://97971030057231", -- the fallback badge, worn by a tier with no sheet cell
	TierShine = "rbxassetid://70932171948090",

	-- THE BADGE SHEET. One upload holding every rank badge, read with ImageRectOffset. Authored at
	-- 2048x1536 with 512px cells; Roblox caps an upload at 1024 on the long edge, so what the engine is
	-- served -- and what these numbers are in -- is 1024x768 with 256px cells. Measure any new cell
	-- against the SERVED size, not the file on disk.
	Sheet = "rbxassetid://108935294570926", -- reupload: same 4x3 layout, updated Bronze badge
	SheetCell = 256,

	-- The searching loop, on the sheet's UI-art row: plain and shiny, same drawing. Cells, not ids --
	-- they are on the badge sheet and there is no separate upload to name.
	Loop = { 1, 3 },
	ShinyLoop = { 3, 3 },
}

-- ROBLOX BADGES, one per rank, awarded the first time a player reaches the tier (RankService). These
-- are BADGE ids, not image ids: they are handed out with BadgeService and live on the player's own
-- Roblox profile. The badge drawn on a rank card is Art.Sheet's cell and has nothing to do with these.
RankConfig.RankBadges = {
	Bronze = 2378597425854958,
	Silver = 2361220114528875,
	Gold = 3974848157418898,
	Platinum = 3795652864467962,
	Diamond = 2670890277236934,
	Master = 2332717356700013,
	Grandmaster = 1042211864068858,
	WorldClass = 2832087531129899,
} :: { [string]: number }

-- Which cell of the sheet each badge sits in, by column and row (1-based, left to right, top to
-- bottom). Row 3 is UI art rather than ranks, so no badge points at it -- see Art.Loop below.
RankConfig.Badges = {
	Bronze = { 1, 1 },
	WorldClass = { 2, 1 },
	Grandmaster = { 3, 1 },
	Master = { 4, 1 },
	Platinum = { 1, 2 },
	Diamond = { 2, 2 },
	Gold = { 3, 2 },
	Silver = { 4, 2 },
} :: { [string]: { number } }

-- Ascending. A tier's win/lose are the trophies a finished ranked match moves once the player is out
-- of placements: the ladder gets stingier and more punishing the higher it goes, so the top ranks
-- cost real wins to hold rather than being a high-water mark nobody falls off.
RankConfig.Tiers = {
	{ id = "BronzeI", label = "Bronze I", min = 0, badge = "Bronze", win = 12, lose = 3,
		grant = { items = { crate_basic = 1 } } },
	{ id = "BronzeII", label = "Bronze II", min = 25, badge = "Bronze", win = 12, lose = 3,
		grant = { volts = 200 } },
	{ id = "BronzeIII", label = "Bronze III", min = 50, badge = "Bronze", win = 12, lose = 3,
		grant = { items = { crate_basic = 3 } } },
	-- A RENTAL (docs/trading.md): half an hour of an Epic, as a token in the backpack. The ladder is
	-- where a player meets abilities they have not bought -- and a rental can be traded away instead,
	-- which is the point of it being an object rather than an unlock.
	{ id = "SilverI", label = "Silver I", min = 100, badge = "Silver", win = 11, lose = 3,
		grant = { volts = 250, rentals = { { rarity = "Epic", minutes = 30 } } } },
	{ id = "SilverII", label = "Silver II", min = 150, badge = "Silver", win = 11, lose = 3,
		grant = { items = { crate_basic = 5 } } },
	-- "x10 random sprays" IS ten basic wheels: that wheel's whole table is a random kart spray
	-- (ItemConfig.crate_basic), so paying it as sprays directly would only skip the reveal.
	{ id = "SilverIII", label = "Silver III", min = 200, badge = "Silver", win = 11, lose = 3,
		grant = { items = { crate_basic = 10 } } },
	{ id = "GoldI", label = "Gold I", min = 300, badge = "Gold", win = 10, lose = 4,
		grant = { items = { crate_gold = 1 } } },
	{ id = "GoldII", label = "Gold II", min = 500, badge = "Gold", win = 10, lose = 4,
		grant = { volts = 500, rentals = { { rarity = "Legendary", minutes = 60 } } } },
	{ id = "GoldIII", label = "Gold III", min = 650, badge = "Gold", win = 10, lose = 4,
		grant = { items = { crate_gold = 1 } } },
	-- A kart skin the player does not own yet, drawn at pay time; the Volts are what a complete
	-- collection is paid instead, since there is nothing left to draw.
	{ id = "Platinum", label = "Platinum", min = 800, badge = "Platinum", win = 9, lose = 4,
		roll = "ModelSkins", grant = { volts = 750 } },
	{ id = "Diamond", label = "Diamond", min = 1000, badge = "Diamond", win = 8, lose = 5,
		grant = { items = { crate_gold = 2 } } },
	{ id = "Master", label = "Master", min = 1500, badge = "Master", win = 7, lose = 5,
		grant = { items = { crate_gold = 3 } } },
	{ id = "Grandmaster", label = "Grandmaster", min = 2500, badge = "Grandmaster", win = 6, lose = 6,
		grant = { items = { crate_gold = 5 } } },
	-- The HoverKart is a kart SKIN, not a kart: Kart1_HoverKart carries no price and no shelf, so the
	-- ladder and the Basic Wheel's rarest pull are the only two doors onto it.
	{ id = "WorldClass", label = "World Class", min = 5000, badge = "WorldClass", win = 5, lose = 7,
		grant = { modelSkins = { "Kart1_HoverKart" } } },
} :: { Tier }

-- HOW LONG A RANKED QUEUE WAITS for humans before it races with AI in the empty seats -- BY TIER,
-- walked evenly across the ladder the same way BotSkill below is. Its own numbers, longer than the
-- casual queue's: a ranked match is worth waiting for, and a ladder that fills instantly is a ladder
-- played against bots.
--
-- IT RISES WITH THE RANK because a bot pays real trophies either way, and the higher the tier the more
-- that matters: Bronze is better served by racing soon, World Class by racing a person. The wait is
-- also what the skill band rides on (SkillBand), so a high tier holds out longer for an on-band
-- opponent as well as for a human one.
--
-- 0 or less at EITHER end is humans-only for the whole ladder: a ramp with one end at zero would hand
-- the tier just below it a two-second wait, which is not what "never" means.
RankConfig.BotFill = {
	Low = 45, -- Bronze I
	High = 90, -- World Class
}

-- The ranked queue's bot-fill wait for a group whose best member sits at `tierIndex`. Negative =
-- humans only, which is what every caller already reads as "no bot fill".
function RankConfig.botFillFor(tierIndex: number): number
	local band = RankConfig.BotFill
	if band.Low <= 0 or band.High <= 0 then
		return -1
	end
	local steps = math.max(1, #RankConfig.Tiers - 1)
	local t = math.clamp(tierIndex - 1, 0, steps) / steps
	return math.floor(band.Low + (band.High - band.Low) * t + 0.5)
end

-- The AI a ranked field meets is drawn from the TIER, not from the adaptive rating the casual queue
-- uses (Round/Bots/BotSkill): trophies are already a statement about how well this player races, and
-- a Bronze grid that has quietly learned to drive like Grandmaster's would make the ladder lie.
-- Walked evenly across the tiers, so Bronze I meets the easiest field the tier roll can build and
-- World Class the hardest. Same 0..1 units as BotConfig.Skill, and clamped to its Min/Max.
RankConfig.BotSkill = {
	Floor = 0.10,
	Ceiling = 1.00,
	-- How far a field may wander from the player's own tier, in TIERS, rolled once per match. Every
	-- ranked grid landing on exactly your rating makes the races interchangeable; a few tiers of give
	-- means some are a fight and some are a lap of honour. Bounded on purpose: at three, a Bronze I
	-- player's hardest possible field is Silver I -- never World Class.
	Drift = 3,
}

-- One tier's worth of the 0..1 field rating.
local function tierStep(): number
	local band = RankConfig.BotSkill
	return (band.Ceiling - band.Floor) / math.max(1, #RankConfig.Tiers - 1)
end

-- The field rating for a player holding `trophies`, before any drift.
function RankConfig.botSkillFor(trophies: number): number
	local _, index = RankConfig.tierAt(trophies)
	return RankConfig.BotSkill.Floor + tierStep() * (index - 1)
end

-- Wander one grid off its rating. TRIANGULAR rather than flat: summing two rolls peaks the
-- distribution at no drift, so most matches sit on the player's own tier and a full two-tier swing is
-- the rare one. Roll it ONCE per match, not per player -- averaging a drift per racer cancels it out
-- and every field lands back on the rating it started from.
function RankConfig.driftSkill(skill: number, rng: Random?): number
	local band = RankConfig.BotSkill
	local r = rng or Random.new()
	local drift = (r:NextNumber() + r:NextNumber() - 1) * band.Drift * tierStep()
	return math.clamp(skill + drift, band.Floor, band.Ceiling)
end

RankConfig.Placement = {
	Matches = 10,

	-- A won placement match pays the tier's own `win` plus one trophy for every win already in a row,
	-- to a ceiling. BUILT, not handed over: the run is worth what the player has strung together, and a
	-- loss drops the streak to nothing, so the estimate still falls faster than it climbs.
	StreakBonus = 1,
	-- Wins that pay the FULL bonus. Past this the run pays TailStreakBonus each instead: a placement
	-- streak is already the fastest way onto the board and the last three wins were worth as much as
	-- the first three, so a player who could string five together placed miles above one who could
	-- string four. The taper keeps a long run the best outcome without making it the only one.
	FullStreakWins = 5,
	TailStreakBonus = 0.5,
	MaxStreakBonus = 8,

	-- How far BELOW last season's finish a returning player restarts placements. Two tiers: a
	-- Platinum finisher places from Gold II, which is fast to climb out of and still has to be climbed.
	SoftResetTiers = 2,

	-- A lost placement match costs the tier's normal `lose`. The placement bonus is a gain multiplier,
	-- not a shield -- without this a player could sit at 0 trophies through ten losses and place
	-- exactly where a player who won nothing would.
	LoseTrophies = true,
}

-- QUITTING A LIVE MATCH. A forfeit is a loss the other side never got to race, so it costs more than
-- one -- and it costs it during placements too, where an ordinary loss may be free. Only the quitter
-- pays: a match called off before the lights never reaches payout, so nobody who stayed settles
-- anything. Applied by Round/Match/LeavePenalty through RankService.settleLeave.
RankConfig.Forfeit = {
	-- Twice a loss: a tier loses 3-7, so quitting costs 6-14.
	Multiplier = 2,
	MinTrophies = 5,
}

-- What leaving a live ranked match costs a player racing at `tier`.
function RankConfig.forfeitLoss(tier: Tier): number
	return math.max(RankConfig.Forfeit.MinTrophies, math.ceil(tier.lose * RankConfig.Forfeit.Multiplier))
end

-- Tier holding `trophies`, plus its 1-based index. Never nil: the first row starts at 0 and the last
-- has no ceiling.
function RankConfig.tierAt(trophies: number): (Tier, number)
	local tiers = RankConfig.Tiers
	local best, bestIndex = tiers[1], 1
	for i, tier in tiers do
		if trophies >= tier.min then
			best, bestIndex = tier, i
		end
	end
	return best, bestIndex
end

-- Point `label` at one cell of the sheet. The ONE writer of the three properties a cell needs: set
-- the image and forget the rect and a label wears whichever cell the last one left behind, which is
-- the bug this exists to make impossible.
local function dressCell(label: ImageLabel, cell: { number })
	local size = RankConfig.Art.SheetCell
	label.Image = RankConfig.Art.Sheet
	label.ImageRectOffset = Vector2.new((cell[1] - 1) * size, (cell[2] - 1) * size)
	label.ImageRectSize = Vector2.new(size, size)
end

-- The searching loop (the overhead plate spins it while its wearer is queued).
function RankConfig.dressLoop(label: ImageLabel, shiny: boolean?)
	dressCell(label, if shiny then RankConfig.Art.ShinyLoop else RankConfig.Art.Loop)
end

-- Paint `label` with this tier's badge: its cell of the sheet, or standalone `icon` art for a tier
-- the sheet has no cell for.
function RankConfig.dressBadge(label: ImageLabel, tier: Tier)
	local cell = if tier.badge then RankConfig.Badges[tier.badge] else nil
	if cell then
		dressCell(label, cell)
		return
	end
	label.Image = tier.icon or RankConfig.Art.TierIcon
	label.ImageRectOffset = Vector2.zero
	label.ImageRectSize = Vector2.zero
end

function RankConfig.tierById(id: string): (Tier?, number?)
	for i, tier in RankConfig.Tiers do
		if tier.id == id then
			return tier, i
		end
	end
	return nil, nil
end

-- Trophies a won placement match pays: the tier's own gain plus the wins already strung together, so
-- a placement run never pays less than racing normally would. The bonus TAPERS past FullStreakWins --
-- floored, because trophies are whole, which is why a tail win pays every other time rather than half
-- a trophy each.
function RankConfig.placementGain(streak: number, tier: Tier): number
	local placement = RankConfig.Placement
	local wins = math.clamp(math.floor(streak), 0, placement.MaxStreakBonus)
	local full = math.min(wins, placement.FullStreakWins)
	local bonus = full * placement.StreakBonus + (wins - full) * placement.TailStreakBonus
	return tier.win + math.floor(bonus)
end

-- Where a returning player's placements start, in trophies: the bottom of the tier `SoftResetTiers`
-- below where they finished.
function RankConfig.softResetTrophies(lastSeasonTrophies: number): number
	local _, index = RankConfig.tierAt(lastSeasonTrophies)
	local target = RankConfig.Tiers[math.max(1, index - RankConfig.Placement.SoftResetTiers)]
	return target.min
end

-- THE SEASON LEADERBOARD (Round/Ranked/RankBoardService). One OrderedDataStore per season, so a new
-- season starts empty rather than needing anything cleared.
RankConfig.Board = {
	TopN = 100, -- GetSortedAsync's page ceiling, and what the authored screen advertises
	RefreshSeconds = 90,
	PushSeconds = 120,
	MinTrophies = 1, -- below this a player is unranked rather than bottom of the board

	-- The authored row draws an account LEVEL beside the trophies, and an OrderedDataStore holds ONE
	-- number per key. Reading a hundred profiles to fill that pill is far past any server's read
	-- budget, so the level rides INSIDE the sorted value: `trophies * LevelScale + level`. Sorting is
	-- unchanged (trophies still dominate) and the level becomes the tie-break, which is a better one
	-- than the arbitrary order equal trophies would otherwise take. Level is clamped, because a value
	-- at or past the scale would carry into the trophy digits and invent a rank.
	LevelScale = 1000,
}

function RankConfig.boardStore(): string
	return `RankedBoard_S{RankConfig.Season}`
end

function RankConfig.packBoardValue(trophies: number, level: number): number
	local scale = RankConfig.Board.LevelScale
	return math.max(0, math.floor(trophies)) * scale + math.clamp(math.floor(level), 0, scale - 1)
end

function RankConfig.unpackBoardValue(value: number): (number, number)
	local scale = RankConfig.Board.LevelScale
	return math.floor(value / scale), value % scale
end

export type RewardTile = {
	image: string,
	amount: number,
	label: string,
	-- A CATALOGUE prize (a kart, a kart skin, an ability): its art lives in the kart and ability trees,
	-- which nothing on the boot path may pull in from here, so `image` is empty and the ladder screen
	-- resolves it through PrizeModel off these two.
	kind: string?,
	id: string?,
	-- The tier the slot is painted in. Nil is not "Common": it means the prize has no tier to wear
	-- (a roll that is a different skin every time), and those keep the authored blue.
	rarity: string?,
	exclusive: boolean?,
	-- A prize that is a DIFFERENT thing per player: the CatalogKinds kind it is drawn from. The ladder
	-- screen shows the whole pool on one slot rather than a single icon that names none of it.
	roll: string?,
}

-- Grant field -> CatalogKinds kind. Spelled out rather than read off CatalogKinds: that module requires
-- every kart and ability config, and RankConfig is asked whether a mode is ranked from the boot path.
local CATALOG_FIELDS: { { field: string, kind: string } } = {
	{ field = "karts", kind = "Karts" },
	{ field = "abilities", kind = "Abilities" },
	{ field = "paints", kind = "Paints" },
	{ field = "modelSkins", kind = "ModelSkins" },
	{ field = "abilitySkins", kind = "AbilitySkins" },
}

-- Prizes the ladder draws as EXCLUSIVE, wearing `ExclusiveHolder` instead of the authored blue: the
-- Robux wheel and the Volt one share their art, and only the holder tells them apart.
RankConfig.ExclusiveItems = { crate_gold = true } :: { [string]: boolean }

-- Lifted from the Robux buy button in the authored StockShop (Shared.ModalUI.StockShop, Buy2Button),
-- so a prize that would otherwise cost Robux wears the same purple wherever it is shown. It replaces
-- the tier ramp on ALL THREE of a slot's layers -- fill, rim and halo -- not just the fill.
RankConfig.ExclusiveHolder = ColorSequence.new({
	ColorSequenceKeypoint.new(0, Color3.new(0.9764706, 0.34117648, 1)),
	ColorSequenceKeypoint.new(0.65, Color3.new(0.54509807, 0.17254902, 1)),
	ColorSequenceKeypoint.new(1, Color3.new(0.24705882, 0.039215688, 0.6117647)),
})

-- Never drawn by a `roll`, however rollable the catalogue says it is: the HoverKart is World Class's
-- own prize, and a Platinum that can hand it over four tiers early is the ladder paying its top reward
-- for less. Read by RankService's draw AND by the screen that advertises the pool.
RankConfig.RollExcluded = { Kart1_HoverKart = true } :: { [string]: boolean }

-- What a `roll` tier promises, in the words the ladder card shows. Keyed by CatalogKinds kind.
RankConfig.RollLabels = {
	ModelSkins = "Random Kart Skin",
} :: { [string]: string }

-- A tier's reward as the tiles the ladder screen draws: one per thing the grant hands over. Empty for
-- a tier whose reward the catalogue cannot express yet (`note`), which is what makes those cards read
-- as "nothing here" rather than as a wheel nobody will receive.
function RankConfig.rewardTiles(tier: Tier): { RewardTile }
	local out: { RewardTile } = {}
	if tier.roll then
		return {
			{ image = IconConfig.KART, amount = 1, label = RankConfig.RollLabels[tier.roll] or tier.roll,
				roll = tier.roll },
		}
	end
	local grant = tier.grant
	if not grant then
		return out
	end
	if grant.volts and grant.volts > 0 then
		-- Volts have no tier of their own; they wear Legendary because that gold IS the currency's
		-- colour, and the slot reads as a prize instead of an unpainted hole in the row.
		table.insert(out, { image = IconConfig.VOLTS, amount = grant.volts, label = "Volts", rarity = "Legendary" })
	end
	-- Which ability a rental turns out to be is rolled per player at pay time, so the tile names the
	-- TIER and the clock, the way the level ladder's does.
	for _, rental in grant.rentals or {} do
		table.insert(out, {
			image = IconConfig.ABILITY,
			amount = 1,
			label = `{rental.rarity or "Random"} Ability ({rental.minutes} min)`,
			rarity = rental.rarity,
		})
	end
	local items: { [string]: number } = grant.items or {}
	for itemId, qty in items do
		local item = ItemConfig.get(itemId)
		local tile: RewardTile = {
			image = (if item then item.image else nil) or "",
			amount = qty,
			label = if item then item.name else itemId,
			id = itemId,
			rarity = if item then item.rarity else nil,
			exclusive = RankConfig.ExclusiveItems[itemId],
		}
		table.insert(out, tile)
	end
	for _, spec in CATALOG_FIELDS do
		local ids: { string } = (grant :: any)[spec.field] or {}
		for _, id in ids do
			table.insert(out, { image = "", amount = 1, label = id, kind = spec.kind, id = id })
		end
	end
	return out
end

-- Is this one of the ladder's modes, whether or not ranked is switched on? The queue asks this to
-- refuse a ranked mode while the feature is dark -- `isRanked` would answer no and let it through as
-- an ordinary race that pays no trophies.
function RankConfig.isRankedMode(modeId: string?): boolean
	return modeId ~= nil and RankConfig.RankedModes[modeId] == true
end

-- Does this mode settle trophies right now? Everything that behaves differently for ranked -- the
-- reserved server, the tier-drawn bot grid, admin immunity, the settle itself -- hangs off this, so
-- `Enabled = false` takes the whole ladder out in one place.
function RankConfig.isRanked(modeId: string?): boolean
	return RankConfig.Enabled and RankConfig.isRankedMode(modeId)
end

return RankConfig
