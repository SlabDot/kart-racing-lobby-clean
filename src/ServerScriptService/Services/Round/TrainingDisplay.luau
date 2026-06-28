--@title: TrainingDisplay
--[[@description: Server-side board on Workspace.TpTraining showing who is currently in the training
	area, using the shared PlayerCard prefab (avatar + level + streak) — the same card the queue
	screens use. Built on both flat faces of the board so it reads from either side; filled from
	TrainingService's roster via TrainingDisplay.apply. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local PlayerCard = require(ReplicatedStorage.Scripts.PlayerCard)
local ProfileInfo = require(script.Parent.ProfileInfo)

local TrainingDisplay = {}

local TP_NAME = "TpTraining"
local MAX_VISIBLE = 8
local BG = Color3.fromRGB(14, 16, 26)

type Panel = { header: TextLabel, content: Frame }
local panels: { Panel } = {}

-- The board is a thin slab; its flat display faces are the two faces of the thinnest axis.
local function flatFaces(part: BasePart): { Enum.NormalId }
	local s = part.Size
	if s.X <= s.Y and s.X <= s.Z then
		return { Enum.NormalId.Right, Enum.NormalId.Left }
	elseif s.Y <= s.X and s.Y <= s.Z then
		return { Enum.NormalId.Top, Enum.NormalId.Bottom }
	end
	return { Enum.NormalId.Back, Enum.NormalId.Front }
end

local function buildFace(part: BasePart, face: Enum.NormalId): Panel
	for _, ex in part:GetChildren() do
		if ex:IsA("SurfaceGui") and ex.Name == "TrainingDisplay" and ex.Face == face then
			ex:Destroy()
		end
	end

	local sg = Instance.new("SurfaceGui")
	sg.Name = "TrainingDisplay"
	sg.Face = face
	sg.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	sg.PixelsPerStud = 50
	sg.LightInfluence = 0
	sg.Brightness = 2
	sg.Parent = part

	local holder = Instance.new("Frame")
	holder.Size = UDim2.fromScale(1, 1)
	holder.BackgroundColor3 = BG
	holder.BorderSizePixel = 0
	holder.Parent = sg

	local header = Instance.new("TextLabel")
	header.Name = "Header"
	header.AnchorPoint = Vector2.new(0.5, 0)
	header.Position = UDim2.fromScale(0.5, 0.05)
	header.Size = UDim2.fromScale(0.9, 0.15)
	header.BackgroundTransparency = 1
	header.Font = Enum.Font.GothamBold
	header.Text = "🏋 Training Area"
	header.TextColor3 = Color3.new(1, 1, 1)
	header.TextScaled = true
	header.Parent = holder

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.AnchorPoint = Vector2.new(0.5, 0)
	content.Position = UDim2.fromScale(0.5, 0.24)
	content.Size = UDim2.fromScale(0.96, 0.72)
	content.BackgroundTransparency = 1
	content.Parent = holder

	return { header = header, content = content }
end

function TrainingDisplay.build()
	panels = {}
	local part = workspace:FindFirstChild(TP_NAME, true)
	if not (part and part:IsA("BasePart")) then
		warn("[TrainingDisplay] " .. TP_NAME .. " not found")
		return
	end
	for _, face in flatFaces(part) do
		table.insert(panels, buildFace(part, face))
	end
end

-- Rebuild the card row sized to the current count (a few big cards reads better than many empties).
local function renderPanel(panel: Panel, userIds: { number })
	for _, c in panel.content:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
	local total = #userIds
	panel.header.Text = if total > 0 then string.format("🏋 In Training (%d)", total) else "🏋 Training Area"

	local visible = math.min(total, MAX_VISIBLE)
	if visible == 0 then
		return
	end
	local gap = 0.02
	local cw = 1 / visible
	for i = 1, visible do
		local refs = PlayerCard.build(panel.content, {
			anchorPoint = Vector2.new(0.5, 0.5),
			position = UDim2.fromScale((i - 0.5) * cw, 0.5),
			size = UDim2.fromScale(cw - gap, 1),
		})
		PlayerCard.fill(refs, ProfileInfo.forUserId(userIds[i]))
	end
end

function TrainingDisplay.apply(userIds: { number })
	for _, panel in panels do
		renderPanel(panel, userIds)
	end
end

return TrainingDisplay
