--!strict
--@title: ShopGift
--[[@description:
	Gift mode for the fullscreen shop. The rail's gift button asks WHO first, and the page then becomes
	what you can send them: every Volts price goes (the server only takes Robux for a gift) and each buy
	prompts the gift instead of the purchase. One visit long -- closing the shop drops it.

	Bound by ExclusiveShopController; not a lifecycle module. Every shelf asks active()/to() while it
	paints and while it takes a press, so this owns the flag and nothing else owns a copy of it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)
local DisplayName = require(ReplicatedStorage.Scripts.DisplayName)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local IconBadge = require(SharedUI:WaitForChild("IconBadge"))
local GiftPickerController = require(script.Parent:WaitForChild("GiftPickerController"))

local ShopGift = {}

export type Recipient = { userId: number, name: string }

local BUTTON_MOTION = { hover = 1.1, press = 0.9, wobble = 7 }
local PICK_TITLE = "Send a gift"

local button: GuiButton? = nil
local banner: GuiObject? = nil
local bannerTitle: TextLabel? = nil
-- The rail's two authored opacities, handed over by the controller which measures them off the tabs:
-- this button is one of them and has to sit back the same amount when it is not the mode you are in.
local alphas = { resting = 0.5, selected = 0 }
local to: Recipient? = nil
local listeners: { () -> () } = {}

-- Two-state authored art, the same swap the category tabs use: the `Selected` gradient comes on and the
-- button steps forward. The fade base goes with it or UIAnim would restore the opacity it first saw.
local function paintButton()
	local btn = button
	if not btn then
		return
	end
	local on = to ~= nil
	local alpha = if on then alphas.selected else alphas.resting
	btn.BackgroundTransparency = alpha
	btn:SetAttribute("_uiFadeBaseBackgroundTransparency", alpha)
	local selected = btn:FindFirstChild("Selected")
	if selected and selected:IsA("UIGradient") then
		selected.Enabled = on
	end
end

local function paint()
	paintButton()
	if banner then
		(banner :: GuiObject).Visible = to ~= nil
	end
	local label = bannerTitle
	if label and to then
		label.Text = `Gifting {DisplayName.text((to :: Recipient).name)}!`
	end
end

local function setTo(value: Recipient?)
	local was = if to then to.userId else nil
	if was == (if value then value.userId else nil) then
		return
	end
	to = value
	paint()
	for _, fn in listeners do
		task.spawn(fn)
	end
end

function ShopGift.active(): boolean
	return to ~= nil
end

-- Who the page is shopping for, or nil when it is shopping for you. A shelf that finds someone here
-- must send rather than buy, whatever else it was going to do.
function ShopGift.to(): Recipient?
	return to
end

function ShopGift.reset()
	setTo(nil)
end

-- Every shelf repaints off this: what a card costs, and whether it can be pressed at all, both change
-- with the mode.
function ShopGift.onChange(fn: () -> ())
	table.insert(listeners, fn)
end

function ShopGift.bind(frame: GuiObject, tabAlphas: { resting: number, selected: number }?)
	if tabAlphas then
		alphas = tabAlphas
	end
	banner = frame:FindFirstChild("GiftMode") :: GuiObject?
	local title = banner and (banner :: Instance):FindFirstChild("Title")
	bannerTitle = if title and title:IsA("TextLabel") then title else nil
	if bannerTitle then
		DisplayName.fit(bannerTitle)
	end

	local rail = frame:FindFirstChild("Categories")
	local hit = rail and rail:FindFirstChild("GiftButton")
	if not (hit and hit:IsA("GuiButton")) then
		warn("[ShopGift] Categories.GiftButton missing; the shop can't start a gift")
		paint()
		return
	end
	button = hit :: GuiButton
	IconBadge.apply(hit:FindFirstChild("IconImage") :: any, IconConfig.GIFT, "🎁")
	UIAnim.bindButton(hit :: GuiButton, BUTTON_MOTION)
	;(hit :: GuiButton).Activated:Connect(function()
		UiSound.play(UiSound.TICK, 0.45, 1.6)
		if to then
			return setTo(nil)
		end
		GiftPickerController.Choose(PICK_TITLE, function(userId, name)
			setTo({ userId = userId, name = name })
		end)
	end)
	paint()
end

-- A gift is delivered to a PLAYER in this server, so the errand ends when they leave: staying in gift
-- mode would leave every buy on the page prompting a send the server can only refuse.
Players.PlayerRemoving:Connect(function(leaving)
	local target = to
	if not (target and target.userId == leaving.UserId) then
		return
	end
	setTo(nil)
	Notice.fail(NoticeConfig.fill(NoticeConfig.Say.GiftModeOff, { who = target.name }), { icon = IconConfig.GIFT })
end)

return ShopGift
