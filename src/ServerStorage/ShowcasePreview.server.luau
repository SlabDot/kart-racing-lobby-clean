--[[
	Studio Plugin — Showcase Preview

	Lets you arrange the victory showcase in EDIT mode without launching the game. It reads a
	GameLogic.Showcase marker (Spot1..SpotN + a Camera part), drops a placeholder kart on every Spot
	using the SAME pose math the runtime uses (PodiumShowcase), turns them to face the camera, and
	snaps the Studio camera onto the Camera marker — so the framing you see here is what players get.

	NOTE: the results stats are a 2D overlay (the authored StarterGui.WinPanel) drawn on TOP of these
	karts in-game — banner along the top, stat cards + buttons along the bottom, middle left clear for
	this framing. A ScreenGui overlay can't render in the Studio edit viewport, so it isn't shown here.

	Buttons
	  • Preview Showcase — spawn karts on the Spots facing the camera, move the camera to the marker.
	  • Clear Preview    — remove the placeholder karts.

	Which Showcase? Whatever you have selected in the Explorer (a Showcase folder/part, or anything
	inside one). If nothing relevant is selected it falls back to the first GameLogic.Showcase it finds
	under Workspace (e.g. Workspace.Desert.GameLogic.Showcase).

	Placeholders live under Workspace.ShowcasePreviewGuides and are wiped by Clear (or re-Preview).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Selection = game:GetService("Selection")
local ChangeHistory = game:GetService("ChangeHistoryService")

local KART_REST = 2.7 -- MUST match PodiumShowcase.KART_REST
local DEFAULT_FOV = 50
local GUIDES_NAME = "ShowcasePreviewGuides"

local toolbar = plugin:CreateToolbar("Showcase Preview")
local btnPreview = toolbar:CreateButton("Preview Showcase", "Spawn karts on the Spots + snap camera", "")
local btnClear = toolbar:CreateButton("Clear Preview", "Remove the placeholder karts", "")

-- Spot1..SpotN under a Showcase, numeric order (mirrors PodiumShowcase.spotsOf).
local function spotsOf(showcase)
	local byIndex, maxN = {}, 0
	for _, c in showcase:GetChildren() do
		local n = tonumber(string.match(c.Name, "^Spot(%d+)$"))
		if n and c:IsA("BasePart") then
			byIndex[n] = c
			maxN = math.max(maxN, n)
		end
	end
	local out = {}
	for i = 1, maxN do
		if byIndex[i] then
			table.insert(out, byIndex[i])
		end
	end
	return out
end

-- Walk up/over from the current selection to a Showcase; else search Workspace.
local function resolveShowcase()
	for _, sel in Selection:Get() do
		local node = sel
		while node and node ~= game do
			if node.Name == "Showcase" and #spotsOf(node) > 0 then
				return node
			end
			node = node.Parent
		end
	end
	for _, gl in workspace:GetDescendants() do
		if gl.Name == "Showcase" and #spotsOf(gl) > 0 then
			return gl
		end
	end
	return nil
end

local function kartTemplates()
	local kt = ReplicatedStorage:FindFirstChild("KartTemplates")
	local out = {}
	if kt then
		for _, c in kt:GetChildren() do
			if c:IsA("Model") and string.match(c.Name, "^Kart%d+$") then
				table.insert(out, c)
			end
		end
	end
	table.sort(out, function(a, b)
		return a.Name < b.Name
	end)
	return out
end

-- Rotate + drop so the kart's VISUAL front (-Body.RightVector) faces `dir`, pivot at `pos`.
-- Mirrors PodiumShowcase.faceKart.
local function faceKart(model, pos, dir)
	local body = model:FindFirstChild("Body") or model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart")
	if not body then
		return
	end
	model.PrimaryPart = body
	local right = body.CFrame.RightVector
	local fwd = Vector3.new(-right.X, 0, -right.Z)
	fwd = if fwd.Magnitude > 1e-3 then fwd.Unit else Vector3.new(0, 0, 1)
	local target = Vector3.new(dir.X, 0, dir.Z)
	target = if target.Magnitude > 1e-3 then target.Unit else Vector3.new(0, 0, 1)
	local ang = math.atan2(fwd:Cross(target).Y, math.clamp(fwd:Dot(target), -1, 1))
	model:PivotTo(CFrame.new(pos) * CFrame.Angles(0, ang, 0) * model:GetPivot().Rotation)
end

local function clearGuides()
	local g = workspace:FindFirstChild(GUIDES_NAME)
	if g then
		g:Destroy()
	end
end

local function preview()
	local showcase = resolveShowcase()
	if not showcase then
		warn("[ShowcasePreview] no GameLogic.Showcase with Spot markers found (select one or add Spots).")
		return
	end
	local spots = spotsOf(showcase)
	local templates = kartTemplates()
	if #templates == 0 then
		warn("[ShowcasePreview] ReplicatedStorage.KartTemplates has no Kart# models to preview with.")
		return
	end

	local camPart = showcase:FindFirstChild("Camera")
	local hasCam = camPart and camPart:IsA("BasePart")
	local camPos = if hasCam then (camPart :: BasePart).Position else nil

	local recording = ChangeHistory:TryBeginRecording("ShowcasePreview")
	clearGuides()
	local guides = Instance.new("Folder")
	guides.Name = GUIDES_NAME
	guides.Parent = workspace

	for i, spot in spots do
		local template = templates[((i - 1) % #templates) + 1]
		local kart = template:Clone()
		for _, d in kart:GetDescendants() do
			if d:IsA("BasePart") then
				d.Anchored = true
			end
		end
		kart.Parent = guides
		local pos = spot.Position + Vector3.new(0, KART_REST, 0)
		-- Face the camera (fallback: the Spot's own facing), matching PodiumShowcase.present.
		local faceDir = if camPos then camPos - pos else spot.CFrame.LookVector
		faceKart(kart, pos, faceDir)
	end

	if recording then
		ChangeHistory:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
	end

	-- Aim the editor camera exactly like the runtime will: sit AT the Camera marker's position and
	-- LOOK AT the karts (their centroid) — the marker's rotation doesn't matter, so the shot always
	-- frames the karts and stays upright. Done AFTER the recording — the viewport camera isn't a
	-- data-model change.
	if hasCam then
		local cam = workspace.CurrentCamera
		if cam then
			local center = Vector3.zero
			for _, s in spots do
				center += s.Position
			end
			center = center / #spots + Vector3.new(0, KART_REST, 0)
			cam.FieldOfView = camPart:GetAttribute("FOV") or DEFAULT_FOV
			cam.CFrame = CFrame.lookAt((camPart :: BasePart).Position, center)
		else
			warn("[ShowcasePreview] no CurrentCamera to move.")
		end
	else
		warn("[ShowcasePreview] no Camera marker under Showcase — spawned karts but left the camera alone.")
	end

	print(string.format("[ShowcasePreview] previewed %d spot(s) on %s", #spots, showcase:GetFullName()))
end

btnPreview.Click:Connect(preview)
btnClear.Click:Connect(function()
	local recording = ChangeHistory:TryBeginRecording("ShowcasePreviewClear")
	clearGuides()
	if recording then
		ChangeHistory:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
	end
end)
