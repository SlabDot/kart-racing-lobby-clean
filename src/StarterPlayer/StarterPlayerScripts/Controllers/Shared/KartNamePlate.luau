--!strict
--@title: KartNamePlate
--[[@description:
	The driver's name on the kart's OWN rear plate (the NamePlateFrame > NamePlate mesh pair every
	template carries), cloned from the authored ReplicatedStorage.Assets.Templates.KartNamePlate.
	Client-only and built per client for every kart it can see -- the same way TeammateMarker builds
	its billboard -- so a spectator gets one with no remote of its own.

	`apply` is the whole contract: the garage calls it straight on a podium clone, and `start` is the
	race-time observer that keeps one on every kart in every match scene.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Scripts = ReplicatedStorage:WaitForChild("Scripts")
local MatchScene = require(Scripts:WaitForChild("MatchScene"))
local DisplayName = require(Scripts:WaitForChild("DisplayName"))

local KartNamePlate = {}

local GUI_NAME = "KartNamePlate"
-- Measured across every template: the plate face's +X is the one pointing behind the kart (kart
-- forward is -Body.RightVector). The other face is buried in the bodywork.
local PLATE_FACE = Enum.NormalId.Right

local warnedTemplate = false

-- Body carries WELDS with these exact names, so a plain recursive find by name returns a Weld and
-- the plate is silently skipped. The face is the BasePart named NamePlate under a BasePart frame.
local function faceOf(kart: Model): BasePart?
	for _, d in kart:GetDescendants() do
		if d.Name == "NamePlate" and d:IsA("BasePart") then
			local parent = d.Parent
			if parent and parent:IsA("BasePart") and parent.Name == "NamePlateFrame" then
				return d
			end
		end
	end
	return nil
end

local function template(): SurfaceGui?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local tpl = templates and templates:FindFirstChild(GUI_NAME)
	if tpl and tpl:IsA("SurfaceGui") then
		return tpl
	end
	if not warnedTemplate then
		warnedTemplate = true
		warn(`[KartNamePlate] missing ReplicatedStorage.Assets.Templates.{GUI_NAME} — using a plain label`)
	end
	return nil
end

-- Only reached while the template has not been authored yet, so the name still shows rather than the
-- feature reading as broken. Style belongs in Studio on the template, NOT here.
local function fallback(): SurfaceGui
	local gui = Instance.new("SurfaceGui")
	gui.CanvasSize = Vector2.new(400, 100)
	gui.LightInfluence = 0
	local label = Instance.new("TextLabel")
	label.Name = "Username"
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	label.TextColor3 = Color3.new(0, 0, 0)
	label.Parent = gui
	return gui
end

-- nil for a kart with no plate (Skate ships without one) or before the name is known.
function KartNamePlate.apply(kart: Model, name: string?): SurfaceGui?
	local face = faceOf(kart)
	if not face then
		return nil
	end
	local existing = face:FindFirstChild(GUI_NAME)
	local gui = if existing and existing:IsA("SurfaceGui") then existing else nil
	if not gui then
		local tpl = template()
		gui = if tpl then tpl:Clone() else fallback()
		gui.Name = GUI_NAME
		gui.Face = PLATE_FACE
		gui.Parent = face
	end
	local label = gui:FindFirstChild("Username")
	if label and label:IsA("TextLabel") then
		label.Text = name or ""
	end
	return gui
end

function KartNamePlate.clear(kart: Model)
	local face = faceOf(kart)
	local gui = face and face:FindFirstChild(GUI_NAME)
	if gui then
		gui:Destroy()
	end
end

local function nameFor(kart: Model): string?
	return (DisplayName.forKart(kart))
end

local conns: { [Model]: { RBXScriptConnection } } = {}

local function refresh(kart: Model)
	local name = nameFor(kart)
	if name then
		KartNamePlate.apply(kart, name)
	end
end

-- OwnerUserId is stamped during the spawn, which can land after the model is already parented, so
-- the plate is filled on the attribute rather than on the frame the kart appears.
local function onKart(kart: Model)
	if conns[kart] then
		return
	end
	conns[kart] = {
		kart:GetAttributeChangedSignal("OwnerUserId"):Connect(function()
			refresh(kart)
		end),
		-- A thin bot has no plate mesh until KartVisualGraft builds it, which waits for the layer on join.
		kart:GetAttributeChangedSignal("_visualGrafted"):Connect(function()
			task.defer(refresh, kart)
		end),
	}
	refresh(kart)
end

local function onKartGone(kart: Model)
	local list = conns[kart]
	if list then
		for _, c in list do
			c:Disconnect()
		end
		conns[kart] = nil
	end
end

function KartNamePlate.start()
	MatchScene.observeKarts(onKart, onKartGone)
end

return KartNamePlate
