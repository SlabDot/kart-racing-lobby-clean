--!nonstrict
-- UI/Dialog: branching NPC dialogue tree. Returns a Promise that resolves with
-- the final choice id (or "_end" when the page chain terminates without one).
--
-- Dialog.show(playerGui, {
--   speaker  = "Merchant",
--   portrait = "rbxassetid://...",   -- optional
--   pages = {
--     -- Pages 1..N are sequential. Named keys are jump targets.
--     { text = "Welcome, traveler!", choices = {
--       { label = "Show me your wares.", goto = "shop" },
--       { label = "Goodbye.",            goto = "_end" },
--     } },
--     shop = { text = "Here is what I have.",
--              action = function(d) d:close() openShop() end },
--   },
-- }):andThen(function(choiceId) print(choiceId) end)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme   = require(Packages.UI.Theme)
local UI      = require(Packages.UI.Core)
local Motion  = require(Packages.Motion)
local Promise = require(Packages.Promise)

local Dialog = {}
local Handle = {}
Handle.__index = Handle

local CARD_HEIGHT = 160
local PORTRAIT_W = 120

local function buildFrame(parent: Instance, cfg)
	local root = UI.Frame{
		Name = "_Dialog",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, CARD_HEIGHT + 32),  -- slide-in start
		Size = UDim2.new(0.8, 0, 0, CARD_HEIGHT),
		BackgroundColor3 = Theme.color("panel"),
		ZIndex = 3000,
		UI.Corner(12),
		UI.Stroke(1, Theme.color("stroke")),
		UI.Padding(12),
	}

	-- Portrait
	local portrait
	if cfg.portrait then
		portrait = UI.Image{
			Image = cfg.portrait,
			Size = UDim2.fromOffset(PORTRAIT_W, CARD_HEIGHT - 24),
			Position = UDim2.fromOffset(0, 0),
			BackgroundColor3 = Theme.color("panelAlt"),
			BackgroundTransparency = 0,
			UI.Corner(8),
		}
		portrait.Parent = root
	end

	local textOffset = portrait and (PORTRAIT_W + 12) or 0

	local speaker = UI.Text{
		Name = "Speaker",
		Text = cfg.speaker or "",
		TextColor3 = Theme.color("accent"),
		Font = Theme.font("display"),
		TextSize = Theme.size("title"),
		Size = UDim2.new(1, -textOffset, 0, 26),
		Position = UDim2.fromOffset(textOffset, 0),
	}
	speaker.Parent = root

	local body = UI.Text{
		Name = "Body",
		Text = "",
		TextColor3 = Theme.color("text"),
		Font = Theme.font("body"),
		TextSize = Theme.size("body"),
		TextWrapped = true,
		TextYAlignment = Enum.TextYAlignment.Top,
		Size = UDim2.new(1, -textOffset, 0, 60),
		Position = UDim2.fromOffset(textOffset, 30),
	}
	body.Parent = root

	local choicesHolder = UI.Frame{
		Name = "Choices",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, -textOffset, 0, 32),
		Position = UDim2.new(0, textOffset, 1, -32),
	}
	local list = Instance.new("UIListLayout", choicesHolder)
	list.FillDirection = Enum.FillDirection.Horizontal
	list.Padding = UDim.new(0, 8)
	list.HorizontalAlignment = Enum.HorizontalAlignment.Left
	list.VerticalAlignment = Enum.VerticalAlignment.Center
	choicesHolder.Parent = root

	root.Parent = parent
	return root, body, choicesHolder
end

local function clearChoices(holder)
	for _, c in ipairs(holder:GetChildren()) do
		if c:IsA("GuiButton") then c:Destroy() end
	end
end

local function addContinueButton(holder, onClick)
	local btn = UI.Button{
		Text = "Continue",
		Size = UDim2.fromOffset(120, 30),
		BackgroundColor3 = Theme.color("accentDk"),
		TextColor3 = Theme.color("text"),
		Font = Theme.font("body"),
		TextSize = Theme.size("body"),
		UI.Corner(6),
	}
	btn.Parent = holder
	btn.Activated:Connect(onClick)
end

local function addChoiceButtons(holder, choices, onPick)
	for i, c in ipairs(choices) do
		local btn = UI.Button{
			Text = c.label or "...",
			Size = UDim2.new(0, math.max(80, #(c.label or "") * 9 + 16), 1, 0),
			BackgroundColor3 = Theme.color("panelAlt"),
			TextColor3 = Theme.color("text"),
			Font = Theme.font("body"),
			TextSize = Theme.size("body"),
			LayoutOrder = i,
			UI.Corner(6),
			UI.Stroke(1, Theme.color("stroke")),
		}
		btn.Parent = holder
		btn.Activated:Connect(function() onPick(c) end)
	end
end

function Dialog.show(parent: Instance, cfg)
	assert(typeof(parent) == "Instance", "Dialog.show: parent required")
	cfg = cfg or {}
	local pages = cfg.pages or {}

	local root, body, choicesHolder = buildFrame(parent, cfg)

	local self = setmetatable({
		_root = root,
		_body = body,
		_choices = choicesHolder,
		_closed = false,
		_resolveOuter = nil,
	}, Handle)

	Motion.tween(root, { Position = UDim2.new(0.5, 0, 1, -16) }, Theme.ease("slide"))

	local function goTo(key, lastChoice)
		if self._closed then return end
		local page = pages[key]
		if not page then
			self:close(lastChoice or "_end")
			return
		end

		body.Text = page.text or ""
		clearChoices(choicesHolder)

		if page.action then
			task.spawn(page.action, self)
			-- After action, if not closed, fall to choices/next.
			if self._closed then return end
		end

		if page.choices and #page.choices > 0 then
			addChoiceButtons(choicesHolder, page.choices, function(c)
				if c.goto == "_end" then self:close(c.goto); return end
				goTo(c.goto, c.goto)
			end)
		else
			-- Sequential: numeric key advances to key+1
			if typeof(key) == "number" then
				addContinueButton(choicesHolder, function()
					if pages[key + 1] then goTo(key + 1, lastChoice) else self:close(lastChoice or "_end") end
				end)
			else
				addContinueButton(choicesHolder, function() self:close(lastChoice or "_end") end)
			end
		end
	end

	local promise = Promise.new(function(resolve)
		self._resolveOuter = resolve
		-- Start: numeric page 1 if present, else "start" key, else close.
		if pages[1] then goTo(1)
		elseif pages.start then goTo("start")
		else self:close("_end") end
	end)

	return promise
end

function Handle:close(choiceId)
	if self._closed then return end
	self._closed = true
	Motion.tween(self._root, { Position = UDim2.new(0.5, 0, 1, CARD_HEIGHT + 32) }, Theme.ease("modalOut"))
		:andThen(function()
			if self._root.Parent then self._root:Destroy() end
		end)
	if self._resolveOuter then self._resolveOuter(choiceId or "_end") end
end

return Dialog
