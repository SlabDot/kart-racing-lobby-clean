--!strict
--@title: ActionFeedController
--[[@description:
	Drives the authored Actions.ActionFeed line — caster headshot / VERB / victim headshot — from the
	server's ActionFeed broadcast. ONE line is on screen at a time: a new hit REPLACES the last rather
	than stacking, and the whole line wears the tier of what was cast (background, verb ramp, rim).
	An AoE arrives as one line per victim, and consecutive lines from the same cast play as a CHAIN —
	the plate stays put and only the hit replays, escalating.
	Visibility is the UI registry's job (match only); this only owns the line.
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

local ActionFeedController = {}

local HOLD = 2.6 -- how long a line owns the slot with nothing waiting behind it
-- A trade in a pack fight lands several hits inside a second; without a floor the newest one would
-- swap the slot before the last was read. Hits past QUEUED are dropped rather than shown late — the
-- feed is about what is happening now, and a backlog would narrate a fight that already ended. The
-- depth has to clear one AoE's worth of victims, since each of them is now its own line.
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

-- One cast now prints a line per victim, so victims 2..n have to read as a chain rather than as
-- unrelated hits: the row stays planted and only the impact replays, harder each time.
local CHAIN_PUNCH = { 1.22, 1.32, 1.42, 1.52 }

type Line = {
	casterId: number,
	casterName: string,
	victimId: number,
	victimName: string?,
	abilityId: string,
	skinId: string?,
}

local WHITE = Color3.new(1, 1, 1)

local row: any
local band: any -- the row's authored UIGradient, repainted to the cast's tier
local sweep: (() -> ())? -- gleam's now(): sweeps a light over the verb the moment it changes
local queue: { Line } = {}
local showing = false
local shownAt = 0
local holdToken = 0
local pumping = false
local castKey: string? -- the cast the line on screen belongs to, so a chain can be recognised
local chain = 0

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
-- whole line is the verb, and every line has a victim (the server only ever broadcasts landings).
local function paint(line: Line): string
	local cfg = AbilityConfigs.get(line.abilityId)
	-- A skinned cast reads as the skin ("TORNADO"), which is what the victim actually saw hit them.
	-- Its Icon is optional and documented to fall back to the parent ability's.
	local skin = if line.skinId then AbilitySkinConfig.skinById(line.abilityId, line.skinId) else nil

	row.Player1.Image = headshot(line.casterId)
	row.Player1.Action1.Text = line.casterName
	row.Player2.Image = headshot(line.victimId)
	row.Player2.Action1.Text = line.victimName or ""
	row.Action1.Text = string.upper(ActionFeed.verb(line.abilityId, line.skinId))

	-- The line wears the tier of what was actually cast — a skin carries its own, which is why this
	-- asks AbilitySkinConfig rather than the ability's shop tier. The BAND takes the same tier ramp the
	-- verb does, scrolling on the same shared clock, so the background and the word read as one piece
	-- of art rather than as a tinted plate with a gradient sitting on it. Only the ramp's Color is
	-- written: the authored Transparency is what fades the band out at both ends.
	local rarity = AbilitySkinConfig.rarityOf(line.abilityId, line.skinId)
	local ramp = RarityConfig.tierRamp(rarity)
	row.BackgroundColor3 = WHITE -- a UIGradient MULTIPLIES it, so the ramp only reads true over white
	band.Color = ramp.color
	UIAnim.cycle(band, ramp.cycle) -- re-registering swaps the palette; the first base is kept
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

local function hide()
	if not showing then
		return
	end
	showing = false
	castKey = nil
	UIAnim.fadeTree(row, 1, EXIT_TIME)
	UIAnim.popOut(row)
	UIAnim.springTo(row, { Rotation = EXIT_TILT }, KICK) -- tips away as it shrinks, instead of just going
end

-- The beat the whole line exists for: the ability icon spins into place while the victim's headshot
-- recoils and their name kicks. `step` is how many victims deep this cast is, and every channel of
-- the hit scales with it — a five-man wipe visibly builds instead of playing the same stamp five times.
local function impact(rarity: string, step: number)
	local icon = row.Action1.ItemIcon
	UIAnim.punch(icon, 1.4 + 0.06 * step) -- absolutely placed, so its kick can't reflow the line
	tiltIn(icon, ICON_SPIN, KICK)
	UIAnim.punch(row.Player2.Action1, CHAIN_PUNCH[math.min(step + 1, #CHAIN_PUNCH)])
	tiltIn(row.Player2, VICTIM_TILT, KICK)
	UIAnim.flash(row.Player2, RarityConfig.color(rarity))
	if sweep then
		sweep()
	end
end

local pump: () -> ()

local function show(line: Line)
	local key = `{line.casterId}!{line.abilityId}`
	local chained = showing and key == castKey
	chain = if chained then chain + 1 else 0
	castKey = key

	local rarity = paint(line)
	showing = true
	shownAt = os.clock()
	holdToken += 1
	local token = holdToken

	if chained then
		-- Same cast, next victim. Replaying the entrance would throw away the one thing the chain has
		-- to say — that this is still the SAME cast landing — so the plate only jolts.
		UIAnim.punch(row, 1.05)
	else
		UIAnim.popIn(row)
		UIAnim.fadeTree(row, 0, ENTER_TIME) -- move first, fade second: popIn stamps the fade generation
		UIAnim.flash(row, RarityConfig.color(rarity))
		tiltIn(row, ROW_TILT, SWING)
		tiltIn(row.Player1, CASTER_TILT, SWING)
		UIAnim.reseat(band, "Offset")
		band.Offset = Vector2.new(BAND_SWEEP, 0)
		UIAnim.springTo(band, { Offset = Vector2.zero }, SWING)
	end

	local step = chain
	task.delay(0.09, function()
		if token == holdToken and showing then
			impact(rarity, step)
		end
	end)

	task.delay(HOLD, function()
		if token ~= holdToken then
			return
		end
		if #queue > 0 then
			pump()
		else
			hide()
		end
	end)
end

function pump()
	local line = queue[1]
	if not line then
		return
	end
	local left = if showing then MIN_HOLD - (os.clock() - shownAt) else 0
	if left > 0 then
		if pumping then
			return
		end
		pumping = true
		task.delay(left, function()
			pumping = false
			pump()
		end)
		return
	end
	table.remove(queue, 1)
	show(line)
end

local function clear()
	table.clear(queue)
	holdToken += 1
	showing = false
	castKey = nil
	chain = 0
	row.Visible = false
	-- Springs survive a hidden frame: without this the next match's first line lands wearing whatever
	-- angle the last one was cut off at.
	for _, node in { row, row.Player1, row.Player2, row.Action1.ItemIcon } do
		UIAnim.reseat(node, "Rotation")
		node.Rotation = 0
	end
	UIAnim.fadeTree(row, 1, 0)
end

function ActionFeedController:Init()
	local feed = UI.wait("ActionFeed", 10) :: Frame?
	if not feed then
		warn("[ActionFeedController] Actions.ActionFeed missing; action feed disabled")
		return
	end
	HudScale.attach(feed)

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
	row = first:Clone()
	for _, mock in authored do
		mock:Destroy()
	end
	row.Visible = false
	row.Parent = feed
	UIAnim.fadeTree(row, 1, 0) -- captures the authored transparencies as the fade base while hidden

	-- Authored: it carries the band's edge fade. Only tolerated missing so a re-import that drops it
	-- costs the fade rather than the feed.
	band = row:FindFirstChildOfClass("UIGradient") or Instance.new("UIGradient")
	band.Parent = row

	-- The verb carries a tier ramp, so the arrival highlight has to pass OVER it rather than slide it.
	local _, now = UIAnim.gleam(row.Action1, { rotation = 20, band = 0.12, gap = 3.2 })
	sweep = now
end

function ActionFeedController:Start()
	if not row then
		return
	end
	-- Off the loader's Start barrier: OnClientEvent waits for a remote the server creates.
	task.spawn(function()
		Network.OnClientEvent(ActionFeed.EVENT):Connect(function(casterId, casterName, victimId, victimName, abilityId, skinId)
			-- No victim = nothing landed, and the feed is only ever about what a cast DID to someone.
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
	end)

	-- A match ends with a line still on screen; it would be the first thing the next one shows.
	Players.LocalPlayer:GetAttributeChangedSignal("MatchId"):Connect(clear)
end

return ActionFeedController
