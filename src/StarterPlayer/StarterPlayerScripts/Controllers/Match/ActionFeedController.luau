--!strict
--@title: ActionFeedController
--[[@description:
	Drives the authored Actions.ActionFeed rows — "<caster> <verb> <victim> with <ABILITY>" — from
	the server's ActionFeed broadcast, so everyone racing in the match sees who hit whom with what.
	The authored frame ships three mock rows, one per rarity; the first is taken as the row template
	and the rest are dropped, so the verb + ability gradients are repainted per line rather than
	inherited from whichever mock happened to be first.
	Visibility is the UI registry's job (match only); this only owns the rows.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local ActionFeed = require(ReplicatedStorage.Scripts.ActionFeed)
local DisplayName = require(ReplicatedStorage.Scripts.DisplayName)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local AbilitySkinConfig = require(ReplicatedStorage.Config.AbilitySkinConfig)

local Shared = script.Parent.Parent:WaitForChild("Shared")
local UI = require(Shared:WaitForChild("UI"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local HudScale = require(Shared:WaitForChild("HudScale"))
local RarityText = require(Shared:WaitForChild("RarityText"))

local ActionFeedController = {}

-- The authored frame is sized for 3 rows; it doesn't clip, so the stack is allowed to run past it and
-- the extra rows recede instead — each step down the list sits a little further into the background.
local MAX_ROWS = 6
local FADE_PER_ROW = 0.15
local FADE_FLOOR = 0.65 -- never so faint the oldest line can't be read
local ROW_LIFETIME = 6
local ENTER_TIME = 0.2
local EXIT_TIME = 0.3

local feed: Frame?
local template: Frame?
local rows: { Frame } = {} -- newest first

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

-- An ability with no uploaded art left the slot empty, which reads as a broken row rather than as a
-- missing icon. Same trick as the picker's tiles (GridSelector.paintIcon), but the mark is always "?"
-- — the line already spells the ability out, so the slot only has to say "no art for this one".
local function paintMissing(icon: ImageLabel, image: string?)
	if image and image ~= "" then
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

local function retire(row: Frame)
	local at = table.find(rows, row)
	if at then
		table.remove(rows, at)
	end
	if not row.Parent then
		return
	end
	row.LayoutOrder = MAX_ROWS + 1 -- sink out of the live stack while it fades, not into it
	UIAnim.fadeTree(row, 1, EXIT_TIME, function()
		row:Destroy()
	end)
end

local function restack()
	for i, row in rows do
		row.LayoutOrder = i -- newest first, and the list layout sorts on it
		UIAnim.fadeTree(row, math.min((i - 1) * FADE_PER_ROW, FADE_FLOOR), ENTER_TIME)
	end
end

-- victimId nil = a cast line: "<caster> used <ABILITY>". The authored row carries the victim half as
-- laid-out siblings, so hiding them lets the UIListLayout close the gap (it skips invisible items);
-- Username2 has to go too — it sits in the Names folder, absolutely placed, so nothing reflows it.
local function addRow(
	casterId: number,
	casterName: string,
	victimId: number?,
	victimName: string?,
	abilityId: string,
	skinId: string?
)
	local parent, tpl = feed, template
	if not parent or not tpl then
		return
	end
	local cfg = AbilityConfigs.get(abilityId)
	-- A skinned cast reads as the skin ("TORNADO"), which is what the victim actually saw hit them.
	-- Its Icon is optional and documented to fall back to the parent ability's.
	local skin = if skinId then AbilitySkinConfig.skinById(abilityId, skinId) else nil

	local row: any = tpl:Clone() -- authored children (Player1/Action1/Names/…) aren't in the Frame type
	row.Player1.Image = headshot(casterId)
	row.Names.Username.Text = casterName
	row.Action1.Text = if victimId then ActionFeed.verb(abilityId, skinId) else "used"
	if victimId then
		row.Player2.Image = headshot(victimId)
		row.Names.Username2.Text = victimName or ""
	else
		row.Player2.Visible = false
		row.Connector.Visible = false
		row.Names.Username2.Visible = false
	end
	row.Item.Text = string.upper(if skin then skin.Name elseif cfg then cfg.Name else abilityId)

	-- The verb and the ability wear the tier of what was actually cast — a skin carries its own, which
	-- is why this asks AbilitySkinConfig rather than the ability's shop tier.
	local rarity = AbilitySkinConfig.rarityOf(abilityId, skinId)
	RarityText.paint(row.Action1, rarity)
	RarityText.paint(row.Item, rarity)

	local icon = row.Item.ItemIcon
	local image = (skin and skin.Icon) or (cfg and cfg.Image)
	icon.Image = image or ""
	icon.Visible = true
	paintMissing(icon, image)

	table.insert(rows, 1, row)
	row.Visible = true
	row.Parent = parent

	UIAnim.fadeTree(row, 1, 0) -- hide before the first frame, then let restack fade it up to solid
	restack()
	UIAnim.punch(row, 1.06)

	while #rows > MAX_ROWS do
		retire(rows[#rows])
	end
	task.delay(ROW_LIFETIME, function()
		retire(row)
	end)
end

function ActionFeedController:Init()
	local found = UI.wait("ActionFeed", 10) :: Frame?
	if not found then
		warn("[ActionFeedController] Actions.ActionFeed missing; action feed disabled")
		return
	end
	feed = found
	HudScale.attach(found)

	local authored: { Frame } = {}
	for _, child in found:GetChildren() do
		if child:IsA("Frame") then
			table.insert(authored, child)
		end
	end
	local first = authored[1]
	if not first then
		feed = nil
		warn("[ActionFeedController] no row template in ActionFeed; action feed disabled")
		return
	end
	template = first:Clone()
	for _, row in authored do
		row:Destroy() -- authored rows are mock content; the feed starts empty
	end
end

function ActionFeedController:Start()
	if not feed then
		return
	end
	-- Off the loader's Start barrier: OnClientEvent waits for a remote the server creates.
	task.spawn(function()
		Network.OnClientEvent(ActionFeed.EVENT):Connect(function(casterId, casterName, victimId, victimName, abilityId, skinId)
			if type(casterId) ~= "number" or type(abilityId) ~= "string" then
				return
			end
			addRow(
				casterId,
				tostring(casterName),
				if type(victimId) == "number" then victimId else nil,
				if type(victimName) == "string" then victimName else nil,
				abilityId,
				if type(skinId) == "string" then skinId else nil
			)
		end)
	end)

	-- A match ends with rows still on screen; they would be the first thing the next one shows.
	Players.LocalPlayer:GetAttributeChangedSignal("MatchId"):Connect(function()
		for i = #rows, 1, -1 do
			rows[i]:Destroy()
		end
		table.clear(rows)
	end)
end

return ActionFeedController
