--@title: TrainingDisplay
--[[@description: Flat SurfaceGui on Workspace.TpTraining (its IconShowing marker face) showing who is
	in the training area as fixed-size round avatar icons — locked size + rotation, no camera-facing
	scaling. The look is AUTHORED in Studio: the SurfaceGui "TrainingDisplay" holds a Row > CardTemplate
	(Avatar/Level/Flame) this clones per trainee — edit that template in Edit mode to restyle. Falls back
	to a code-built card if the template is missing. Filled from TrainingService's roster via apply. ]]

local Import = require(script:FindFirstAncestor("Services").Import)
local ProfileInfo = Import("ProfileInfo")

local TrainingDisplay = {}

local TP_NAME = "TpTraining"
local MAX_VISIBLE = 8
local CARD_PX = 260 -- fallback card size when there's no authored template
local PAD_PX = 16
local ACCENT = Color3.fromRGB(120, 90, 255)

local content: Frame? = nil
local cardTemplate: Frame? = nil

local function avatarUrl(userId: number): string
	return "rbxthumb://type=AvatarHeadShot&id=" .. userId .. "&w=150&h=150"
end

-- Paint a cloned authored card by its named children (Avatar / Level / Flame).
local function fillCard(card: Frame, info)
	local avatar = card:FindFirstChild("Avatar")
	if avatar and avatar:IsA("ImageLabel") then
		avatar.Image = avatarUrl(info.userId)
	end
	local level = card:FindFirstChild("Level")
	if level and level:IsA("TextLabel") then
		level.Visible = info.level ~= nil
		level.Text = if info.level then tostring(info.level) else ""
	end
	local flame = card:FindFirstChild("Flame")
	if flame and flame:IsA("TextLabel") then
		local streak = info.streak or 0
		flame.Visible = streak > 0
		flame.Text = if streak > 0 then "🔥" .. streak else ""
	end
end

-- Fallback card (only used when the authored CardTemplate is absent).
local function buildCard(parent: Frame, info)
	local card = Instance.new("Frame")
	card.Name = "Card"
	card.Size = UDim2.fromOffset(CARD_PX, CARD_PX)
	card.BackgroundTransparency = 1
	card.Parent = parent

	local avatar = Instance.new("ImageLabel")
	avatar.Name = "Avatar"
	avatar.AnchorPoint = Vector2.new(0.5, 0.5)
	avatar.Position = UDim2.fromScale(0.5, 0.5)
	avatar.Size = UDim2.fromScale(0.86, 0.86)
	avatar.BackgroundColor3 = Color3.fromRGB(10, 12, 20)
	avatar.BorderSizePixel = 0
	avatar.Image = avatarUrl(info.userId)
	avatar.Parent = card
	local ar = Instance.new("UIAspectRatioConstraint")
	ar.AspectRatio = 1
	ar.Parent = avatar
	local ac = Instance.new("UICorner")
	ac.CornerRadius = UDim.new(1, 0)
	ac.Parent = avatar
	local stroke = Instance.new("UIStroke")
	stroke.Color = ACCENT
	stroke.Thickness = 2
	stroke.Parent = avatar

	if info.level then
		local level = Instance.new("TextLabel")
		level.AnchorPoint = Vector2.new(0, 1)
		level.Position = UDim2.fromScale(0.02, 1)
		level.Size = UDim2.fromScale(0.36, 0.28)
		level.BackgroundColor3 = Color3.fromRGB(40, 120, 230)
		level.Text = tostring(info.level)
		level.TextColor3 = Color3.new(1, 1, 1)
		level.TextScaled = true
		level.Font = Enum.Font.GothamBold
		level.Parent = card
		local lc = Instance.new("UICorner")
		lc.CornerRadius = UDim.new(1, 0)
		lc.Parent = level
		local lp = Instance.new("UIPadding")
		lp.PaddingLeft = UDim.new(0, 4)
		lp.PaddingRight = UDim.new(0, 4)
		lp.Parent = level
	end

	local streak = info.streak or 0
	if streak > 0 then
		local flame = Instance.new("TextLabel")
		flame.AnchorPoint = Vector2.new(1, 1)
		flame.Position = UDim2.fromScale(1, 1)
		flame.Size = UDim2.fromScale(0.42, 0.26)
		flame.BackgroundTransparency = 1
		flame.Text = "🔥" .. streak
		flame.TextColor3 = Color3.fromRGB(255, 170, 60)
		flame.TextScaled = true
		flame.TextXAlignment = Enum.TextXAlignment.Right
		flame.Font = Enum.Font.GothamBold
		flame.Parent = card
	end
end

-- Thinnest-axis front face, so the SurfaceGui lies flat on the slab.
local function flatFace(part: BasePart): Enum.NormalId
	local s = part.Size
	if s.Z <= s.X and s.Z <= s.Y then
		return Enum.NormalId.Front
	elseif s.Y <= s.X and s.Y <= s.Z then
		return Enum.NormalId.Top
	end
	return Enum.NormalId.Right
end

-- Build a code SurfaceGui when the part has no authored one (keeps the display working unstyled).
local function buildFallback(part: BasePart)
	local sg = Instance.new("SurfaceGui")
	sg.Name = "TrainingDisplay"
	sg.Face = flatFace(part)
	sg.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	sg.PixelsPerStud = 50
	sg.LightInfluence = 0
	sg.Brightness = 2
	sg.Parent = part

	local row = Instance.new("Frame")
	row.Name = "Row"
	row.Size = UDim2.fromScale(1, 1)
	row.BackgroundTransparency = 1
	row.Parent = sg
	local lay = Instance.new("UIListLayout")
	lay.FillDirection = Enum.FillDirection.Horizontal
	lay.HorizontalAlignment = Enum.HorizontalAlignment.Center
	lay.VerticalAlignment = Enum.VerticalAlignment.Center
	lay.Padding = UDim.new(0, PAD_PX)
	lay.Parent = row

	content, cardTemplate = row, nil
end

function TrainingDisplay.build()
	content, cardTemplate = nil, nil
	local part = workspace:FindFirstChild(TP_NAME, true)
	if not (part and part:IsA("BasePart")) then
		warn("[TrainingDisplay] " .. TP_NAME .. " not found")
		return
	end

	-- The display can be authored on an IconShowing marker part (positioned wherever the icons
	-- should appear) or directly on TpTraining; find the SurfaceGui wherever it lives.
	local anchor = part:FindFirstChild("IconShowing") or part
	local sg = part:FindFirstChild("TrainingDisplay", true)
	local row = sg and sg:IsA("SurfaceGui") and sg:FindFirstChild("Row")
	local tmpl = row and row:FindFirstChild("CardTemplate")
	if sg and row and tmpl and tmpl:IsA("Frame") then
		cardTemplate = tmpl:Clone()
		tmpl:Destroy() -- the example only exists to author against; real cards are clones
		content = row :: Frame
		return
	end

	buildFallback(if anchor:IsA("BasePart") then anchor else part)
end

function TrainingDisplay.apply(userIds: { number })
	if not content then
		return
	end
	for _, c in content:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end

	local visible = math.min(#userIds, MAX_VISIBLE)
	for i = 1, visible do
		local info = ProfileInfo.forUserId(userIds[i])
		if cardTemplate then
			local card = cardTemplate:Clone()
			card.Visible = true
			fillCard(card, info)
			card.Parent = content
		else
			buildCard(content, info)
		end
	end
end

return TrainingDisplay
