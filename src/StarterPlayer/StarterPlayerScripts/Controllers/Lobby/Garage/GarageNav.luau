--!nonstrict
--@title: GarageNav
--[[@description:
	Navigation for the garage: focusing a pad, the KARTS / ABILITIES mode swap, the bottom chooser
	rebuild, the ‹ › arrows, and the browse ⇄ customise stage change (with its PAINT / SKINS /
	ABILITIES sub-modes).
]]

local Controllers = script:FindFirstAncestor("Controllers")
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local Data = require(script.Parent:WaitForChild("GarageData"))
local AbilitySkins = require(script.Parent:WaitForChild("GarageAbilitySkins"))
local GarageActions = require(script.Parent:WaitForChild("GarageActions"))
local GarageAudio = require(script.Parent:WaitForChild("GarageAudio"))
local GarageFocus = require(script.Parent:WaitForChild("GarageFocus"))
local GarageHud = require(script.Parent:WaitForChild("GarageHud"))
local GarageRefresh = require(script.Parent:WaitForChild("GarageRefresh"))
local GarageShowroom = require(script.Parent:WaitForChild("GarageShowroom"))
local GarageTiles = require(script.Parent:WaitForChild("GarageTiles"))
local S = require(script.Parent:WaitForChild("GarageState"))
local Telemetry = require(Controllers:WaitForChild("Shared"):WaitForChild("Telemetry"))

local GarageNav = {}

-- Focus a pad: glide the camera to it, reveal only its kart, reset the turntable, refresh HUD. `rise`
-- re-plays the down→up pop for the newly-focused kart (every switch); the open cascade drives its own.
function GarageNav.show(i: number, rise: boolean?)
	if GarageShowroom.count() == 0 then
		return
	end
	S.index = S.wrap(i)
	local pad = GarageFocus.pad()
	if pad then
		Telemetry.step("Garage", "KartSelected", { kartId = S.currentKart().Id })
		S.selectedSkin = Data.equippedSkinOf(S.currentKart().Id)
		S.selectedModelSkin = Data.equippedModelSkinOf(S.currentKart().Id)
		pad.camCF = GarageFocus.padCamCF(pad, S.card.stage == "customise") -- frame at the active stage's distance
	end
	GarageShowroom.resetTurntable()
	GarageShowroom.applyFocusVisibility()
	GarageFocus.moveCamera()
	if rise and pad then
		GarageShowroom.triggerRise(pad, Cfg.SWITCH_RISE_TIME)
		GarageAudio.kartReveal(S.currentKart() and S.currentKart().Rarity)
	end
	GarageRefresh.refresh()
end

function GarageNav.setMode(m: string)
	S.mode = m
	S.subMode = "karts" -- a tab switch always lands on STATS; the PAINT/SKINS sub-modes are opt-in per open
	-- A tab switch cancels any in-progress preview, clean-view and worn gear included; refresh() at the
	-- end puts the showpiece back if we landed on ABILITIES.
	GarageActions.stopPreview()
	local abilities = m == "abilities"
	-- The kart-only sub-mode rail hides on ABILITIES; the InfoPanel + bottom chooser are SHARED and swap content.
	for _, part in S.kartParts do
		part.Visible = not abilities
	end
	for _, bit in S.card.bits do
		bit.Visible = not abilities -- level badge / xp bar / reward line / Overview + Statistics buttons
	end
	if abilities then
		if S.card.overviewPopup then
			S.card.overviewPopup.Visible = false
		end
		if S.card.statsPopup then
			S.card.statsPopup.Visible = false
		end
	end
	-- InfoHolder (name/desc/icon) is shared by both modes; keep it visible and let refresh fill it.
	if S.descLabel then S.descLabel.Visible = true end
	if S.iconLabel then S.iconLabel.Visible = true end
	GarageNav.rebuildChooser()
	GarageRefresh.refresh() -- repaints the top tabs too (GarageRefresh.styleTabs)
end

-- CHOOSER (bottom rail) — rebuilt for the active tab: kart tiles vs ability tiles, sharing kartTiles.
local function clearChooser()
	if not S.kartScroll then
		return
	end
	-- No per-tile animation handles to stop here any more: the tile sweeps run off ONE shared loop in
	-- GarageTiles that reads this very table, so table.clear below retires them by itself.
	for _, c in S.kartScroll:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
	table.clear(S.kartTiles)
end

function GarageNav.showAbility(i: number)
	if #S.abilityRoster == 0 then
		return
	end
	S.abilityIndex = ((i - 1) % #S.abilityRoster) + 1
	-- Skins are per-ability, so stepping to another one must re-park the strip on ITS equipped skin;
	-- leaving the old selection behind pointed the rail at a skin this ability doesn't own.
	if S.subMode == "abilitySkins" then
		AbilitySkins.syncTo(S.currentAbility())
		GarageNav.rebuildChooser()
	end
	GarageRefresh.refresh()
end

function GarageNav.rebuildChooser()
	clearChooser()
	if S.mode == "abilities" then
		if S.subMode == "abilitySkins" then
			AbilitySkins.build(S.currentAbility(), GarageTiles.makeTile, function()
				GarageRefresh.styleTiles() -- selection-only: EQUIP/PREVIEW are the explicit buttons
				GarageRefresh.refresh()
			end)
		else
			GarageTiles.buildAbilityTiles()
		end
	elseif S.subMode == "paint" then
		GarageTiles.buildPaintTiles()
	elseif S.subMode == "skins" then
		GarageTiles.buildSkinTiles()
	else
		GarageTiles.buildKartTiles()
	end
	GarageRefresh.styleTiles()
	-- Deal the new rail in left-to-right. Scaled on each tile's inner Slot, never the layout child, or
	-- the stagger would shove the row around as it played.
	local slots: { GuiObject } = {}
	for i = 1, #S.kartTiles do
		local t = S.kartTiles[i]
		if t and t.slot then
			table.insert(slots, t.slot)
		end
	end
	if #slots > 0 then
		UIAnim.staggerIn(slots, 0.03)
	end
end

-- Prev/Next step to the neighbouring SELECTABLE tile (skips locked paints/skins) and activates it.
function GarageNav.cycle(dir: number)
	local n = #S.kartTiles
	if n == 0 then
		return
	end
	local cur = GarageRefresh.selectedTileIndex() or 1
	for step = 1, n do
		local i = ((cur - 1 + dir * step) % n) + 1
		local t = S.kartTiles[i]
		if t and not t.locked and t.activate then
			t.activate()
			return
		end
	end
end

-- Show/hide the customise chrome for the active stage. Browse = kart pick only (rail + CUSTOMISE
-- button, no paint/skin/ability controls); customise = the PAINT/SKINS/ABILITIES rail + a BACK button.
function GarageNav.applyStageUI()
	local browse = S.card.stage ~= "customise"
	-- StatsButtonHolder (the row repurposed as ABILITIES) is plain stage chrome. ButtonsHolder is NOT
	-- handled here: it carries the SKINS slot, which the ability browser needs at any stage, so
	-- GarageRefresh.styleRailButtons owns its visibility on every refresh.
	local statsRow = S.carFrame:FindFirstChild("StatsButtonHolder", true)
	if statsRow and statsRow:IsA("GuiObject") then
		statsRow.Visible = not browse
	end
	-- The top mode bar is deliberately NOT stage-gated: reaching the ability browser used to mean
	-- entering customise first, which is the discoverability problem it exists to fix.
	GarageRefresh.updateStageButtons() -- CUSTOMISE only on owned karts; BACK in customise
end

-- Rail pick in customise: PAINT/SKINS are karts-mode sub-modes; ABILITIES swaps the ability browser in.
function GarageNav.enterSub(sub: string)
	if sub == "abilities" then
		GarageNav.setMode("abilities")
		return
	end
	-- Ability skins ride the ABILITIES browser, so switch mode first (setMode resets subMode) and
	-- only then park on the skins sub-mode.
	if sub == "abilitySkins" then
		if S.mode ~= "abilities" then
			GarageNav.setMode("abilities")
		end
		S.subMode = "abilitySkins"
		AbilitySkins.syncTo(S.currentAbility())
		GarageNav.rebuildChooser()
		GarageRefresh.refresh()
		return
	end
	if S.mode ~= "karts" then
		GarageNav.setMode("karts") -- back to the kart view (resets subMode), then pick the requested sub-mode
	end
	if S.subMode ~= sub then
		S.subMode = sub
		GarageNav.rebuildChooser()
		GarageRefresh.refresh()
	end
end

-- Switch stage: reframe the focused kart at the new distance (glide) and swap the chrome. Entering
-- customise lands on PAINT; returning to browse resets to the kart pick.
function GarageNav.setStage(name: string)
	if S.card.stage == name then
		return
	end
	S.card.stage = name
	GarageNav.applyStageUI()
	local pad = GarageFocus.pad()
	if pad then
		pad.camCF = GarageFocus.padCamCF(pad, name == "customise")
		GarageFocus.moveCamera()
	end
	if name == "customise" then
		GarageNav.enterSub("paint")
	else
		GarageNav.setMode("karts")
	end
end

-- Everything the tiles read back is reassigned by the modules above, so it is handed over as a getter
-- rather than a value; the callbacks are stable and go across as-is.
GarageTiles.init({
	scroll = function()
		return S.kartScroll
	end,
	template = function()
		return S.chooserTemplate
	end,
	templateLocked = function()
		return S.chooserTemplateLocked
	end,
	tiles = S.kartTiles,
	card = S.card,
	roster = S.roster,
	abilityRoster = S.abilityRoster,
	currentKart = S.currentKart,
	index = function()
		return S.index
	end,
	abilityIndex = function()
		return S.abilityIndex
	end,
	selectedSkin = function()
		return S.selectedSkin
	end,
	selectedModelSkin = function()
		return S.selectedModelSkin
	end,
	setDual = GarageHud.setDual,
	kartTileImage = GarageRefresh.kartTileImage,
	onPickKart = GarageNav.show,
	onPickAbility = GarageNav.showAbility,
	onPickPaint = GarageActions.selectPaint,
	onPickModelSkin = GarageActions.selectModelSkin,
	onCustomise = function()
		GarageNav.setStage("customise")
	end,
})

return GarageNav
