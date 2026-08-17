--!nonstrict
--@title: GarageUnlock
--[[@description:
	The garage's unlock payoff: the room drops to a spotlight, the locked silhouette burns off under a
	white flash, the stand flares to the item's tier and the podium spins back up through a shockwave
	while a card names what was won. HOW MUCH of that happens is the tier's business, not this file's --
	Cfg.UnlockTier decides per rarity (see there). Every ownership watcher routes through `claim`, which
	also owns the seen-sets that tell a PURCHASE from data that was already in the profile.
]]

local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local NoticeConfig = require(Config.NoticeConfig)
local Controllers = script:FindFirstAncestor("Controllers")
local AbilityConfigs = require(Shared.Abilities)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local AbilityShopConfig = require(Config.AbilityShopConfig)
local AbilitySkinConfig = require(Config.AbilitySkinConfig)
local KartShopConfig = require(Config.KartShopConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local RarityConfig = require(Config.RarityConfig)
local DataController = require(Controllers.DataController)
local AbilityCard = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityCard"))
local RarityPaint = require(Controllers:WaitForChild("Shared"):WaitForChild("RarityPaint"))
local AbilityIcon = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityIcon"))
local AbilityPreviews = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityPreviews"))
local HudScale = require(Controllers:WaitForChild("Shared"):WaitForChild("HudScale"))
local IconBadge = require(Controllers:WaitForChild("Shared"):WaitForChild("IconBadge"))
local Notice = require(Controllers:WaitForChild("Shared"):WaitForChild("Notice"))
local RewardNotice = require(Controllers:WaitForChild("Shared"):WaitForChild("RewardNotice"))
local RarityVfx = require(Controllers:WaitForChild("Shared"):WaitForChild("RarityVfx"))
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local GarageAudio = require(script.Parent:WaitForChild("GarageAudio"))
local GarageCamera = require(script.Parent:WaitForChild("GarageCamera"))
local GarageCoat = require(script.Parent:WaitForChild("GarageCoat"))
local GarageFocus = require(script.Parent:WaitForChild("GarageFocus"))
local GarageHud = require(script.Parent:WaitForChild("GarageHud"))
local GarageShowroom = require(script.Parent:WaitForChild("GarageShowroom"))
local GarageSpray = require(script.Parent:WaitForChild("GarageSpray"))
local S = require(script.Parent:WaitForChild("GarageState"))

local U = Cfg.Unlock
local Sp = Cfg.Spray

local GarageUnlock = {}

export type Item = {
	name: string,
	kind: string, -- the word under the name: Kart / Ability / Skin / Paint
	rarity: string?, -- nil for a paint, which has no tier -- `accent` carries its colour instead
	accent: Color3,
	burnLock: boolean?, -- does a baked silhouette have to be swapped out mid-flash?
	frameIn: boolean?, -- move the shot in on it (a kart bought from the browse stage)
	demo: string?, -- ability id to play once the card lands: for a kind with no world beat of its own
	image: string?, -- art for the card's Icon slot; nil hides it rather than leaving the authored art
	emoji: string?,
	-- The product IS paint: cans fly in and put it on the kart, and the repaint happens under their
	-- cloud. `skinId` is the wrap they wear; `kind` picks the hiss (see GarageAudio).
	-- `coat`: run the wet-paint band down the body as the jets land (GarageCoat). Wraps only — a model
	-- skin's reveal is a whole new body coming out from under a silhouette, which needs no help.
	spray: { kind: string, skinId: string?, coat: boolean? }?,
	reveal: (() -> ())?, -- the caller's re-place, run under the white
}

-- Latest-wins: a second unlock landing mid-sequence (a crate emptying) supersedes the first rather
-- than stacking two flashes on one stand.
local token = 0

-- A paint has no tier, so it plays as the floor of the ladder rather than as nothing.
local function tierOf(rarity: string?)
	return Cfg.UnlockTier[rarity or "Common"] or Cfg.UnlockTier.Common
end

-- ── seen-sets ───────────────────────────────────────────────────────────────
-- Which ids each owned-list held last time we looked. Snapshotted on open (prime), so the replication
-- that arrives WITH the garage never reads as a purchase; a field never primed answers "nothing new"
-- and primes instead, which is the same guarantee for a list that only appears later.

local FIELDS = {
	"OwnedKarts",
	"OwnedAbilities",
	"OwnedKartSkins",
	"OwnedKartModelSkins",
	"OwnedAbilitySkins",
}

-- The same lists as a CatalogKinds kind, which is the vocabulary every OTHER surface that describes an
-- item speaks -- the toasts here go through the shared composer so a skin unlocked in the garage and
-- the same skin bought from the shop say the same sentence.
local KIND_OF: { [string]: string } = {
	OwnedKarts = "Karts",
	OwnedAbilities = "Abilities",
	OwnedKartSkins = "Paints",
	OwnedKartModelSkins = "ModelSkins",
	OwnedAbilitySkins = "AbilitySkins",
}

local seen: { [string]: { [string]: boolean }? } = {}

-- Legacy rows are "<owner>:<id>" (see GarageData) — keyed on the id alone, or a migration would read
-- as every skin being unlocked at once.
local function setOf(list: any): { [string]: boolean }
	local out = {}
	if type(list) == "table" then
		for _, v in list do
			if type(v) == "string" then
				out[v:match("([^:]+)$") or v] = true
			end
		end
	end
	return out
end

function GarageUnlock.prime()
	for _, field in FIELDS do
		seen[field] = setOf(DataController:Get(field))
	end
end

local function fresh(field: string): { string }
	local now = setOf(DataController:Get(field))
	local before = seen[field]
	seen[field] = now
	if not before then
		return {}
	end
	local out = {}
	for id in now do
		if not before[id] then
			table.insert(out, id)
		end
	end
	return out
end

-- ── what was won ────────────────────────────────────────────────────────────

local function tiered(name: string, kind: string, rarity: string?, burnLock: boolean?): Item
	return {
		name = name,
		kind = kind,
		rarity = rarity,
		accent = RarityConfig.color(rarity),
		burnLock = burnLock,
	}
end

-- Remember the look the kart HAS, on the frame the jets open, so the sweep at the end of the charge
-- plays from there to the wrap that was bought.
--
-- It deliberately does NOT put the kart back to its equipped paint first. It used to: a wrap previews
-- in full colour on the podium whether or not you own it (`lockedFor` excludes wraps on purpose), so
-- the reveal had nothing to reveal, and the fix was to strip it. But every paint switch is now its own
-- spray (GarageFocus.sprayTo), so the colour already ARRIVED by being sprayed on when it was picked —
-- and a purchase that yanks the kart back to default to re-spray the same wrap reads as the garage
-- forgetting what you were looking at. Buying plays over what is there.
local function holdPaint()
	local kart = GarageFocus.kart()
	if kart then
		GarageCoat.hold(kart)
	end
end

-- nil for an id no config can name: a stale entry, or a kind this garage doesn't show. Nothing is
-- celebrated blind — a card reading "Unlocked: Kart9" is worse than no card.
local function describe(field: string, id: string): Item?
	if field == "OwnedKarts" then
		local desc = KartConfigs.descriptorOf(id)
		if not desc then
			return nil
		end
		local item = tiered(desc.Name, "Kart", desc.Rarity, true)
		-- Lazy: GarageRefresh reaches GarageUnlock back through GarageHud.
		local Refresh = require(script.Parent:WaitForChild("GarageRefresh"))
		item.image = Refresh.kartTileImage(desc)
		item.emoji = desc.Icon
		return item
	elseif field == "OwnedAbilities" then
		local desc = AbilityConfigs.get(id)
		if not desc then
			return nil
		end
		local item = tiered(desc.Name, "Ability", AbilityShopConfig.rarityOf(id))
		item.demo = id
		item.image = AbilityIcon.image(id)
		item.emoji = desc.Icon
		return item
	elseif field == "OwnedKartModelSkins" then
		local skin = KartSkinConfig.findSkin(id)
		if not skin then
			return nil
		end
		local item = tiered(skin.Name, "Kart Skin", skin.Rarity, true)
		item.image = skin.Icon
		item.spray = { kind = "skin" } -- the cans stay in their own livery: a model skin has no wrap colour
		return item
	elseif field == "OwnedAbilitySkins" then
		local skin, abilityId = AbilitySkinConfig.findSkin(id)
		if not skin then
			return nil
		end
		local item = tiered(skin.Name, "Ability Skin", AbilitySkinConfig.rarityOf(abilityId, id))
		item.demo = abilityId
		item.image = skin.Icon or AbilityIcon.image(abilityId)
		return item
	elseif field == "OwnedKartSkins" then
		local paint = KartShopConfig.skinById(id)
		-- A paint IS its colour, so the card wears the swatch where a tiered item wears its ramp.
		return paint
			and {
				name = paint.Name,
				kind = "Paint",
				accent = paint.Color,
				spray = { kind = "wrap", skinId = id, coat = true },
			}
	end
	return nil
end

-- ── the card + screen flash ─────────────────────────────────────────────────
-- LAYOUT LIVES IN STUDIO: StarterGui.KartsGarage.UnlockCard (Shine / Main{Title, Rule, Name, Icon})
-- and .UnlockFlash. Both are deliberately left OUT of the HUD's CarFrame (see GarageHud.build) so an
-- ability preview's clean-view can't fade the one thing that has to be read.
--
-- What CODE owns here is the data, never the design: the words, the tier colour on the Rule and on the
-- Title's + Shine's authored gradients, and the card's tier art — the same Main-fill / rim / Glow ramps
-- every other card in the game wears, painted through Shared/AbilityCard. Size, position, font, corner
-- radius and every gradient's ROTATION are all yours.

local card: Frame? = nil
local cardTitle: TextLabel? = nil
local cardName: TextLabel? = nil
local cardRule: Frame? = nil
local cardIcon: ImageLabel? = nil
local cardRuleRest: UDim2? = nil -- the authored width the rule grows back out to
local cardTierGradients: { UIGradient } = {}
local cardShine: (() -> ())? = nil
local flashFrame: Frame? = nil
local warnedMissing = false

local function resolveCard(): Frame?
	if card and card.Parent then
		return card
	end
	local screen = S.screen
	if not screen then
		return nil
	end
	-- Recursive: a re-import that tucks the card inside another frame should cost a lookup, not the
	-- whole payoff.
	local holder = screen:FindFirstChild("UnlockCard", true)
	local main = holder and holder:FindFirstChild("Main", true)
	if not (holder and holder:IsA("Frame") and main) then
		if not warnedMissing then
			warnedMissing = true
			warn("[KartShowcase] KartsGarage.UnlockCard is missing — unlocks play in the world with no card")
		end
		return nil
	end
	flashFrame = screen:FindFirstChild("UnlockFlash", true) :: Frame?
	cardTitle = main:FindFirstChild("Title", true) :: TextLabel?
	cardName = main:FindFirstChild("Name", true) :: TextLabel?
	cardRule = main:FindFirstChild("Rule", true) :: Frame?
	cardRuleRest = if cardRule then cardRule.Size else nil
	cardIcon = main:FindFirstChild("Icon", true) :: ImageLabel?
	-- The two surfaces that carry the tier: the headline and the sweep behind the card. Both ship a
	-- gradient drawn in gold, and only its COLOUR is rewritten per unlock.
	table.clear(cardTierGradients)
	for _, host in { cardTitle, holder:FindFirstChild("Shine", true) } do
		local gradient = host and host:FindFirstChildOfClass("UIGradient")
		if gradient then
			table.insert(cardTierGradients, gradient)
		end
	end
	holder.Visible = false
	HudScale.attach(holder, { min = 0.7, max = 1 })
	-- Pins every transparency in the tree at its authored value BEFORE anything hides it: captured
	-- later, from a card parked invisible, the base would read 1 and it could never fade back in.
	UIAnim.fadeTree(holder, 1, 0)
	card = holder
	return holder
end

local function screenFlash(alpha: number)
	if alpha <= 0 then
		return
	end
	resolveCard() -- the flash is bound alongside the card; this may be the first unlock of the session
	local white = flashFrame
	if not white then
		return
	end
	white.Visible = true
	white.BackgroundTransparency = 1 - alpha
	TweenService:Create(white, TweenInfo.new(0.34, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		BackgroundTransparency = 1,
	}):Play()
end

local function hideCard()
	if cardShine then
		cardShine()
		cardShine = nil
	end
	if flashFrame then
		flashFrame.BackgroundTransparency = 1
	end
	local c = card
	if c and c.Visible then
		UIAnim.fadeTree(c, 1, U.CARD_FADE, function()
			if c.Parent then
				c.Visible = false
			end
		end)
	end
end

local function showCard(item: Item, my: number, T)
	local c = resolveCard()
	if not c then
		return
	end
	-- One fact per label: the headline says WHAT KIND, the name says WHICH ONE. Both are TextScaled, so
	-- a line that also carried the tier shrank the name to unreadable -- and the tier is already on the
	-- headline's gradient, the card art and the rule.
	if cardTitle then
		cardTitle.Text = string.upper(`NEW {item.kind} UNLOCKED`)
	end
	if cardName then
		-- Left at its authored white on purpose: the name is the one line that reads the same for every
		-- item, and a gradient behind it would multiply anything written here anyway.
		cardName.Text = string.upper(item.name)
	end
	-- The card wears its TIER, exactly as the ability bar and the pickers do: body fill, rim and halo
	-- from the authored sheet, lit by the same shine. A paint has no tier and falls back to Common's
	-- art — its own colour re-hued into the same ramp shape is what it wears instead.
	if cardShine then
		cardShine()
	end
	local painted = AbilityCard.paint(c, item.rarity)
	-- The art's own extra tier gradients, on top of the three the card painter knows about. Not
	-- scrolled: UIAnim.shine below already owns every gradient in this list.
	for _, gradient in cardTierGradients do
		RarityPaint.ramp(gradient, item.rarity, { accent = item.accent, scroll = false, keepAngle = true })
		table.insert(painted, gradient)
	end
	cardShine = UIAnim.scroll(painted)
	-- Hidden rather than left alone when the item has no art: the slot ships with placeholder kart
	-- art, and IconBadge only ever paints over a slot, so an ability unlock would wear a kart.
	if cardIcon then
		if item.image then
			IconBadge.apply(cardIcon, item.image, item.emoji)
		else
			cardIcon.Visible = false
		end
	end
	local rest = cardRuleRest
	if cardRule and rest then
		cardRule.BackgroundColor3 = item.accent
		cardRule.Size = UDim2.new(UDim.new(0, 0), rest.Y)
	end
	c.Visible = true
	-- Motion first, fade second: a slideIn started after the fade cancels it and leaves the card
	-- parked invisible at the end of its travel.
	UIAnim.punch(c, 1.12)
	if cardTitle then
		UIAnim.slideIn(cardTitle, Vector2.new(0, -22), { skipFade = true, scale = 1.3 })
	end
	if cardName then
		UIAnim.slideIn(cardName, Vector2.new(0, 16), { skipFade = true, delay = 0.06 })
	end
	-- Grows back out to the width the design drew, so retuning the rule in Studio retunes the animation.
	if cardRule and rest then
		UIAnim.springTo(cardRule, { Size = rest }, { 0.7, 3.2 })
	end
	UIAnim.fadeTree(c, 0, 0.14)
	task.delay(T.hold, function()
		if token == my then
			hideCard()
		end
	end)
end

-- ── world beats ─────────────────────────────────────────────────────────────

-- The locked look is BAKED into the placed model (parts flattened, decals stripped), so it cannot be
-- faded off — only replaced. Driving its Highlight to white first is what the replacement hides
-- behind: the shape is still there, it just stops being a shadow.
local function chargeLock(model: Model?, dur: number)
	local hl = model and model:FindFirstChildOfClass("Highlight")
	if hl then
		TweenService:Create(hl, TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			FillColor = Color3.new(1, 1, 1),
			OutlineTransparency = 0.4,
		}):Play()
	end
end

-- ...and the white coming back off the model that replaced it. Its own Highlight, destroyed after, so
-- the kart's authored contour look is untouched. A sprayed item washes off in the PAINT's colour
-- instead: the kart comes out of the cloud still wet with what was just put on it.
local function washOff(model: Model?, tint: Color3?)
	if not (model and model.Parent) then
		return
	end
	local wet = tint or Color3.new(1, 1, 1)
	local hl = Instance.new("Highlight")
	hl.DepthMode = Enum.HighlightDepthMode.Occluded
	hl.FillColor = wet
	hl.FillTransparency = 0.25
	hl.OutlineColor = wet
	hl.OutlineTransparency = 0
	hl.Adornee = model
	hl.Parent = model
	TweenService:Create(hl, TweenInfo.new(U.WASH, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		FillTransparency = 1,
		OutlineTransparency = 1,
	}):Play()
	Debris:AddItem(hl, U.WASH + 0.2)
end

-- The top tiers stutter before they fire: two or three hits of white on the stand during the charge,
-- so a Legendary announces itself before anything is revealed. Nothing else in the garage strobes.
local function strobeStand(pad, T, my: number)
	for i = 1, T.strobe do
		task.delay(U.STROBE_GAP * (i - 1), function()
			if token == my then
				GarageShowroom.flashStand(pad, U.STROBE_GAP * 0.9)
			end
		end)
	end
end

local function tempPart(name: string, life: number): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanCollide, p.CanQuery, p.CanTouch = false, false, false
	p.Material = Enum.Material.Neon
	p.CastShadow = false
	p.Parent = Workspace
	Debris:AddItem(p, life)
	return p
end

-- Mythic's tell, borrowed from the stand lights: the burst cycles the wheel instead of wearing one
-- colour, so the top tier is a different KIND of light rather than more of the same.
local function burstColors(accent: Color3, rainbow: boolean?): ColorSequence
	if not rainbow then
		return ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.new(1, 1, 1)),
			ColorSequenceKeypoint.new(0.35, accent),
			ColorSequenceKeypoint.new(1, accent),
		})
	end
	local keys: { ColorSequenceKeypoint } = {}
	for i = 0, 4 do
		table.insert(keys, ColorSequenceKeypoint.new(i / 4, RarityConfig.rainbowColor(i * 0.6)))
	end
	return ColorSequence.new(keys)
end

local function burst(center: Vector3, accent: Color3, T, rarity: string?)
	-- The tier's AUTHORED stand effect, when the pack ships one. It was drawn around a stand the same
	-- size as these podiums, so it reads as art rather than as a generic shower, and everything below
	-- is the fallback for a tier with no rig (or a place missing Assets.RarityVFX entirely).
	if RarityVfx.play(CFrame.new(center), rarity, U.RISE + T.hold) then
		return
	end
	local root = tempPart("UnlockBurst", 3.5)
	root.Transparency = 1
	root.Size = Vector3.one
	root.CFrame = CFrame.new(center + Vector3.new(0, 2, 0))

	local att = Instance.new("Attachment")
	att.Parent = root
	local colors = burstColors(accent, T.rainbow)

	local sparks = Instance.new("ParticleEmitter")
	sparks.Color = colors
	sparks.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(0.7, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	sparks.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.55),
		NumberSequenceKeypoint.new(1, 0),
	})
	sparks.Lifetime = NumberRange.new(0.7, 1.4)
	sparks.Speed = NumberRange.new(14, 30)
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.Acceleration = Vector3.new(0, -32, 0)
	sparks.Drag = 2
	sparks.Rotation = NumberRange.new(0, 360)
	sparks.RotSpeed = NumberRange.new(-160, 160)
	sparks.LightEmission = 1
	sparks.Enabled = false
	sparks.Parent = att
	sparks:Emit(T.sparks)

	-- The tail. Slower, heavier and thrown WIDER than the sparks, so the moment settles over a couple
	-- of seconds instead of ending on the frame the flash does.
	if T.confetti > 0 then
		local confetti = sparks:Clone()
		confetti.Color = colors
		confetti.Size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.85),
			NumberSequenceKeypoint.new(0.8, 0.7),
			NumberSequenceKeypoint.new(1, 0),
		})
		confetti.Lifetime = NumberRange.new(1.8, 3)
		confetti.Speed = NumberRange.new(20, 42)
		confetti.Acceleration = Vector3.new(0, -18, 0)
		confetti.Drag = 3.5
		confetti.RotSpeed = NumberRange.new(-420, 420)
		confetti.LightEmission = 0.4
		confetti.Parent = att
		confetti:Emit(T.confetti)
	end

	-- Flat discs, not spheres: they read as the stand letting go of something rather than as an
	-- explosion, and they stay out of the kart they are meant to be presenting.
	for i = 1, T.rings do
		local hue = if T.rainbow then RarityConfig.rainbowColor(i * 0.45) else accent
		task.delay(U.RING_GAP * (i - 1), function()
			local ring = tempPart("UnlockRing", U.RING_TIME + 0.2)
			ring.Shape = Enum.PartType.Cylinder
			ring.Color = hue
			ring.Transparency = 0.25
			ring.Size = Vector3.new(0.4, 3, 3)
			ring.CFrame = CFrame.new(center + Vector3.new(0, 0.6 + (i - 1) * 0.9, 0)) * CFrame.Angles(0, 0, math.rad(90))
			TweenService:Create(ring, TweenInfo.new(U.RING_TIME, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), {
				Size = Vector3.new(0.15, U.RING_RADIUS, U.RING_RADIUS),
				Transparency = 1,
			}):Play()
		end)
	end

	-- The column. From Rare up only: it is the beat that says "look here", and a Common unlock that
	-- fires a pillar of light through the ceiling has nothing left to escalate to.
	if T.beam then
		local beam = tempPart("UnlockBeam", U.BEAM_TIME + 0.2)
		beam.Shape = Enum.PartType.Cylinder
		beam.Color = accent
		beam.Transparency = 0.35
		beam.Size = Vector3.new(U.BEAM_HEIGHT, 7, 7)
		beam.CFrame = CFrame.new(center + Vector3.new(0, U.BEAM_HEIGHT / 2, 0)) * CFrame.Angles(0, 0, math.rad(90))
		TweenService:Create(beam, TweenInfo.new(U.BEAM_TIME, Enum.EasingStyle.Quart, Enum.EasingDirection.Out), {
			Size = Vector3.new(U.BEAM_HEIGHT, 0.5, 0.5),
			Transparency = 1,
		}):Play()
	end
end

-- The lens, in two halves: a slow creep IN over the charge so the punch has somewhere to come from,
-- then a decaying shudder from the moment the flash lands. Borrowed from the ability-preview channel
-- (nothing else is running while an unlock plays) and released back to identity on the way out.
local function lens(my: number, T, charge: number)
	local t0 = os.clock()
	local total = charge + U.KICK_TIME
	local conn: RBXScriptConnection? = nil
	conn = RunService.RenderStepped:Connect(function()
		local t = os.clock() - t0
		if t >= total or token ~= my then
			if conn then
				conn:Disconnect()
			end
			if token == my then
				GarageCamera.setPreview(nil, nil)
			end
			return
		end
		if t < charge then
			local u = t / charge
			GarageCamera.setPreview(CFrame.new(0, 0, -U.CREEP * u * u), U.KICK_FOV * 0.35 * u)
		else
			local u = (t - charge) / U.KICK_TIME
			local decay = (1 - u) * (1 - u)
			GarageCamera.setPreview(CFrame.new(0, 0, T.kick * decay * math.cos(u * 22)), -U.KICK_FOV * decay)
		end
	end)
end

-- ── the sequence ────────────────────────────────────────────────────────────

-- Everything the payoff holds, released in one call: the card, the shine loop, the lens offset, the
-- blackout and any half-finished stand flash. Called on close, and by a superseding unlock.
function GarageUnlock.stop()
	token += 1
	hideCard()
	-- Unconditional: the payoff can be cut short between stowing the chrome and the beat that brings
	-- it back (the garage closing, a match revoking it), and a panel left parked off-screen is a garage
	-- with no buttons.
	GarageHud.stow(false)
	GarageCamera.setPreview(nil, nil)
	GarageSpray.stop()
	GarageCoat.stop() -- a garage closed mid-coat must not leave the kart lit
	GarageShowroom.clearFlash()
	GarageShowroom.spotlight(nil)
end

local function start(item: Item): boolean
	local pad = GarageFocus.pad()
	-- The reveal is the CALLER's re-place and must happen whether or not there is a stage to play it
	-- on: skipping it would leave a bought kart standing as its own silhouette until the next refresh.
	if not (pad and S.card.held) then
		if item.reveal then
			item.reveal()
		end
		return false
	end
	local T = tierOf(item.rarity)
	-- The tier's charge, floored so the chrome is always clear of the screen before the flash lands.
	-- Everything on the way in is timed off THIS, not off T.charge.
	local charge = math.max(T.charge, U.STOW_OUT)
	-- Paint takes as long as the cans take: the charge runs until their cloud is thick, because that is
	-- the frame the reveal repaints under. A tier's own charge is far too short for a can to fly in.
	if item.spray then
		charge = math.max(charge, GarageSpray.COAT_AT)
	end
	token += 1
	local my = token
	hideCard()
	-- The garage steps aside for its own payoff: the panels fly out over the charge, so the flash lands
	-- on the podium and nothing else. They come back ONCE, at the end of the whole beat (after the
	-- ability's preview, where there is one) — and stop() puts them back unconditionally, for the
	-- payoffs that never reach that beat.
	GarageHud.stow(true)
	GarageAudio.unlockCharge(item.rarity)
	GarageAudio.unlockWind(item.rarity, charge)
	-- The shot either TRAVELS or shudders, never both — together they read as the camera coming loose.
	local reframed = false
	if item.frameIn and S.card.stage ~= "customise" then
		pad.camCF = GarageFocus.padCamCF(pad, true)
		GarageFocus.moveCamera()
		reframed = true
	end
	if not reframed then
		lens(my, T, charge)
	end
	if T.blackout then
		GarageShowroom.spotlight(pad)
	end
	if item.burnLock then
		chargeLock(pad.kart, charge)
	end
	if item.spray then
		-- The hiss is the cans'. Without them (no template in the place, an empty pad) it still has to be
		-- heard, or the rattle the press played is left hanging with no answer.
		local sprayed = GarageSpray.play(pad, {
			color = item.accent,
			skinId = item.spray.skinId,
			kind = item.spray.kind,
			onCover = if item.spray.coat then holdPaint else nil,
		})
		if not sprayed then
			task.delay(Cfg.Spray.IN, function()
				if token == my then
					GarageAudio.hiss(item.spray.kind)
				end
			end)
		end
	end
	if T.strobe > 0 then
		strobeStand(pad, T, my)
	end
	task.delay(charge, function()
		if item.reveal then
			local ok, err = pcall(item.reveal)
			if not ok then
				warn(`[KartShowcase] unlock reveal failed: {err}`)
			end
		end
		if token ~= my or not S.card.held then
			return
		end
		-- Re-read the pad: the reveal above may have replaced the model standing on it.
		local live = GarageFocus.pad() or pad
		-- The wrap the reveal just applied, handed back out panel by panel from where the strip left the
		-- kart — so the paint is seen ARRIVING. The colour then settles over it once the wave is
		-- through. A wrap the sweep can't run on (a locked kart, a strip that never happened) falls
		-- back to the flat wash, which is all it ever had.
		-- Put the bought wrap on OURSELVES rather than trusting the reveal to have done it. On the Robux
		-- path the reveal ran before the beat even started (see play), so by now the only thing that has
		-- touched the kart is the strip — and a sweep that captured THAT would play the old paint onto
		-- the old paint and leave it there. Idempotent when the reveal did do it.
		if item.spray and item.spray.coat and item.spray.skinId then
			GarageFocus.replaceSkin(item.spray.skinId)
		end
		local coated = item.spray and item.spray.coat and GarageCoat.sweep(live.kart, Sp.WAVE)
		if coated then
			task.delay(Sp.WAVE, function()
				if token == my then
					GarageCoat.wet(live.kart, item.accent)
				end
			end)
		elseif item.burnLock or item.spray then
			washOff(live.kart, if item.spray then item.accent else nil)
		end
		GarageShowroom.flashStand(live, U.FLASH)
		-- NOT for a paint. The disc dropping and lifting is the podium PRESENTING something new — right
		-- for a kart or a body swap, wrong for a colour landing on the kart already standing there: the
		-- bob reads as the stand hiccupping under a car that never left it.
		-- A model skin still rises: that one IS a new body arriving.
		if not (item.spray and item.spray.coat) then
			GarageShowroom.triggerRise(live, U.RISE, nil, T.spin)
		end
		-- The turntable squares the item up to the camera for the top tiers instead of leaving it to
		-- drift past on its idle spin — you should be looking at the front of what you just won.
		if T.face then
			GarageShowroom.holdFacing(U.RISE + T.hold * 0.5, 0)
		end
		burst(live.center, item.accent, T, item.rarity)
		GarageAudio.unlocked(item.rarity)
		screenFlash(T.screenFlash)
		showCard(item, my, T)
		if T.blackout then
			task.delay(T.hold * 0.6, function()
				if token == my then
					GarageShowroom.releaseSpotlight()
				end
			end)
		end
		-- The chrome comes back ONCE, at the very end. An ability's payoff is the ability itself: nothing
		-- on the podium changed when it was bought, so as the card clears it plays its real preview (the
		-- same clip the PREVIEW button runs) and the panels stay away for it. Flying them back at the
		-- card and letting the preview's own clean-view hide them again was three moves where the moment
		-- only ever wanted one.
		local backAt = T.hold + U.CARD_FADE
		local function bringBack()
			if token == my then
				GarageHud.stow(false)
			end
		end
		if not item.demo then
			task.delay(backAt, bringBack)
			return
		end
		local kart = GarageFocus.kart()
		task.delay(backAt, function()
			if token ~= my or not S.card.held or S.mode ~= "abilities" then
				return bringBack() -- payoff cut short, and the chrome is still owed its return
			end
			local Actions = require(script.Parent:WaitForChild("GarageActions"))
			Actions.previewAbilityLocal(item.demo, true)
			-- Same length the preview times its own chrome restore against, so the panels land just
			-- after it rather than over the tail of the effect.
			local runtime = AbilityPreviews.duration(item.demo, AbilityPreviews.skinOf(kart, item.demo))
			task.delay(runtime + U.DEMO_TAIL, bringBack)
		end)
	end)
	return true
end

-- A Robux buy grants while Roblox's purchase prompt is still on screen, so the payoff played behind it
-- and was over by the time the prompt cleared. Only the SHOW waits for the prompt to clear.
--
-- The reveal does not wait: it is the caller's re-place, and the panel repaint that follows `claim`
-- runs immediately either way -- so holding it left the rail and the podium painting the pre-purchase
-- look (a bought skin still showing the default) for as long as the hold. It costs the swap-under-the-
-- flash that `burnLock` buys for a kart, which is no loss here: the player is looking at a purchase
-- prompt at that moment, so there is no surprise on screen to protect.
--
-- Deferred ONCE, never re-checked: a settle that renewed itself could hold the payoff forever.
function GarageUnlock.play(item: Item): boolean
	local settle = Monetization.promptSettle()
	if settle <= 0 then
		return start(item)
	end
	local reveal = item.reveal
	item.reveal = nil
	if reveal then
		local ok, err = pcall(reveal)
		if not ok then
			warn(`[KartShowcase] unlock reveal failed: {err}`)
		end
	end
	task.delay(settle, function()
		start(item)
	end)
	return true
end

-- The one door every ownership watcher comes through. `focusedId` is what that list currently has on
-- the podium (nil when the garage is looking at something else): only that one earns the payoff,
-- because a stand flaring for an item you cannot see says nothing about what you got. Returns whether
-- the payoff took ownership of `reveal` — false means the caller runs it now, as it always did.
function GarageUnlock.claim(field: string, focusedId: string?, reveal: (() -> ())?): boolean
	local gained = fresh(field)
	if #gained == 0 then
		return false
	end
	local kind = KIND_OF[field]
	local hero: Item? = nil
	for _, id in gained do
		local item = describe(field, id)
		if not item then
			continue
		end
		if id == focusedId and not hero then
			hero = item
			-- The payoff IS the announcement for this one, so it is claimed rather than toasted: the
			-- purchase that caused it raises its own toast off the same remote a beat later, and two
			-- systems that cannot see each other were saying the same thing twice.
			if kind then
				RewardNotice.claim(kind, id)
			end
		elseif kind then
			RewardNotice.one(kind, id)
		else
			Notice.ok(NoticeConfig.fill(NoticeConfig.Say.Unlocked, { name = item.name }), { icon = item.image })
		end
	end
	if not hero then
		return false
	end
	hero.reveal = reveal
	hero.frameIn = field == "OwnedKarts"
	return GarageUnlock.play(hero)
end

return GarageUnlock
