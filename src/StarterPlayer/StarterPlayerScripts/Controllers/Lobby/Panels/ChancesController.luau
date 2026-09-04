--!strict
--@title: ChancesController
--[[@description: What is inside a wheel: StarterGui.ModalUI.Chances, one authored List.Slot per crate
	drop -- icon, what it hands over, its tier and its odds -- rarest first. Opened by the View button
	on a crate's ItemDetail card, and layers over it.

	Layout lives in Studio; the authored Slot is the row template this clones. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local CrateConfig = require(Config.CrateConfig)
local CatalogKinds = require(Config.CatalogKinds)
local AbilitySkinConfig = require(Config.AbilitySkinConfig)
local AbilityShopConfig = require(Config.AbilityShopConfig)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local IconConfig = require(Config.IconConfig)
local ItemConfig = require(Config.ItemConfig)
local RarityConfig = require(Config.RarityConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local RarityPaint = require(SharedUI:WaitForChild("RarityPaint"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local Loop = require(SharedUI:WaitForChild("Loop"))
local PrizeModel = require(Controllers:WaitForChild("Rewards"):WaitForChild("PrizeModel"))
local SprayPreview = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("SprayPreview"))

local ChancesController = {}

local MENU_ID = "Chances"

-- One layer above the item card it opens from (45/46) and below the gift picker (55/56), so the drop
-- table dims the card the same way the card dims the backpack.
local SCRIM_Z, PANEL_Z = 50, 51
local SCRIM_COLOR = Color3.fromRGB(8, 9, 14)
local SCRIM_ALPHA = 0.45

local panel: Frame?
local scrim: Frame?
local list: ScrollingFrame?
local template: Frame?
local titleLabel: TextLabel?

local currentId: string?

local setText = ShadowText.set

-- Dims the item card underneath and swallows the presses aimed at it: OPEN sits directly behind this
-- list, and a click that lands on it while you are reading the odds spends a wheel.
local function ensureScrim(under: Instance): Frame
	local existing = under:FindFirstChild("ChancesScrim")
	if existing and existing:IsA("Frame") then
		return existing
	end
	local f = Instance.new("Frame")
	f.Name = "ChancesScrim"
	f.Size = UDim2.fromScale(1, 1)
	f.BackgroundColor3 = SCRIM_COLOR
	f.BackgroundTransparency = SCRIM_ALPHA
	f.BorderSizePixel = 0
	f.Visible = false
	f.ZIndex = SCRIM_Z
	f.Parent = under
	return f
end

-- One meaningful digit, and no more: 5.421 reads as "5.4%", 0.207 as "0.2%", 0.021 as "0.02%".
-- Precision only follows the number DOWN, never up -- the kart-skin tail runs to 0.002%, and a fixed
-- decimal count prints that as "0.0%", which reads as impossible rather than as rare. A trailing zero
-- is dropped, so a flat 14% is not written "14.0%".
local function oddsText(odds: number): string
	local text = if odds < 0.01
		then string.format("%.3f", odds)
		elseif odds < 0.1 then string.format("%.2f", odds)
		else string.format("%.1f", odds)
	return `{(string.gsub(text, "%.0$", ""))}%`
end

type Row = {
	odds: number,
	name: string,
	kind: string?,
	owner: string?,
	rarity: string,
	emoji: string,
	image: string?,
	spray: string?,
	-- A rental row shows the whole TIER rather than one picture: its icon walks these, and the clock
	-- badge says how long it lasts.
	cycle: { string }?,
	timer: string?,
}

-- WHAT a drop is, in the words the game uses for it elsewhere. A name alone doesn't say whether
-- "Wingman" is a kart, a skin or a spray, and a table of forty of them is where that stops being
-- guessable. Lower case throughout: the note is a sentence about the drop, and the only capitals in it
-- are the name it points at ("*ability skin for Black Hole"). Volts say what they are in their own
-- name, so they get no label.
local KIND_LABEL = {
	Karts = "kart",
	Abilities = "ability",
	Paints = "kart spray",
	ModelSkins = "kart skin",
	AbilitySkins = "ability skin",
	Items = "item",
	Rentals = "temporary ability, yours to trade",
}

-- A wheel scopes a spray to ONE kart, and WHICH one is not decided until you pull it: the server rolls
-- it across the karts you own (KartShopService.rollSprayKart). The row can't name it, and must not
-- imply the spray covers the garage -- that is what the shop sells.
local RANDOM_KART = "a random kart you own"

-- What a skin BELONGS to, for the row's "for <thing>" note: a kart skin is that kart's, an ability
-- skin is that ability's, and a spray is one of yours. Everything else stands on its own and the note
-- goes away.
local function ownerOf(reward): string?
	if reward.kind == "ModelSkins" then
		local base = string.match(reward.id, "^(Kart%d+)_")
		return if base then (CatalogKinds.describe("Karts", base)) else nil
	elseif reward.kind == "AbilitySkins" then
		local _, abilityId = AbilitySkinConfig.findSkin(reward.id)
		return if abilityId then (CatalogKinds.describe("Abilities", abilityId)) else nil
	elseif reward.kind == "Paints" then
		return if reward.kart then (CatalogKinds.describe("Karts", reward.kart)) else RANDOM_KART
	end
	return nil
end

-- A rental promises a TIER, not an ability: which one it pays is rolled when it lands. So the row
-- shows every ability it could be, one after another -- the same pool TempAbilityService.rollRental
-- draws from, minus the ownership preference it can only apply per player.
local function rentalPool(rarity: string?): { string }
	local out: { string } = {}
	for _, id in AbilityConfigs.playerIds() do
		if rarity == nil or rarity == "Random" or AbilityShopConfig.rarityOf(id) == rarity then
			local ability = AbilityConfigs.get(id)
			if ability and ability.Image then
				table.insert(out, ability.Image)
			end
		end
	end
	return out
end

local function rowsFor(crateId: string): { Row }
	local drops = CrateConfig.dropsFor(crateId)
	if not drops then
		return {}
	end
	local odds = CrateConfig.oddsFor(crateId)
	local rows: { Row } = {}
	for index, drop in drops do
		local rewards = CatalogKinds.rewardsOf(drop)
		local first = rewards[1]
		if not first then
			continue
		end
		local look = CatalogKinds.look(first)
		-- The tier and the length are both DRAWN on this row -- the icon walks the tier, the badge counts
		-- the minutes -- so the name drops the "(15 min)" every other surface has to spell out.
		local rentalRarity, rentalMinutes = nil, nil
		if first.kind == "Rentals" then
			rentalRarity, rentalMinutes = string.match(first.id, "^(.-):(%d+)$")
		end
		-- A drop can hand over several things at once ("a skin AND 250 Volts"), so the row names them all.
		local names = { if rentalRarity then `{rentalRarity} Ability` else look.name }
		for i = 2, #rewards do
			table.insert(names, CatalogKinds.look(rewards[i]).name)
		end
		table.insert(rows, {
			odds = odds[index] or 0,
			name = table.concat(names, " + "),
			kind = KIND_LABEL[first.kind],
			owner = ownerOf(first),
			rarity = look.rarity,
			emoji = look.icon,
			image = PrizeModel.icon(first)
				or (if first.kind == "Volts" then IconConfig.VOLTS
					elseif first.kind == "Rentals" then IconConfig.ABILITY
					else nil),
			spray = if first.kind == "Paints" then first.id else nil,
			cycle = if rentalMinutes then rentalPool(rentalRarity) else nil,
			timer = if rentalMinutes then `{rentalMinutes}:00` else nil,
		})
	end
	-- Sorted on the ODDS, longest shot first, not on the tier: the two disagree (a Legendary spray at
	-- 0.6% sits below an Epic kart skin at 0.2%), and in a column of percentages the percentages are
	-- what the eye follows. Ties fall back to the tier so the same odds still read best-first.
	table.sort(rows, function(a, b)
		if a.odds ~= b.odds then
			return a.odds < b.odds
		end
		return RarityConfig.rank(a.rarity) > RarityConfig.rank(b.rarity)
	end)
	return rows
end

-- Every rental icon on screen, and where each one is in its tier. Cleared with the rows.
local spinners: { { slot: ImageLabel, images: { string }, at: number } } = {}

-- Slow enough to read one ability before the next, fast enough that a row reads as "any of these"
-- rather than as a picture that happens to change.
local CYCLE_STEP = 0.5

local TIMER_HEIGHT = 0.3
local TIMER_PLATE = Color3.fromRGB(10, 11, 16)

-- The clock badge across the foot of a rental's icon: how long the ability is yours. Built here rather
-- than authored -- the template is one shared row and only this kind of drop wears one.
local function paintTimer(slot: ImageLabel, text: string?)
	local badge = slot:FindFirstChild("Timer") :: Frame?
	if not text then
		if badge then
			badge.Visible = false
		end
		return
	end
	if not badge then
		local made = Instance.new("Frame")
		made.Name = "Timer"
		made.AnchorPoint = Vector2.new(0.5, 1)
		made.Position = UDim2.fromScale(0.5, 1)
		made.Size = UDim2.fromScale(1, TIMER_HEIGHT)
		made.BackgroundColor3 = TIMER_PLATE
		made.BackgroundTransparency = 0.25
		made.BorderSizePixel = 0
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0.35, 0)
		corner.Parent = made
		local layout = Instance.new("UIListLayout")
		layout.FillDirection = Enum.FillDirection.Horizontal
		layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
		layout.VerticalAlignment = Enum.VerticalAlignment.Center
		layout.Padding = UDim.new(0.04, 0)
		layout.Parent = made
		local mark = Instance.new("ImageLabel")
		mark.Name = "Mark"
		mark.BackgroundTransparency = 1
		mark.Size = UDim2.fromScale(0.32, 0.85)
		mark.SizeConstraint = Enum.SizeConstraint.RelativeYY
		mark.Image = IconConfig.HOURGLASS
		mark.LayoutOrder = 1
		mark.Parent = made
		local label = Instance.new("TextLabel")
		label.Name = "Value"
		label.BackgroundTransparency = 1
		label.Size = UDim2.fromScale(0.6, 0.9)
		label.Font = Enum.Font.GothamBold
		label.TextColor3 = Color3.new(1, 1, 1)
		label.TextScaled = true
		label.LayoutOrder = 2
		label.Parent = made
		made.Parent = slot
		badge = made
	end
	local live = badge :: Frame
	live.Visible = true
	local value = live:FindFirstChild("Value") :: TextLabel?
	if value then
		value.Text = text
	end
end

-- A spray is SOLD as a can, and its Pattern is a tiling wrap that reads as noise at row size, so it
-- gets the same viewport can the garage tiles show. The authored Icon is an ImageLabel, so the emoji
-- fallback is a label built inside it.
local function paintIcon(slot: ImageLabel, row: Row)
	paintTimer(slot, row.timer)
	-- A tier, not a thing: the icon walks the abilities this rental could turn out to be. Started at a
	-- random one so two rows of the same tier are not in step.
	if row.cycle and #row.cycle > 0 then
		local at = math.random(#row.cycle)
		slot.Image = row.cycle[at]
		slot.ImageTransparency = 0
		local glyph = slot:FindFirstChild("Glyph") :: TextLabel?
		if glyph then
			glyph.Visible = false
		end
		table.insert(spinners, { slot = slot, images = row.cycle, at = at })
		return
	end
	local glyph = slot:FindFirstChild("Glyph") :: TextLabel?
	if row.spray then
		-- The can IS the icon. The authored ImageLabel is only the box it stands in, so its own picture
		-- is CLEARED, not just faded: the template ships with a sample icon, and leaving that behind the
		-- viewport draws two things in one slot.
		slot.Image = ""
		slot.ImageTransparency = 1
		if glyph then
			glyph.Visible = false
		end
		SprayPreview.mount(slot, row.spray)
		return
	end
	if row.image then
		slot.Image = row.image
		slot.ImageTransparency = 0
		if glyph then
			glyph.Visible = false
		end
		return
	end
	slot.ImageTransparency = 1
	if not glyph then
		glyph = Instance.new("TextLabel")
		local made = glyph :: TextLabel
		made.Name = "Glyph"
		made.Size = UDim2.fromScale(1, 1)
		made.BackgroundTransparency = 1
		made.Font = Enum.Font.GothamBold
		made.TextScaled = true
		made.Parent = slot
	end
	local made = glyph :: TextLabel
	made.Text = row.emoji
	made.Visible = true
end

-- Also what frees the spray viewports: a wheel's table carries twenty-odd of them, which is not a
-- thing to leave standing behind a closed panel.
local function clearRows()
	local holder = list
	if not holder then
		return
	end
	table.clear(spinners)
	for _, child in holder:GetChildren() do
		if child.Name == "Drop" then
			child:Destroy()
		end
	end
end

local function paint(crateId: string)
	local holder = list
	local proto = template
	if not (holder and proto) then
		return
	end
	clearRows()

	local item = ItemConfig.get(crateId)
	setText(titleLabel, if item then string.upper(item.name) else "CHANCES")

	for index, row in rowsFor(crateId) do
		local slot = proto:Clone()
		slot.Name = "Drop"
		slot.LayoutOrder = index
		slot.Visible = true

		local title = slot:FindFirstChild("Title") :: TextLabel?
		setText(title, row.name)
		setText(slot:FindFirstChild("Chance") :: TextLabel?, oddsText(row.odds))

		-- What the drop IS, and what it is FOR: "*Ability Skin for Black Hole", "*Spray". The authored
		-- grey is the design's, so only the text moves.
		local note = slot:FindFirstChild("Description") :: TextLabel?
		if note then
			local line = row.kind or ""
			if row.owner then
				line = if line == "" then `for {row.owner}` else `{line} for {row.owner}`
			end
			note.Text = if line == "" then "" else `*{line}`
			note.Visible = line ~= ""
		end

		-- The plate and the name both wear the TIER'S RAMP, scrolling -- the authored row is drawn in
		-- Legendary's, so a tier is all that changes between two rows. Deliberately `ramp` and not
		-- `card`: the card body is a dark bloom between two blacks, meant to be seen under an icon, and
		-- it reads as an unlit row here.
		RarityPaint.ramp(slot:FindFirstChild("Background"), row.rarity)
		RarityPaint.ramp(title, row.rarity)

		local icon = slot:FindFirstChild("Icon") :: ImageLabel?
		if icon then
			paintIcon(icon, row)
		end

		slot.Parent = holder
	end
	holder.CanvasPosition = Vector2.zero
end

function ChancesController.Open(crateId: string)
	if not CrateConfig.isCrate(crateId) then
		return
	end
	currentId = crateId
	MenuManager.open(MENU_ID)
end

function ChancesController:Init()
	local found = UI.wait("Chances", 10)
	if not (found and found:IsA("Frame")) then
		warn("[Chances] ModalUI.Chances missing; the drop table is disabled")
		return
	end
	panel = found :: Frame
	panel.Visible = false
	panel.ZIndex = PANEL_Z
	scrim = ensureScrim(panel.Parent :: Instance)

	-- Recursive: the header is authored INSIDE the List (LayoutOrder -99), so it scrolls with the rows
	-- rather than being pinned over them. A shallow lookup finds nothing and the title never updates.
	titleLabel = panel:FindFirstChild("GifterName", true) :: TextLabel?
	list = panel:FindFirstChild("List") :: ScrollingFrame?
	local proto = list and list:FindFirstChild("Slot")
	if proto and proto:IsA("Frame") then
		template = proto
		proto.Visible = false
	else
		warn("[Chances] List.Slot missing; there is no row to clone")
	end

	-- Parked whenever the table is closed, which is nearly always: the gate is the panel, not the rows,
	-- so a wheel with no rental in it costs one wakeup a second and nothing else.
	Loop.every(CYCLE_STEP, function()
		for _, spin in spinners do
			spin.at = spin.at % #spin.images + 1
			spin.slot.Image = spin.images[spin.at]
		end
	end, { active = function()
		return #spinners > 0 and MenuManager.isOpen(MENU_ID)
	end })

	local exit = panel:FindFirstChild("ExitButton")
	if exit and exit:IsA("GuiButton") then
		UIAnim.bindButton(exit)
		exit.Activated:Connect(function()
			MenuManager.close(MENU_ID) -- the dismissal cue rides setOpen, so every close path sounds alike
		end)
	end

	-- Own id, layered: it opens OVER the item card that asked for it, so closing it returns there.
	MenuManager.register(MENU_ID, {
		roots = { panel :: Instance, scrim :: Instance },
		modal = true,
		layered = true,
		freeze = false,
		setOpen = function(on)
			local p = panel
			if not p then
				return
			end
			if on then
				if currentId then
					paint(currentId)
				end
				if scrim then
					scrim.Visible = true
					UIAnim.fadeTree(scrim, 1, 0)
					UIAnim.fadeTree(scrim, 0, 0.15)
				end
				p.Visible = true
				UIAnim.riseIn(p)
			else
				-- Cue-less on both edges, like the card underneath it: MenuManager plays them, and it is
				-- the only one that knows a close was the GAME's (a crate open clearing the screen) rather
				-- than the player's.
				if scrim then
					local s = scrim
					UIAnim.fadeTree(s, 1, 0.15, function()
						if not MenuManager.isOpen(MENU_ID) then
							s.Visible = false
						end
					end)
				end
				UIAnim.sinkOut(p, nil, function()
					if not MenuManager.isOpen(MENU_ID) then
						p.Visible = false
						currentId = nil
						clearRows()
					end
				end)
			end
		end,
	})
end

return ChancesController
