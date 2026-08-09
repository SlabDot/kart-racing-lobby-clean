--!strict
--@title: ShopCodes
--[[@description:
	The shop's Codes section (LobbyUI.Shop.Main.Codes): the input box, the Claim button and the social
	links under them. Its own module rather than more of ExclusiveShopController, which is already at
	its length budget and is about the PAGE, not about any one section on it.

	The server owns every decision (CodeService.redeem). This types, asks, and reacts -- it never
	decides whether a code is good, and it deliberately does not keep a client-side list of codes to
	check against, because that list would be readable by anyone with a decompiler.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local CodeConfig = require(ReplicatedStorage.Config.CodeConfig)
local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local Money = require(SharedUI:WaitForChild("Money"))

local ShopCodes = {}

local GOOD = Color3.fromRGB(96, 230, 128)
local BAD = Color3.fromRGB(255, 96, 96)
local FLASH_TIME = 0.5
-- Nudge rather than a shake: the box sits in a UIListLayout page, so travelling it far enough to read
-- as a shake would drag the rest of the section with it.
local NUDGE = 14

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

local function flashStroke(colour: Color3)
	local s = stroke
	if not s then
		return
	end
	strokeRest = strokeRest or s.Color
	s.Color = colour
	TweenService:Create(s, TweenInfo.new(FLASH_TIME), { Color = strokeRest }):Play()
end

local function nudge()
	local frame = box and box.Parent
	if not (frame and frame:IsA("GuiObject")) then
		return
	end
	local home = frame.Position
	frame.Position = home + UDim2.fromOffset(NUDGE, 0)
	UIAnim.springTo(frame, { Position = home })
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
		Notice.ok("Code redeemed", #won > 0 and table.concat(won, " + ") or nil)
		UiSound.play(UiSound.TICK, 0.6, 1.5)
		if box then
			box.Text = ""
		end
		if claim then
			UIAnim.punch(claim, 1.16)
		end
	else
		flashStroke(BAD)
		nudge()
		Notice.fail(result.reason or "That code did not work")
	end
end

local function submit()
	local input = box and box.Text or ""
	if busy or CodeConfig.normalise(input) == "" then
		if not busy then
			nudge() -- an empty box is a miss, not a request worth a round trip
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
			Notice.fail("Could not reach the server — try again")
			return
		end
		answer(result)
	end)
end

-- The three authored link rows all carry the same name, so they are taken in layout order and read
-- their own @handle off their Title. Clicking shows the handle as a toast: an experience cannot open
-- an arbitrary URL, so the honest thing is to make it readable rather than fake a button that leads
-- nowhere.
local function bindLinks(section: Instance)
	local links = section:FindFirstChild("Links")
	if not links then
		return
	end
	for _, row in links:GetChildren() do
		if row:IsA("GuiObject") and row.Name == "Frame" then
			local title = row:FindFirstChild("Title")
			local handle = if title and title:IsA("TextLabel") then title.Text else ""
			if handle ~= "" then
				UIAnim.bindButton(row :: any, { target = row, hover = 1.05, press = 0.95 })
				row.Active = true
				row.InputBegan:Connect(function(input)
					if input.UserInputType == Enum.UserInputType.MouseButton1
						or input.UserInputType == Enum.UserInputType.Touch then
						UiSound.play(UiSound.TICK, 0.4)
						Notice.ok(handle, "Find us for new codes")
					end
				end)
			end
		end
	end
end

-- `section` is Shop.Main.Codes. Safe to call twice: ExclusiveShopController binds once at Init.
function ShopCodes.bind(section: Instance)
	box = findFirst(section, "TextBox", "TextBox")
	stroke = findFirst(section, "OuterStroke", "UIStroke")

	local claimFrame = section:FindFirstChild("Claim")
	claim = if claimFrame then findFirst(claimFrame, "Main", "TextButton") else nil

	if not box then
		warn("[ShopCodes] Shop.Main.Codes has no TextBox; the code field is dead")
	end
	if not claim then
		warn("[ShopCodes] Shop.Main.Codes.Claim has no Main TextButton; the claim button is dead")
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

	bindLinks(section)
end

return ShopCodes
