--[[
    ArenaAugmentStatue — builds a glowing pedestal + orb shrine on each podium.
    Players click the orb to view their active augments.
    The client detects clicks via DragController raycast (no ClickDetector).
--]]

local ArenaAugmentStatue = {}

function ArenaAugmentStatue.Build(parent, boardCFrame, bounds, slotIndex)
    local model = Instance.new("Model")
    model.Name = "AugmentStatue"

    -- RIGHT side of podium, front (sell zone Z) — symmetric opposite to the player avatar on the left
    local sideX  = bounds.halfX + 6
    local frontZ = bounds.sellCenterZ

    -- Pedestal base
    local pedestalH = 3
    local pedestal = Instance.new("Part")
    pedestal.Name = "Pedestal"
    pedestal.Anchored = true
    pedestal.CanCollide = true
    pedestal.Size = Vector3.new(5, pedestalH, 5)
    pedestal.CFrame = boardCFrame * CFrame.new(sideX, -pedestalH / 2 + 0.1, frontZ)
    pedestal.Material = Enum.Material.SmoothPlastic
    pedestal.Color = Color3.fromRGB(40, 44, 52)
    pedestal.Parent = model

    -- Decorative ring around the top of the pedestal
    local ring = Instance.new("Part")
    ring.Name = "Ring"
    ring.Anchored = true
    ring.CanCollide = false
    ring.Shape = Enum.PartType.Cylinder
    ring.Size = Vector3.new(0.3, 5.8, 5.8)
    ring.CFrame = boardCFrame * CFrame.new(sideX, 0.1, frontZ)
        * CFrame.Angles(0, 0, math.rad(90))
    ring.Material = Enum.Material.Neon
    ring.Color = Color3.fromRGB(255, 196, 64)
    ring.Transparency = 0.6
    ring.CanQuery = false
    ring.Parent = model

    -- Glowing orb on top — this is what the player clicks
    local orbR = 1.4
    local orb = Instance.new("Part")
    orb.Name = "Orb"
    orb.Anchored = true
    orb.CanCollide = false
    orb.CanQuery = true   -- raycast must hit this so DragController can detect the click
    orb.Shape = Enum.PartType.Ball
    orb.Size = Vector3.new(orbR * 2, orbR * 2, orbR * 2)
    orb.CFrame = boardCFrame * CFrame.new(sideX, pedestalH / 2 + orbR + 0.25, frontZ)
    orb.Material = Enum.Material.Neon
    orb.Color = Color3.fromRGB(255, 196, 64)
    orb.Transparency = 0.15
    orb.CastShadow = false
    orb.Parent = model
    model.PrimaryPart = orb

    -- Point light
    local light = Instance.new("PointLight")
    light.Brightness = 2.5
    light.Range = 14
    light.Color = Color3.fromRGB(255, 210, 80)
    light.Parent = orb

    -- Attribute so DragController and the client can identify this
    orb:SetAttribute("AugmentStatue", slotIndex)

    -- Billboard label
    local bb = Instance.new("BillboardGui")
    bb.Name = "StatueLabel"
    bb.Size = UDim2.fromOffset(130, 24)
    bb.StudsOffset = Vector3.new(0, orbR + 1.8, 0)
    bb.AlwaysOnTop = true
    bb.LightInfluence = 0
    bb.Parent = orb

    local lbl = Instance.new("TextLabel")
    lbl.Size = UDim2.fromScale(1, 1)
    lbl.BackgroundTransparency = 1
    lbl.Font = Enum.Font.GothamBold
    lbl.TextSize = 11
    lbl.TextColor3 = Color3.fromRGB(255, 220, 100)
    lbl.TextStrokeTransparency = 0.25
    lbl.Text = "★  AUGMENTS"
    lbl.TextXAlignment = Enum.TextXAlignment.Center
    lbl.Parent = bb

    model.Parent = parent
    return model
end

return ArenaAugmentStatue
