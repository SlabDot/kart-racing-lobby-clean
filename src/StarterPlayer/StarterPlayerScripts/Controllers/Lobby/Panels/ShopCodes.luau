--!strict
--@title: ShopCodes
--[[@description:
	The shop's Codes section (LobbyUI.Shop.Main.Codes): the input box and the Claim button. Its own
	module rather than more of ExclusiveShopController, which is already at its length budget and is
	about the PAGE, not about any one section on it.

	The server owns every decision (CodeService.redeem). This types, asks, and reacts -- it never
	decides whether a code is good, and it deliberately does not keep a client-side list of codes to
	check against, because that list would be readable by anyone with a decompiler.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local CodeConfig = require(ReplicatedStorage.Config.CodeConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local Money = require(SharedUI:WaitForChild("Money"))
local ShopAudio = require(script.Parent:WaitForChild("ShopAudio"))

local ShopCodes = {}

local GOOD = Color3.fromRGB(96, 230, 128)
local BAD = Color3.fromRGB(255, 96, 96)
local FLASH_TIME = 0.5
local FLASH_HOLD = 0.45

local busy = false
local box: TextBox? = nil
local claim: GuiButton? = nil
local stroke: UIStroke? = nil
local strokeRest: Color3? = nil

-- The authored box is TextBox.TextBox with the stroke on TextBox.Background.OuterStroke, so neither is
-- found by walking one level. Resolved by name against the section rather than by path, so re-nesting
-- the art in Studio doesn't silently unbind it.
local function findFirst(root: Instance, name: string, class: string): any?
	for _, d in root:GetDescendants() do
		if d.Name == name and d:IsA(class) then
			return d
		end
	end
	return nil
end

local flashToken = 0

local function flashStroke(colour: Color3)
	local s = stroke
	if not s then
		return
	end
	strokeRest = strokeRest or s.Color
	flashToken += 1
	local token = flashToken
	s.Color = colour
	task.delay(FLASH_HOLD, function()
		if flashToken == token and stroke == s then
			TweenService:Create(s, TweenInfo.new(FLASH_TIME), { Color = strokeRest }):Play()
		end
	end)
end

-- Feedback lands in TWO places on purpose: the toast is the answer you read, the box is the thing you
-- were looking at. Only the toast carries the reason -- the box just says yes or no.
local function answer(result: any)
	if result.ok then
		flashStroke(GOOD)
		local won = {}
		if (result.volts or 0) > 0 then
			table.insert(won, Money.volts(result.volts))
		end
		if (result.given or 0) > 0 then
			table.insert(won, `{result.given} item(s)`)
		end
		Notice.ok(if #won > 0
			then NoticeConfig.fill(NoticeConfig.Say.CodeRedeemedFor, { what = table.concat(won, " + ") })
			else NoticeConfig.Text.CodeRedeemed, { icon = IconConfig.GIFT })
		ShopAudio.redeemed()
		if box then
			box.Text = ""
		end
		if claim then
			UIAnim.punch(claim, 1.16)
		end
	else
		flashStroke(BAD)
		ShopAudio.denied()
		Notice.fail(result.reason or NoticeConfig.Text.CodeFailed, { icon = IconConfig.GIFT })
	end
end

local function submit()
	local input = box and box.Text or ""
	if busy or CodeConfig.normalise(input) == "" then
		if not busy then
			flashStroke(BAD) -- an empty box is a miss, not a request worth a round trip
		end
		return
	end
	busy = true
	if claim then
		UIAnim.scaleTo(claim, 0.96)
	end

	task.spawn(function()
		local ok, result = pcall(function()
			return Network:InvokeServer(CodeConfig.Remote, input)
		end)
		busy = false
		if claim then
			UIAnim.scaleTo(claim, 1)
		end
		if not ok or type(result) ~= "table" then
			flashStroke(BAD)
			ShopAudio.denied()
			Notice.fail(NoticeConfig.Text.Unreachable, { icon = IconConfig.HOURGLASS })
			return
		end
		answer(result)
	end)
end

-- The authored `Links` rows are deliberately NOT bound. Pointing players at an off-platform social
-- account is against Roblox's rules, and a row that toasts the @handle is the same directive with an
-- extra step. The art may still ship the frame; nothing here makes it pressable.

-- `section` is Shop.Main.Codes. Safe to call twice: ExclusiveShopController binds once at Init.
function ShopCodes.bind(section: Instance)
	box = findFirst(section, "TextBox", "TextBox")
	stroke = findFirst(section, "OuterStroke", "UIStroke")

	local claimFrame = section:FindFirstChild("Claim")
	-- Claim may BE the button (which is how the art ships now) or hold an invisible `Main` hit target
	-- over its own background. Asking only for `Main` left the button drawn, hovering and completely
	-- inert -- typing a code and pressing Claim did nothing, with only Enter still working.
	claim = if claimFrame and claimFrame:IsA("GuiButton")
		then claimFrame :: GuiButton
		elseif claimFrame then findFirst(claimFrame, "Main", "GuiButton")
		else nil

	if not box then
		warn("[ShopCodes] Shop.Main.Codes has no TextBox; the code field is dead")
	end
	if not claim then
		warn("[ShopCodes] Shop.Main.Codes.Claim is neither a button nor holds one; the claim button is dead")
	end

	if claim then
		-- The visible button is Claim.Outer/Background; Main is the invisible hit target over them, so
		-- the motion is bound to the frame the player can actually see.
		UIAnim.bindButton(claim, { target = claimFrame :: any, hover = 1.04, press = 0.94 })
		claim.Activated:Connect(submit)
	end
	if box then
		-- Enter submits, so the field behaves like every other code box a player has used.
		box.FocusLost:Connect(function(enterPressed: boolean)
			if enterPressed then
				submit()
			end
		end)
	end
end

return ShopCodes
