--!nonstrict
--@title: GarageState
--[[@description:
	The kart garage's mutable state in one owner: rosters, the focused kart / ability indices, the
	active mode + sub-mode, the previewed skins, and the HUD node refs bound by GarageHud. Every other
	Garage module requires this and reads/writes it live rather than holding its own copy.
]]

local Data = require(script.Parent:WaitForChild("GarageData"))
local GarageShowroom = require(script.Parent:WaitForChild("GarageShowroom"))

export type Pad = {
	model: Model,
	rarity: string,
	rainbow: boolean,
	center: Vector3, -- world point the kart sits on (Kart Spawn X/Z, Upper Part top Y) at rest
	baseHalfHeight: number, -- S=1 half-height of the placed kart (re-ground on scale)
	centerOffXZ: Vector3?, -- pivot→bbox-centre offset in the pivot's frame; keeps the VISIBLE kart centred as it spins
	faceYaw: number, -- base yaw so the kart faces this pad's camera (spin is added on top)
	yawFix: number, -- per-template correction: the Body's forward yaw within the model's baked pivot frame

	outward: Vector3, -- flat unit dir from ring centre to this pad (drives the hero-shot framing per stage)
	back: number, -- base camera distance for this pad; the stage adds OVERVIEW_ADD / CUSTOMISE_ADD
	camCF: CFrame, -- hero shot framing this pad (recomputed for the active stage)
	neon: { BasePart }, -- LED parts tinted to the kart's rarity
	decals: { [Instance]: number }, -- platform car-image decals hidden while open
	kart: Model?,
	upper: Model?, -- the podium's "Upper Part" (the disc that rises on the reveal)
	upperOrigCF: CFrame?, -- Upper Part's resting pivot (restored after the reveal)
	riseOffset: number, -- current reveal Y offset (Cfg.RISE_DROP..0) for the Upper Part
	kartOffset: number, -- the kart's own reveal Y offset: lags riseOffset so the disc lifts it
	riseYaw: number, -- current reveal yaw, eased to 0
	riseStart: number?, -- os.clock() this pad's rise began (nil = at rest); staggered on open, refired on switch
	riseDur: number?, -- seconds for this pad's current rise (open cascade uses Cfg.RISE_TIME, a switch is faster)
}

local GarageState = {}

GarageState.roster = {} :: { any }
GarageState.abilityRoster = {} :: { string } -- player-facing ability ids (the ABILITIES tab browses these)
GarageState.abilityIndex = 1
GarageState.previewToken = 0 -- cancels a stale "restore chrome after preview" when a newer preview supersedes it
GarageState.statMax = { Speed = 1, Accel = 1, Brake = 1 }

GarageState.index = 1
GarageState.mode = "karts" -- "karts" | "abilities"
GarageState.selectedSkin = "Default" -- focused kart's previewed PAINT
GarageState.selectedModelSkin = "Default" -- focused kart's previewed MODEL skin
GarageState.subMode = "karts" -- lower pane on the KARTS tab: "karts" (stats) | "paint" (colours) | "skins" (model swaps)

-- card bundles the stage, the level-card nodes, the deep-link target and the `held` flag — one table
-- so the modules below stay well under Luau's 200-local cap.
GarageState.card = { bits = {} } :: { [string]: any }
GarageState.kartTiles = {} :: { [number]: any } -- bottom chooser rail (per-tile: btn, selectEffect, hoverBlur, isSelected, …)
-- The rail is destroyed and rebuilt on every list change, which drops its scroll offset. These
-- remember where each list was left so stepping into customise and back lands where you were.
GarageState.railScroll = {} :: { [string]: number } -- list key -> CanvasPosition.X
GarageState.railKey = nil :: string? -- the list the rail is showing right now
-- The list whose restore is IN FLIGHT. Held for the whole restore rather than consumed by the first
-- reader: one navigation fires refresh() several times, and each one ends in scrollToSelected.
GarageState.railRestoring = nil :: string?
GarageState.statBars = {} :: { [string]: { value: TextLabel?, shadow: TextLabel? } } -- stat key -> its row's value labels
GarageState.kartParts = {} :: { GuiObject } -- KARTS-tab-only regions, hidden while the ABILITIES codex shows

-- Bound to the authored StarterGui.KartsGarage by GarageHud.build; nil until then.
GarageState.screen = nil :: ScreenGui?
-- Wraps CarFrame. A plain Frame on purpose — a fullscreen CanvasGroup rasterised the HUD and made it
-- blurry; the fades that wanted it run as UIAnim.fadeTree over CarFrame instead. This node is now only
-- the visibility/click switch (a faded tree still takes clicks).
GarageState.group = nil :: Frame?
GarageState.carFrame = nil :: Frame?
-- Authored KartsGarage.ModeTabs: the KARTS / ABILITIES switch, and the only entry to the ability
-- browser. Ability SKINS is not up here — it's the railSkins slot under the ability's own card.
GarageState.tabsFrame = nil :: Frame?
GarageState.tabKarts = nil :: ImageButton?
GarageState.tabAbilities = nil :: ImageButton?
GarageState.infoHolder = nil :: GuiObject? -- RightHolder.InfoHolder; re-entered on every focus swap
GarageState.infoBg = nil :: ImageLabel? -- InfoHolder.BG; tinted to the focused item's accent
GarageState.nameLabel = nil :: TextLabel?
GarageState.nameShadow = nil :: TextLabel?
GarageState.rarityText = nil :: TextLabel?
GarageState.rarityShadow = nil :: TextLabel?
GarageState.cardGlow = nil :: UIStroke?
-- Carries authored InStock / OutStock|NoStock gradients (GarageRefresh.paintStock). The authored
-- RestockTimer beside it is hidden at build and never bound -- the garage shows no reset clock.
GarageState.stockLabel = nil :: TextLabel? -- InfoHolder.Stock: "In stock!" / "No stock!"
GarageState.buyWidget = nil :: GuiObject? -- Buttons.Buttons.Buy: greys out when the answer is no
GarageState.buyRobuxWidget = nil :: GuiObject? -- Buttons.Buttons.BuyRobux; both hide once the item is owned
-- What BuyRobux would buy, written by the same refresh that decides whether to show it — so nil here
-- and a hidden widget are always the same answer.
GarageState.robuxTarget = nil :: { kind: string, id: string }?
-- The Volts price the buy button is currently ADVERTISING, so a refusal that arrives from the server
-- can size a Volt pack against the number the player was actually looking at. nil whenever the button
-- is not selling for Volts.
GarageState.buyVolts = nil :: number?
-- The garage was opened to LOOK at one item (a shop card press) rather than to browse: the rail, the
-- tabs and every button stand down, leaving the item's line and the way out. Cleared on close.
GarageState.previewOnly = false
GarageState.shopWidget = nil :: GuiObject? -- Buttons.Buttons.Shop; the whole CTA for a locked skin or spray
-- Which skin the Shop button would go and get, as a CatalogKinds kind + id. Same contract as
-- robuxTarget: written by the refresh that shows the button, nil whenever it is hidden.
GarageState.shopTarget = nil :: { kind: string, id: string }?
GarageState.equipWidget = nil :: GuiObject? -- Buttons.Buttons.Equip; replaces the buy pair once owned
GarageState.previewWidget = nil :: GuiObject? -- Buttons.Buttons.Preview; the owned-ability action
GarageState.ownedWidget = nil :: GuiObject? -- Buttons.Buttons.Owned; retired chip, kept only to force it hidden
GarageState.descLabel = nil :: TextLabel? -- kart / ability description (RightHolder.InfoHolder)
GarageState.descShadow = nil :: TextLabel?
GarageState.iconLabel = nil :: ImageLabel? -- ability icon (abilities tab only)
GarageState.chooserTemplate = nil :: Instance? -- authored SlotHolder, cloned per owned-kart / ability / paint / skin tile
GarageState.chooserTemplateLocked = nil :: Instance? -- same slot with LockedIcon shown, cloned per locked kart
GarageState.kartScroll = nil :: ScrollingFrame? -- KartList's inner scroll: the SHARED chooser (karts/abilities/paint/skins)
GarageState.kartListPanel = nil :: Frame?
GarageState.skinStripPanel = nil :: Frame?
-- RightHolder.ButtonsHolder{ SkinsButton, WarpsButton }. railSkins doubles as the ability-skin entry
-- while the ability browser is up. (StatsButtonHolder.ForwardButton is GarageStats' and isn't a rail
-- slot -- it opens a panel rather than switching sub-mode, so nothing here tracks its state.)
GarageState.railPaint = nil :: ImageButton?
GarageState.railSkins = nil :: ImageButton?

function GarageState.currentAbility(): string?
	return GarageState.abilityRoster[GarageState.abilityIndex]
end

function GarageState.currentKart()
	return GarageState.roster[GarageState.index]
end

-- A model skin is a whole different body wearing its own art, so a wrap has no colour roles left to
-- repaint on it (docs/skins.md). PAINT is therefore off the table for as long as one is on the kart.
function GarageState.paintBlocked(): boolean
	return GarageState.mode ~= "abilities" and GarageState.selectedModelSkin ~= "Default"
end

function GarageState.wrap(i: number): number
	-- Only the first #roster pads hold a kart; cycling stays within those.
	local n = math.max(math.min(GarageShowroom.count(), #GarageState.roster), 1)
	return ((i - 1) % n) + 1
end

-- First unlocked kart in ring order, so the garage opens on a kart the player can actually drive
-- instead of a locked silhouette they'd have to scroll past. Falls back to pad 1 if none are owned.
function GarageState.firstOwnedIndex(): number
	local owned = Data.ownedKartSet()
	for i, desc in GarageState.roster do
		if owned[desc.Id] == true then
			return i
		end
	end
	return 1
end

-- What the garage focuses on open: the kart you're actually driving, so it matches the lobby and
-- the loadout you'd race with. Falls back to the first owned kart when the equipped one isn't in
-- the roster (a skin-only model, or data drift).
function GarageState.defaultIndex(): number
	local equipped = Data.equippedKart()
	if equipped then
		local owned = Data.ownedKartSet()
		for i, desc in GarageState.roster do
			if desc.Id == equipped and owned[desc.Id] == true then
				return i
			end
		end
	end
	return GarageState.firstOwnedIndex()
end

return GarageState
