--!strict
--@title: ActionFeedController
--[[@description:
	Drives the authored Actions.ActionFeed lines — caster headshot / VERB / victim headshot — from the
	server's ActionFeed broadcast. Up to THREE lines stack at once, newest on top; a fourth recycles the
	oldest rather than growing down the screen. The whole line wears the tier of what was cast
	(background, verb ramp, rim). A cast and every landing it produces share one row, so an AoE and its
	own announcement read as one escalating event instead of filling the stack.
	Visibility is the UI registry's job (match only); this only owns the lines.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local ActionFeed = require(ReplicatedStorage.Scripts.ActionFeed)
local DisplayName = require(ReplicatedStorage.Scripts.DisplayName)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local AbilitySkinConfig = require(ReplicatedStorage.Config.AbilitySkinConfig)
local RarityConfig = require(ReplicatedStorage.Config.RarityConfig)

local Shared = script.Parent.Parent:WaitForChild("Shared")
local UI = require(Shared:WaitForChild("UI"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local HudScale = require(Shared:WaitForChild("HudScale"))
local RarityText = require(Shared:WaitForChild("RarityText"))
local RarityPaint = require(Shared:WaitForChild("RarityPaint"))

local ActionFeedController = {}

-- Three rows is the whole budget: the authored feed frame is sized for about that many, and a taller
-- stack stops being a glance and starts being a wall over the track.
local SLOTS = 3
local HOLD = 2.6 -- how long a line owns its row
-- A row can't be recycled before this, or a trade in a pack fight would swap a line out before it was
-- read. Hits past QUEUED are dropped rather than shown late — the feed is about what is happening now.
local MIN_HOLD = 0.55
local QUEUED = 6
local ENTER_TIME = 0.18
local EXIT_TIME = 0.22

-- Everything below the row moves by ROTATION rather than position or scale. The feed and the row are
-- both laid out by a UIListLayout, and Action1 is AutomaticSize.X — so a moved or resized child gets
-- overwritten or reflows the whole line, while Rotation never touches AbsoluteSize.
local SWING = { 0.42, 5.5 } -- the row landing square
local KICK = { 0.34, 9 } -- the hit itself: fast, loose enough to overshoot
local ROW_TILT = -7
local CASTER_TILT = -5
local VICTIM_TILT = 12
local ICON_SPIN = -26
local EXIT_TILT = 5
local BAND_SWEEP = -0.35 -- gradient offset the plate's light rushes in from

-- One cast prints its announcement and then a line per victim, all on ITS row: victims 2..n have to
-- read as a chain rather than as unrelated hits, so the row stays planted and only the impact
-- replays, harder each time.
local CHAIN_PUNCH = { 1.22, 1.32, 1.42, 1.52 }

type Line = {
	casterId: number,
	casterName: string,
	victimId: number, -- 0 = the victimless cast line ("<caster> SHIELDED")
	victimName: string?,
	abilityId: string,
	skinId: string?,
}

type Slot = {
	row: any,
	band: any, -- the row's authored UIGradient, repainted to the cast's tier
	sweep: (() -> ())?, -- gleam's now(): sweeps a light over the verb the moment it changes
	castKey: string?, -- the cast this row belongs to, so a chain can be recognised
	chain: number,
	busy: boolean,
	shownAt: number,
	token: number,
}

local WHITE = Color3.new(1, 1, 1)
-- A wreck has no ability behind it: a fixed red plate, the bomb's icon, and Mythic only for the red flash.
local WRECK_RED = Color3.fromRGB(235, 45, 45)
local WRECK_RARITY = "Mythic"
local WRECK_ICON_FROM = "TNTDrop"

local slots: { Slot } = {}
local queue: { Line } = {}
local seq = 0 -- newest row sorts first; LayoutOrder is the only ordering channel a list respects
local pumping = false

local function headshot(userId: number): string
	-- An AI racer owns a NEGATIVE id, but the account its name and face come from is stamped on its
	-- kart — so the feed shows the same person the scoreboard does. Still empty when it has none (a
	-- dry identity pool), which keeps the slot's footprint so the row doesn't reflow around it.
	local id = if userId > 0 then userId else DisplayName.avatarIdFor(MatchScene.findByOwner(userId))
	if id <= 0 then
		return ""
	end
	return `rbxthumb://type=AvatarHeadShot&id={id}&w=150&h=150`
end

-- An ability with no uploaded art leaves the slot empty, which reads as a broken line rather than as a
-- missing icon. The mark is always "?" — the line already spells the ability out, so the slot only has
-- to say "no art for this one".
local function paintMissing(icon: ImageLabel, image: string?)
	local existing = icon:FindFirstChild("MissingIcon")
	if image and image ~= "" then
		if existing then
			existing:Destroy()
		end
		return
	end
	if existing then
		return
	end
	local label = Instance.new("TextLabel")
	label.Name = "MissingIcon"
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.GothamBlack
	label.TextScaled = true
	label.Text = "?"
	label.TextColor3 = Color3.new(1, 1, 1)
	label.ZIndex = icon.ZIndex
	label.Parent = icon
end

-- There is no ability-name slot in this design — the icon behind the word IS the ability — so the
-- whole line is the verb. A cast line has no victim, and leaves that headshot blank rather than
-- pointing the sentence at nobody.
local function paint(slot: Slot, line: Line): string
	local row = slot.row
	local cfg = AbilityConfigs.get(line.abilityId)
	-- A skinned cast reads as the skin ("TORNADO"), which is what the victim actually saw hit them.
	-- Its Icon is optional and documented to fall back to the parent ability's.
	local skin = if line.skinId then AbilitySkinConfig.skinById(line.abilityId, line.skinId) else nil
	local isCast = line.victimId == 0

	row.Player1.Image = headshot(line.casterId)
	row.Player1.Action1.Text = line.casterName
	-- Hidden rather than blanked: the row's UIListLayout skips an invisible child, so a cast line
	-- centres on caster + verb instead of leaving a headshot-shaped hole where nobody was hit.
	row.Player2.Visible = not isCast
	row.Player2.Image = if isCast then "" else headshot(line.victimId)
	row.Player2.Action1.Text = if isCast then "" else (line.victimName or "")
	local verb = if isCast
		then ActionFeed.castVerb(line.abilityId, line.skinId) or (skin and skin.Name) or (cfg and cfg.Name) or line.abilityId
		else ActionFeed.verb(line.abilityId, line.skinId)
	row.Action1.Text = string.upper(verb)

	if ActionFeed.isWreck(line.abilityId) then
		RarityPaint.ramp(slot.band, nil, { accent = WRECK_RED, keepAngle = true })
		row.BackgroundColor3 = WHITE
		RarityText.tint(row.Action1, WRECK_RED)
		local bomb = AbilityConfigs.get(WRECK_ICON_FROM)
		local wreckIcon = row.Action1.ItemIcon
		wreckIcon.Image = if bomb and bomb.Image then bomb.Image else ""
		paintMissing(wreckIcon, wreckIcon.Image)
		return WRECK_RARITY
	end

	-- The line wears the tier of what was actually cast — a skin carries its own, which is why this
	-- asks AbilitySkinConfig rather than the ability's shop tier. The BAND takes the same tier ramp the
	-- verb does, scrolling on the same shared clock, so the background and the word read as one piece
	-- of art rather than as a tinted plate with a gradient sitting on it. Only the ramp's Color is
	-- written: the authored Transparency is what fades the band out at both ends.
	local rarity = AbilitySkinConfig.rarityOf(line.abilityId, line.skinId)
	-- keepAngle: the band's own rake is what carries its edge fade, and the sheet ships every ramp flat.
	RarityPaint.ramp(slot.band, rarity, { keepAngle = true })
	row.BackgroundColor3 = WHITE -- a UIGradient MULTIPLIES it, so the ramp only reads true over white
	RarityText.paint(row.Action1, rarity)

	local icon = row.Action1.ItemIcon
	local image = (skin and skin.Icon) or (cfg and cfg.Image)
	icon.Image = image or ""
	paintMissing(icon, image)
	return rarity
end

-- Swing a node in from `from` degrees off square. Reseated first: spr remembers where it last drove
-- the property, and a re-entrance that starts by writing Rotation by hand would otherwise snap back
-- to the old spring's idea of "now" on the first frame.
local function tiltIn(node: GuiObject, from: number, preset: { number })
	UIAnim.reseat(node, "Rotation")
	node.Rotation = from
	UIAnim.springTo(node, { Rotation = 0 }, preset)
end

local function hide(slot: Slot)
	if not slot.busy then
		return
	end
	slot.busy = false
	slot.castKey = nil
	UIAnim.fadeTree(slot.row, 1, EXIT_TIME)
	UIAnim.popOut(slot.row)
	UIAnim.springTo(slot.row, { Rotation = EXIT_TILT }, KICK) -- tips away as it shrinks, instead of just going
end

-- The beat the whole line exists for: the ability icon spins into place while the victim's headshot
-- recoils and their name kicks. `step` is how many victims deep this cast is, and every channel of
-- the hit scales with it — a five-man wipe visibly builds instead of playing the same stamp five times.
-- A cast line has no victim to recoil, so it gets the icon half only.
local function impact(slot: Slot, rarity: string, step: number, isCast: boolean)
	local row = slot.row
	local icon = row.Action1.ItemIcon
	UIAnim.punch(icon, 1.4 + 0.06 * step) -- absolutely placed, so its kick can't reflow the line
	tiltIn(icon, ICON_SPIN, KICK)
	if not isCast then
		UIAnim.punch(row.Player2.Action1, CHAIN_PUNCH[math.min(step + 1, #CHAIN_PUNCH)])
		tiltIn(row.Player2, VICTIM_TILT, KICK)
		UIAnim.flash(row.Player2, RarityConfig.color(rarity))
	end
	if slot.sweep then
		slot.sweep()
	end
end

local pump: () -> ()

local function show(slot: Slot, line: Line)
	local key = `{line.casterId}!{line.abilityId}`
	local chained = slot.busy and key == slot.castKey
	slot.chain = if chained then slot.chain + 1 else 0
	slot.castKey = key

	local rarity = paint(slot, line)
	slot.busy = true
	slot.shownAt = os.clock()
	slot.token += 1
	local token = slot.token

	if chained then
		-- Same cast, next victim. Replaying the entrance would throw away the one thing the chain has
		-- to say — that this is still the SAME cast landing — so the plate only jolts.
		UIAnim.punch(slot.row, 1.05)
	else
		seq += 1
		slot.row.LayoutOrder = -seq -- newest on top
		UIAnim.popIn(slot.row)
		UIAnim.fadeTree(slot.row, 0, ENTER_TIME) -- move first, fade second: popIn stamps the fade generation
		UIAnim.flash(slot.row, RarityConfig.color(rarity))
		tiltIn(slot.row, ROW_TILT, SWING)
		tiltIn(slot.row.Player1, CASTER_TILT, SWING)
		UIAnim.reseat(slot.band, "Offset")
		slot.band.Offset = Vector2.new(BAND_SWEEP, 0)
		UIAnim.springTo(slot.band, { Offset = Vector2.zero }, SWING)
	end

	local step = slot.chain
	local isCast = line.victimId == 0
	task.delay(0.09, function()
		if token == slot.token and slot.busy then
			impact(slot, rarity, step, isCast)
		end
	end)

	task.delay(HOLD, function()
		if token ~= slot.token then
			return
		end
		hide(slot)
		pump()
	end)
end

-- A cast keeps ITS row for as long as it is on screen: the announcement, then each victim it catches,
-- all land on the same line. Otherwise one AoE would own all three rows and nothing else could be seen.
local function slotFor(line: Line): Slot?
	local key = `{line.casterId}!{line.abilityId}`
	local free: Slot? = nil
	local oldest: Slot? = nil
	for _, slot in slots do
		if slot.busy and slot.castKey == key then
			return slot -- the chain wins over an empty row: this cast already has a line
		end
		if not slot.busy then
			free = free or slot
		elseif not oldest or slot.shownAt < (oldest :: Slot).shownAt then
			oldest = slot
		end
	end
	if free then
		return free
	end
	if oldest and os.clock() - oldest.shownAt >= MIN_HOLD then
		return oldest
	end
	return nil
end

function pump()
	while true do
		local line = queue[1]
		if not line then
			return
		end
		local slot = slotFor(line)
		if not slot then
			if pumping then
				return
			end
			pumping = true
			-- Nothing is old enough to recycle yet; the oldest row is what unblocks the queue.
			local wait = MIN_HOLD
			for _, s in slots do
				wait = math.min(wait, MIN_HOLD - (os.clock() - s.shownAt))
			end
			task.delay(math.max(wait, 0.05), function()
				pumping = false
				pump()
			end)
			return
		end
		table.remove(queue, 1)
		show(slot, line)
	end
end

local function clear()
	table.clear(queue)
	for _, slot in slots do
		slot.token += 1
		slot.busy = false
		slot.castKey = nil
		slot.chain = 0
		slot.row.Visible = false
		-- Springs survive a hidden frame: without this the next match's first line lands wearing whatever
		-- angle the last one was cut off at.
		for _, node in { slot.row, slot.row.Player1, slot.row.Player2, slot.row.Action1.ItemIcon } do
			UIAnim.reseat(node, "Rotation")
			node.Rotation = 0
		end
		UIAnim.fadeTree(slot.row, 1, 0)
	end
end

function ActionFeedController:Init()
	local feed = UI.wait("ActionFeed", 10) :: Frame?
	if not feed then
		warn("[ActionFeedController] Actions.ActionFeed missing; action feed disabled")
		return
	end
	-- Three stacked lines of two headshots and a verb, read at a glance while driving: on a phone the
	-- authored fraction of the screen is too small to take in before the row recycles.
	HudScale.attach(feed, { touch = 1.4 })

	-- The authored frame ships mock lines, one per rarity; the first is the template and the rest are
	-- dropped, so the tier art is repainted per line rather than inherited from whichever came first.
	local authored: { Frame } = {}
	for _, child in feed:GetChildren() do
		if child:IsA("Frame") then
			table.insert(authored, child)
		end
	end
	local first = authored[1]
	if not first then
		warn("[ActionFeedController] no row template in ActionFeed; action feed disabled")
		return
	end
	local template = first:Clone()
	for _, mock in authored do
		mock:Destroy()
	end

	for i = 1, SLOTS do
		local row: any = template:Clone()
		row.Name = `Line{i}`
		row.Visible = false
		row.Parent = feed
		UIAnim.fadeTree(row, 1, 0) -- captures the authored transparencies as the fade base while hidden

		-- Authored: it carries the band's edge fade. Only tolerated missing so a re-import that drops it
		-- costs the fade rather than the feed.
		local band = row:FindFirstChildOfClass("UIGradient") or Instance.new("UIGradient")
		band.Parent = row

		-- The verb carries a tier ramp, so the arrival highlight has to pass OVER it rather than slide it.
		local _, now = UIAnim.gleam(row.Action1, { rotation = 20, band = 0.12, gap = 3.2 })

		table.insert(slots, {
			row = row,
			band = band,
			sweep = now,
			castKey = nil,
			chain = 0,
			busy = false,
			shownAt = 0,
			token = 0,
		})
	end
	template:Destroy()
end

function ActionFeedController:Start()
	if #slots == 0 then
		return
	end
	Network.onClient(ActionFeed.EVENT, function(casterId, casterName, victimId, victimName, abilityId, skinId)
		if type(casterId) ~= "number" or type(victimId) ~= "number" or type(abilityId) ~= "string" then
			return
		end
		table.insert(queue, {
			casterId = casterId,
			casterName = tostring(casterName),
			victimId = victimId,
			victimName = if type(victimName) == "string" then victimName else nil,
			abilityId = abilityId,
			skinId = if type(skinId) == "string" then skinId else nil,
		})
		while #queue > QUEUED do
			table.remove(queue, 1)
		end
		pump()
	end)

	-- A match ends with lines still on screen; they would be the first thing the next one shows.
	Players.LocalPlayer:GetAttributeChangedSignal("MatchId"):Connect(clear)
end

return ActionFeedController
