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

-- Selecting a tile only PREVIEWS now (equipping is the CTA's job), so the podium can be wearing a skin
-- that was never equipped. Leaving the strip has to put the kart back into what it actually wears, or
-- the preview follows you into the ability tab and out to the lobby as if you owned it.
local function resyncSkinPreview()
	local desc = S.currentKart()
	if not desc then
		return
	end
	local paint = Data.equippedSkinOf(desc.Id)
	local model = Data.equippedModelSkinOf(desc.Id)
	if S.selectedSkin == paint and S.selectedModelSkin == model then
		return
	end
	S.selectedSkin, S.selectedModelSkin = paint, model
	GarageFocus.replaceModelSkin(model) -- model first: the paint recolours whatever model is on
	-- INSTANT, not sprayed. The cans belong to CHOOSING a paint; this is the undo that runs when you
	-- leave the strip, and spraying it made pressing Back play the whole beat again to put back the
	-- colour the kart already had before you walked in. `animate` false skips sprayTo entirely.
	GarageFocus.replaceSkin(paint, false)
	GarageShowroom.applyFocusVisibility()
end

-- An ability demos ON a kart, and a locked one is a black silhouette you do not own — so the ABILITIES
-- tab drops focus onto the kart you actually drive rather than previewing effects on a kart that is
-- still for sale. No-op when the focused kart is already owned, so browsing karts you own is untouched.
local function focusOwnedKartForPreview()
	local desc = S.currentKart()
	if desc and Data.ownedKartSet()[desc.Id] == true then
		return
	end
	local equipped = Data.equippedKart()
	local owned = Data.ownedKartSet()
	local target: number? = nil
	for i, entry in S.roster do
		if entry.Id == equipped then
			target = i
			break
		elseif target == nil and owned[entry.Id] == true then
			target = i -- first owned kart, in case the equipped one is not in the roster
		end
	end
	if target and target ~= S.index then
		GarageNav.show(target)
	end
end

function GarageNav.setMode(m: string)
	resyncSkinPreview()
	-- The customise stage belongs to the tab it was opened on, so a tab switch leaves it. Carrying it
	-- across landed the rail on a BACK button pointing at the list that was already on screen (setMode
	-- resets the sub-mode too), so it read as a dead button.
	local leftCustomise = S.card.stage == "customise"
	S.card.stage = "browse"
	if m == "abilities" then
		focusOwnedKartForPreview()
	end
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
	-- card.bits (the level card) is NOT set here: refresh() owns it, because the answer depends on the
	-- sub-mode too and a tab switch is only half of that. Two writers is how it ended up showing over
	-- the paint strip.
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
	if leftCustomise then
		local pad = GarageFocus.pad()
		if pad then
			pad.camCF = GarageFocus.padCamCF(pad, false)
			GarageFocus.moveCamera()
		end
	end
	GarageNav.applyStageUI()
	GarageNav.rebuildChooser()
	GarageRefresh.refresh() -- repaints the top tabs too (GarageRefresh.styleTabs)
end

-- CHOOSER (bottom rail) — rebuilt for the active tab: kart tiles vs ability tiles, sharing kartTiles.
-- Which LIST the rail is showing. Ability skins are per-ability, so two abilities' skin strips are
-- different lists and must not inherit each other's offset.
local function railKey(): string
	if S.mode == "abilities" and S.subMode == "abilitySkins" then
		return "abilitySkins:" .. tostring(S.currentAbility())
	end
	return S.mode .. ":" .. S.subMode
end

-- Record the offset AS IT CHANGES rather than reading it back at rebuild time. Reading it at rebuild
-- was unreliable in both directions: rebuilds cascade (a stage change rebuilds, then the refresh it
-- triggers rebuilds again), and by the second one the engine has already clamped the position to 0
-- against the emptied canvas -- so the "remember" step overwrote the real offset with nothing.
local scrollWatch: RBXScriptConnection? = nil

local function watchRailScroll()
	if scrollWatch or not S.kartScroll then
		return
	end
	local scroll = S.kartScroll
	scrollWatch = scroll:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
		local x = scroll.CanvasPosition.X
		-- Zero is exactly what a rebuild clamps to, so it is never recorded; restoring 0 is the default
		-- anyway, which makes "scrolled back to the far left" the one state not worth remembering.
		-- Nor is anything the restore itself writes: its early frames are clamped against a canvas that
		-- is still growing, and recording those would grind the saved offset down toward the left edge
		-- a little more on every visit.
		if x > 0 and S.railKey and not S.railRestoring then
			S.railScroll[S.railKey] = x
		end
	end)
end

-- Put a list back where it was left. Two things have to be waited out: AutomaticCanvasSize.X only
-- recomputes once the new tiles have laid out (until then the position is clamped against a zero-wide
-- canvas), and staggerIn springs each tile up from small, so the canvas keeps GROWING for a few
-- frames after that. Writing once would land short against a canvas that was still half-built, so it
-- keeps re-applying until the canvas is wide enough to actually hold the offset.
local function restoreRailScroll(key: string)
	local want = S.railScroll[key]
	S.railKey = key
	S.railRestoring = nil
	if not (S.kartScroll and want and want > 0) then
		return
	end
	-- Claims the rail for the whole restore, not just the next reader: scrollToSelected runs at the end
	-- of every refresh(), and one navigation fires several — so a one-shot claim gets eaten by the
	-- first, and a later one springs the rail onto the selected tile instead.
	S.railRestoring = key
	task.spawn(function()
		for _ = 1, 45 do
			local scroll = S.kartScroll
			if not scroll or S.railKey ~= key then
				break
			end
			local canvas, window = scroll.AbsoluteCanvasSize.X, scroll.AbsoluteWindowSize.X
			if window > 0 and canvas > window then
				scroll.CanvasPosition = Vector2.new(math.clamp(want, 0, canvas - window), 0)
				if canvas - window >= want then
					break
				end
			end
			task.wait()
		end
		if S.railRestoring == key then
			S.railRestoring = nil
		end
	end)
end

local function clearChooser()
	if not S.kartScroll then
		return
	end
	-- No per-tile animation handles to stop here: tiles carry no running loops of their own.
	-- PaddingBefore/PaddingAfter are authored spacers, not tiles: destroying the tail one let the last
	-- kart sit flush against the clipped edge, half off screen.
	for _, c in S.kartScroll:GetChildren() do
		if c:IsA("GuiObject") and c.Name:sub(1, 7) ~= "Padding" then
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
	watchRailScroll() -- idempotent; the rail is bound once and outlives every rebuild
	local key = railKey()
	clearChooser()
	if S.mode == "abilities" then
		if S.subMode == "abilitySkins" then
			AbilitySkins.build(S.currentAbility(), GarageTiles.makeTile, function()
				GarageRefresh.styleTiles() -- selection-only: EQUIP/PREVIEW are the explicit buttons
				GarageRefresh.refresh()
				-- Same as the kart-skin strip: a locked tile lights whatever it would take to own it --
				-- the ability under it, or the skin. Nothing is lit when nothing is for sale.
				GarageRefresh.flashBuy()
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
	restoreRailScroll(key)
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
	-- StatsButtonHolder is deliberately NOT stage-gated: it opens the focused item's stat sheet, which
	-- is as much a reason to look at a kart you're deciding whether to buy as one you're painting.
	-- ButtonsHolder is NOT handled here either: it carries the SKINS slot, which the ability browser
	-- needs at any stage, so GarageRefresh.styleRailButtons owns its visibility on every refresh.
	-- The top mode bar is deliberately NOT stage-gated: reaching the ability browser used to mean
	-- entering customise first, which is the discoverability problem it exists to fix.
	GarageRefresh.updateStageButtons() -- CUSTOMISE only on owned karts; BACK in customise
end

-- Rail pick in customise: PAINT/SKINS are karts-mode sub-modes; ABILITIES swaps the ability browser in.
function GarageNav.enterSub(sub: string)
	resyncSkinPreview() -- an un-equipped preview must not survive the strip it was made on
	if sub == "abilities" then
		GarageNav.setMode("abilities")
		return
	end
	-- SKINS and SPRAYS are the doors INTO customise now rather than controls that live inside it, so
	-- entering a strip has to move the STAGE too. Without this the sub-mode changed while the stage sat
	-- on "browse", which is the state where the row shows both doors and no BACK — the strip opened
	-- underneath a row that still said you had not gone anywhere.
	--
	-- Handed to setStage rather than assigning the stage here, so the camera reframe and applyStageUI
	-- happen exactly once and in their own order. It calls straight back into this function with the
	-- sub we asked for, and the guard below is what stops the two recursing.
	if S.card.stage ~= "customise" then
		GarageNav.setStage("customise", sub)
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
		-- A wrap repaints COLOUR ROLES, and a model skin is a different body wearing its own art — it
		-- has none for a wrap to touch. So the sprays strip takes the skin off for the duration: you
		-- are shown the kart the paint will actually land on, rather than picking colours against a
		-- body that cannot wear them.
		--
		-- Nothing is equipped by this and nothing has to be restored by hand — resyncSkinPreview() at
		-- the top of this function puts the kart back into what it actually WEARS on the way out, and
		-- it already runs for every strip change. The same call is what stops the preview following you
		-- into the ability tab or out to the lobby.
		if sub == "paint" and S.selectedModelSkin ~= "Default" then
			S.selectedModelSkin = "Default"
			GarageFocus.replaceModelSkin("Default") -- model first: the paint recolours whatever body is on
			GarageFocus.replaceSkin(S.selectedSkin, true)
			GarageShowroom.applyFocusVisibility()
		end
		GarageNav.rebuildChooser()
		GarageRefresh.refresh()
	end
end

-- Switch stage: reframe the focused kart at the new distance (glide) and swap the chrome. Entering
-- customise lands on the sub-mode that fits the TAB you came from; leaving resets the sub-mode within
-- that same tab rather than dumping you back on KARTS.
-- `sub` is which strip to land on, for the case where entering customise was a request for a
-- PARTICULAR one (pressing SPRAYS). Absent, it falls back to the tab's own default below — which is
-- what CUSTOMIZE and the pad shortcut still want.
function GarageNav.setStage(name: string, sub: string?)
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
		-- enterSub("skins") force-switches the whole garage to the KARTS tab to honour the request — so
		-- entering customise from ABILITIES has to land on its own skins instead, or pressing Customize
		-- there would silently throw away the ability you were looking at.
		GarageNav.enterSub(sub or (if S.mode == "abilities" then "abilitySkins" else "skins"))
	else
		-- Reset the sub-mode inside the CURRENT tab (setMode always lands back on the tab's own list), so
		-- Back out of an ability's skins returns to the ability browser rather than to the karts.
		GarageNav.setMode(S.mode)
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
	kartTileLook = GarageRefresh.kartTileLook,
	onPickKart = GarageNav.show,
	onPickAbility = GarageNav.showAbility,
	onPickPaint = GarageActions.selectPaint,
	onPickModelSkin = GarageActions.selectModelSkin,
	onEquip = GarageActions.equipSelected,
	onCustomise = function()
		GarageNav.setStage("customise")
	end,
})

return GarageNav
