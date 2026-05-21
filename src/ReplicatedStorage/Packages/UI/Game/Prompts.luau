--!nonstrict
-- UI/Prompts: themed ProximityPrompt wrapper. Replaces the default style with
-- a clean card that respects Theme tokens, and exposes per-prompt overrides.
--
-- Prompts.style({ holdColor = Theme.color("accent") })
-- Prompts.create(part, { actionText = "Open Shop", objectText = "Shopkeeper", hold = 0.4, onTrigger = fn })

local ProximityPromptService = game:GetService("ProximityPromptService")
local TweenService = game:GetService("TweenService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme = require(Packages.UI.Theme)
local UI    = require(Packages.UI.Core)

local Prompts = {}

local style = {
	holdColor = nil,    -- set on first read
	tapColor  = nil,
	bg        = nil,
	font      = nil,
}

local function ensureStyleDefaults()
	style.holdColor = style.holdColor or Theme.color("accent")
	style.tapColor  = style.tapColor  or Theme.color("success")
	style.bg        = style.bg        or Theme.color("panel")
	style.font      = style.font      or Theme.font("body")
end

function Prompts.style(patch)
	for k, v in pairs(patch) do style[k] = v end
end

function Prompts.create(parent: Instance, opts)
	local p = Instance.new("ProximityPrompt")
	p.ActionText  = opts.actionText or "Use"
	p.ObjectText  = opts.objectText or ""
	p.HoldDuration = opts.hold or 0
	p.KeyboardKeyCode = opts.key or Enum.KeyCode.E
	p.GamepadKeyCode  = opts.padKey or Enum.KeyCode.ButtonX
	p.MaxActivationDistance = opts.distance or 8
	p.RequiresLineOfSight = opts.lineOfSight ~= false
	p.Style = Enum.ProximityPromptStyle.Custom
	p.Parent = parent
	if opts.onTrigger then p.Triggered:Connect(opts.onTrigger) end
	return p
end

-- Render handler (registered once on Init). Builds a BillboardGui card.
local function buildCard(prompt: ProximityPrompt, inputType)
	ensureStyleDefaults()
	local bb = Instance.new("BillboardGui")
	bb.AlwaysOnTop = true
	bb.Size = UDim2.fromOffset(220, 80)
	bb.StudsOffset = Vector3.new(0, 2, 0)
	bb.LightInfluence = 0
	bb.MaxDistance = prompt.MaxActivationDistance + 2

	local card = UI.Frame{
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = style.bg,
		BackgroundTransparency = 0.1,
		UI.Corner(10),
		UI.Stroke(1, Theme.color("stroke"), 0.3),
		UI.Padding(8),
	}
	card.Parent = bb

	local keyLbl = UI.Text{
		Text = prompt.KeyboardKeyCode.Name,
		TextColor3 = Color3.new(1, 1, 1),
		Font = style.font,
		TextSize = 18,
		Size = UDim2.fromOffset(34, 34),
		Position = UDim2.fromOffset(0, 8),
		BackgroundColor3 = style.holdColor,
		BackgroundTransparency = 0,
		TextXAlignment = Enum.TextXAlignment.Center,
		UI.Corner(6),
	}
	keyLbl.Parent = card

	UI.Text{
		Text = prompt.ActionText,
		Size = UDim2.new(1, -42, 0, 22),
		Position = UDim2.fromOffset(42, 6),
		TextColor3 = Theme.color("text"),
		Font = style.font,
		TextSize = 18,
	}.Parent = card
	if prompt.ObjectText ~= "" then
		UI.Text{
			Text = prompt.ObjectText,
			Size = UDim2.new(1, -42, 0, 16),
			Position = UDim2.fromOffset(42, 30),
			TextColor3 = Theme.color("muted"),
			Font = style.font,
			TextSize = 13,
		}.Parent = card
	end

	-- Hold progress bar
	local bar
	if prompt.HoldDuration > 0 then
		bar = UI.Frame{
			Size = UDim2.new(0, 0, 0, 4),
			Position = UDim2.new(0, 0, 1, -6),
			BackgroundColor3 = style.holdColor,
			UI.Corner(2),
		}
		bar.Parent = card
		local conn
		conn = prompt.PromptButtonHoldBegan:Connect(function()
			TweenService:Create(bar, TweenInfo.new(prompt.HoldDuration), { Size = UDim2.new(1, 0, 0, 4) }):Play()
		end)
		prompt.PromptButtonHoldEnded:Connect(function() bar.Size = UDim2.new(0, 0, 0, 4) end)
	end

	bb.Parent = prompt.Parent
	return bb
end

local registered = false
function Prompts.start()
	if registered then return end
	registered = true
	ProximityPromptService.PromptShown:Connect(function(prompt, inputType)
		if prompt.Style ~= Enum.ProximityPromptStyle.Custom then return end
		local card = buildCard(prompt, inputType)
		local conn
		conn = prompt.PromptHidden:Connect(function()
			conn:Disconnect()
			card:Destroy()
		end)
	end)
end

return Prompts
