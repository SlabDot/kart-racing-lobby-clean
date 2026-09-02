--!strict
--@title: RankedQueueController
--[[@description:
	Drives the authored ranked QUEUE modal (StarterGui.Shared.ModalUI.RankedHolder): one tile per
	RankConfig.Queue row, the party rail beside them, and the rank strip along the bottom (current tier,
	next tier, the trophies between them, and the placements notice while the rank is still unknown).

	A tile queues its ranked mode through PlayMenuController, so ranked shares the Play menu's party
	rules, its commit cue and the one search banner. The ladder itself (tiers, prizes, leaderboard) is
	RankedController, which the Ranks button opens.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)
local MatchModes = require(ReplicatedStorage.Config.MatchModes)
local Format = require(ReplicatedStorage.Scripts.Format)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local DataController = require(Controllers:WaitForChild("DataController"))

local RankedQueueController = {}

local MENU_ID = "RankedQueue"
local PANEL_DROP = 34
local PANEL_SPRING = { 0.85, 5 }
-- A mode tile is 436x545 and fills its slot, and the grid's UIListLayout centres it -- so a hover
-- splits its growth above and below. Measured: 15px of clearance to the Rewards / Season / Leaderboard
-- row, and 1.045 spent 12.3 of it. Wide art moves less, same rule as the strip below.
local TILE_MOTION = { hover = 1.03, press = 0.98, lightDim = 0.42 }
-- The strip is full-bleed, so its own scale stays tiny; the reaction lives in the two badges and the
-- Shine plates authored over them.
local STRIP_MOTION = { hover = 1.015, press = 0.995, lightDim = 0.55 }
local BADGE_LEAN = 1.07
local DENY_CUE, DENY_VOL, DENY_PITCH = "Ability Denied", 0.35, 0.9

local panel: Frame?
local seasonLabel: TextLabel?
local rankStrip: Frame?
local currentCard: Frame?
local nextCard: Frame?
local requirements: Frame?
local requirementText: TextLabel?
local barFill: GuiObject?
local barSeated = false
local lockedStrip: Frame?
local barShineStop: (() -> ())? = nil
local shownTier: number? = nil

local function trophies(): number
	return tonumber(DataController:Get({ "Ranked", "Trophies" })) or 0
end

-- nil while ranked is open to us, else why it isn't. The server checks the same field; this is what
-- lets the panel say so before the press instead of after the refusal.
local function lockReason(): string?
	return RankConfig.lockReason(tonumber(DataController:Get("Level")) or 1)
end

local function lockLine(): string
	return NoticeConfig.fill(NoticeConfig.Say.RankedLevel, { level = RankConfig.Unlock.MinLevel })
end

-- THE RANK STRIP -------------------------------------------------------------

local function dressCard(card: Frame?, tier: RankConfig.Tier?)
	if not card then
		return
	end
	card.Visible = tier ~= nil
	if not tier then
		return
	end
	local icon = card:FindFirstChild("Icon")
	if icon and icon:IsA("ImageLabel") then
		RankConfig.dressBadge(icon, tier)
	end
	ShadowText.set(card:FindFirstChild("Title"), tier.label)
end

local function paint()
	local have = trophies()
	local tier, index = RankConfig.tierAt(have)
	local nextTier = RankConfig.Tiers[index + 1]

	dressCard(currentCard, tier)
	dressCard(nextCard, nextTier)
	-- A tier that changed while the panel was open is the one moment the badge has something to say.
	if shownTier and index ~= shownTier and currentCard then
		UIAnim.punch(currentCard, 1.14)
	end
	shownTier = index

	-- The top tier has nothing above it: the bar reads full and the count is the whole number rather
	-- than a fraction of a ceiling that is not there.
	local ceiling = if nextTier then nextTier.min else have
	local span = math.max(1, ceiling - tier.min)
	if barFill then
		UIAnim.fillBar(barFill, if nextTier then math.clamp((have - tier.min) / span, 0, 1) else 1, not barSeated)
		barSeated = true
	end
	ShadowText.set(
		requirementText,
		if nextTier then `{Format.comma(have)}/{Format.comma(ceiling)}` else Format.comma(have)
	)

	-- The locked strip says the ONE thing standing between the player and a ranked race, and the level
	-- is the only such thing. Placements are NOT a lock -- they are how the first ten races are paid --
	-- so they no longer take the bar away from a player who is allowed to queue right now.
	local locked = lockReason() ~= nil
	if lockedStrip then
		lockedStrip.Visible = locked
		ShadowText.set(lockedStrip:FindFirstChild("GamemodeText[Text]"), lockLine())
	elseif locked then
		-- The strip is optional art and this layout ships without one. Without a fallback the panel
		-- said NOTHING about being locked -- the bar simply vanished -- so the reason takes over the
		-- trophy readout, which is the only line in the strip that can carry it.
		ShadowText.set(requirementText, lockLine())
	end
	-- Locked and the progress readout are the same slot -- unless the readout IS where the reason is
	-- being written, in which case it has to stay up to be read.
	if requirements then
		requirements.Visible = not locked or lockedStrip == nil
	end
	local bar = if barFill then barFill.Parent else nil
	if bar and bar:IsA("GuiObject") then
		bar.Visible = not locked
	end
end

-- TILES ----------------------------------------------------------------------

local function labelOf(tile: Instance): string?
	local text = tile:FindFirstChild("GamemodeText[Text]", true)
	return if text and text:IsA("TextLabel") then text.Text else nil
end

-- By NAME first (the convention the Play menu's tiles follow), then by the label the art draws: these
-- three buttons ship as clones of one another, so a re-import can hand them all the same name.
local function tileFor(grid: Instance, short: string): GuiButton?
	local named = grid:FindFirstChild(short .. "Button")
	if named and named:IsA("GuiButton") then
		return named
	end
	for _, child in grid:GetChildren() do
		if child:IsA("GuiButton") and labelOf(child) == short then
			return child
		end
	end
	return nil
end

local function glowsOf(btn: GuiButton): { GuiObject }
	local out: { GuiObject } = {}
	local overlay = btn:FindFirstChild("Overlay")
	local glows = overlay and overlay:FindFirstChild("GlowsHolder")
	if glows then
		for _, glow in glows:GetDescendants() do
			if glow:IsA("ImageLabel") then
				table.insert(out, glow)
			end
		end
	end
	return out
end

local function press(modeId: string)
	if lockReason() then
		UiSound.play(DENY_CUE, DENY_VOL, DENY_PITCH)
		Notice.fail(lockLine(), { icon = IconConfig.LOCK })
		return
	end
	-- Lazy: PlayMenuController's Ranked tile opens this panel, so a top-level require is a cycle.
	-- Queueing through it is what gives ranked the party rules, the commit cue and the search banner.
	require(script.Parent.PlayMenuController).Queue(modeId)
	MenuManager.close(MENU_ID, true)
end

local function bindTiles(grid: Instance)
	for _, row in RankConfig.Queue do
		local btn = tileFor(grid, row.tile)
		if not btn then
			warn(`[RankedQueue] no tile for {row.tile}; that mode cannot be queued`)
			continue
		end
		if not MatchModes.byId(row.id) then
			warn(`[RankedQueue] {row.id} has no MatchModes row; the server will refuse it`)
		end
		local opts = table.clone(TILE_MOTION) :: any
		opts.lights = glowsOf(btn)
		UIAnim.bindButton(btn, opts)
		btn.Activated:Connect(function()
			press(row.id)
		end)
	end
end

-- OPEN / CLOSE ---------------------------------------------------------------

local function setOpen(on: boolean)
	local frame = panel
	if not frame then
		return
	end
	if on then
		paint()
		frame.Interactable = true
		UIAnim.riseIn(frame, PANEL_DROP, PANEL_SPRING)
		local gradient = if barFill then barFill:FindFirstChildOfClass("UIGradient") else nil
		if gradient and not barShineStop then
			barShineStop = UIAnim.shine({ gradient }, { amount = 0.22, period = 2.8 })
		end
		return
	end
	frame.Interactable = false
	if barShineStop then
		barShineStop()
		barShineStop = nil
	end
	UIAnim.sinkOut(frame, PANEL_DROP)
end

function RankedQueueController.Open()
	if panel then
		MenuManager.open(MENU_ID)
	end
end

function RankedQueueController:Init()
	if not RankConfig.Enabled then
		return -- ranked is dark; the Play menu tile says so and nothing here registers a menu
	end
	Players.LocalPlayer:WaitForChild("PlayerGui")
	local frame = UI.wait("RankedHolder", 10)
	if not (frame and frame:IsA("Frame")) then
		warn("[RankedQueue] ModalUI.RankedHolder missing; the ranked queue is disabled")
		return
	end
	panel = frame :: Frame
	frame.Visible = false

	local grid = frame:FindFirstChild("GamemodesHolder")
	if grid then
		bindTiles(grid)
	else
		warn("[RankedQueue] RankedHolder.GamemodesHolder missing; no mode can be queued")
	end

	local top = frame:FindFirstChild("Top")
	seasonLabel = (if top then top:FindFirstChild("Season") else nil) :: TextLabel?
	-- Renamed from `Bottom` when the strip got its own name; both are accepted, since this art has been
	-- re-authored under the code before.
	local bottom = frame:FindFirstChild("BottomRank") or frame:FindFirstChild("Bottom")
	if bottom and bottom:IsA("Frame") then
		rankStrip = bottom :: Frame
		currentCard = bottom:FindFirstChild("Current") :: Frame?
		nextCard = bottom:FindFirstChild("Next") :: Frame?
		requirements = bottom:FindFirstChild("Requirements") :: Frame?
		lockedStrip = bottom:FindFirstChild("Locked") :: Frame?
		requirementText = (if requirements then requirements:FindFirstChild("Requirement") else nil) :: TextLabel?
		local bar = bottom:FindFirstChild("Bar")
		barFill = (if bar then bar:FindFirstChild("Filler") else nil) :: GuiObject?
	end

	MenuManager.register(MENU_ID, {
		group = "panel",
		roots = { frame :: Instance },
		modal = true,
		freeze = false,
		label = "Ranked",
		setOpen = setOpen,
	})
end

function RankedQueueController:Start()
	local frame = panel
	if not frame then
		return
	end

	-- Written directly, not through ShadowText: this label carries the InfoButton as a CHILD, and a
	-- subtree write would stamp the season over the button's own glyph.
	if seasonLabel then
		seasonLabel.Text = `Season {RankConfig.Season}`
	end

	local exit = frame:FindFirstChild("ExitButton")
	if exit and exit:IsA("GuiButton") then
		UIAnim.bindButton(exit)
		exit.Activated:Connect(function()
			MenuManager.close(MENU_ID)
		end)
	end

	-- All three go to the ladder: it is the one screen that says what a tier is worth and who is on top.
	-- The strip naming your tier and the next one is the same trip as Rewards, so it is pressable too --
	-- full-bleed, since the art has no button on it, and moving less than a chip does because it is wide.
	local top = frame:FindFirstChild("Top")
	local ranks = if top then top:FindFirstChild("Ranks") else nil
	local strip = rankStrip
	local function toLadder(node: Instance?, motion: any)
		if not (node and node:IsA("GuiButton")) then
			return
		end
		UIAnim.bindButton(node, motion)
		node.Activated:Connect(function()
			MenuManager.close(MENU_ID, true)
			-- Lazy for the same cycle as press(): RankedController's Play button opens THIS panel.
			-- Back over there brings this one straight back, rather than dropping them in the lobby.
			require(script.Parent.RankedController).Open(function()
				RankedQueueController.Open()
			end)
		end)
	end
	toLadder(if ranks then ranks:FindFirstChild("Main") else nil, { target = ranks })
	toLadder(if seasonLabel then seasonLabel:FindFirstChild("InfoButton") else nil, nil)

	local stripHit = if strip then UIAnim.cardHit(strip) else nil
	local shines: { GuiObject } = {}
	for _, card in { currentCard, nextCard } do
		local shine = if card then card:FindFirstChild("Shine") else nil
		if shine and shine:IsA("GuiObject") then
			table.insert(shines, shine)
		end
	end
	local motion = table.clone(STRIP_MOTION) :: any
	motion.target = strip
	motion.lights = shines
	toLadder(stripHit, motion)
	if stripHit then
		-- Both badges lean in off the ONE hit target. GuiState rather than MouseEnter/Leave: the panel
		-- closes under the cursor every time a mode is queued, and a missed leave parks them leaning.
		local hit = stripHit
		hit:GetPropertyChangedSignal("GuiState"):Connect(function()
			local state = hit.GuiState
			local lean = state == Enum.GuiState.Hover or state == Enum.GuiState.Press
			for _, card in { currentCard, nextCard } do
				if card then
					UIAnim.scaleTo(card, if lean then BADGE_LEAN else 1)
				end
			end
		end)
	end

	-- Same screen, landing on its board page instead of the ladder.
	local board = if top then top:FindFirstChild("Leaderboard") else nil
	local boardHit = if board then board:FindFirstChild("Main") else nil
	if boardHit and boardHit:IsA("GuiButton") then
		UIAnim.bindButton(boardHit, { target = board :: GuiObject })
		boardHit.Activated:Connect(function()
			MenuManager.close(MENU_ID, true)
			-- ...and Back on the board brings this panel straight back, rather than dropping the player
			-- on the rewards ladder they never opened.
			require(script.Parent.RankedController).OpenBoard(function()
				RankedQueueController.Open()
			end)
		end)
	end

	DataController:OnReady(function()
		paint()
		DataController:OnChange("Ranked", paint)
		-- The level is half of what the strip reads, and it moves on any race, not just a ranked one.
		DataController:OnChange("Level", paint)
	end)
end

return RankedQueueController
