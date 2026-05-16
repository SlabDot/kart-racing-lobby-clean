--[[
    AugmentDisplay — sidebar panel listing the player's active augments.
    Toggled by clicking the augment shrine on the player's podium.

    Public API:
      :Show(augmentIds)        -- array of augment id strings
      :Hide()
      :Toggle(augmentIds)
      :UpdateIfVisible(augmentIds)
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local Augments = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Augments"))

local RARITY_COLOR = {
    silver    = Color3.fromRGB(180, 195, 215),
    gold      = Color3.fromRGB(255, 196,  64),
    prismatic = Color3.fromRGB(200, 130, 255),
}

local PANEL_W  = 320
local ROW_H    = 76
local MAX_ROWS = 3

local AugmentDisplay = Component.extend("AugmentDisplay")
Component.bindNew(AugmentDisplay)

local function buildRow(refs, i)
    local rowRefs = {}
    refs.rows[i] = rowRefs

    local row = e("Frame", {
        LayoutOrder = i + 1,  -- offset by 1 to leave room for header (0) and divider (1)
        BackgroundColor3 = Color3.fromRGB(22, 26, 40),
        BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, ROW_H),
        Visible = false,
        Corner = UDim.new(0, 6),
        Stroke = { Color = Theme.Colors.PanelStroke, Thickness = 1, Transparency = 0.4 },
        Ref = function(inst) rowRefs.frame = inst end,
        Children = {
            -- Left rarity stripe
            e("Frame", {
                Size = UDim2.fromOffset(4, ROW_H),
                BackgroundColor3 = RARITY_COLOR.silver,
                BorderSizePixel = 0,
                Corner = UDim.new(0, 3),
                Ref = function(inst) rowRefs.stripe = inst end,
            }),
            -- Icon box
            e("Frame", {
                Position = UDim2.fromOffset(12, (ROW_H - 44) / 2),
                Size = UDim2.fromOffset(44, 44),
                BackgroundColor3 = Color3.fromRGB(16, 20, 32),
                BorderSizePixel = 0,
                Corner = UDim.new(1, 0),
                Children = {
                    e("TextLabel", {
                        Size = UDim2.fromScale(1, 1),
                        BackgroundTransparency = 1,
                        Font = Enum.Font.GothamBold,
                        TextSize = 26,
                        TextXAlignment = Enum.TextXAlignment.Center,
                        TextColor3 = Theme.Colors.Accent,
                        Text = "?",
                        Ref = function(inst) rowRefs.icon = inst end,
                    }),
                },
            }),
            -- Name + description stacked
            e("Frame", {
                Position = UDim2.fromOffset(64, 8),
                Size = UDim2.new(1, -70, 0, ROW_H - 16),
                BackgroundTransparency = 1,
                Layout = {
                    Type = "UIListLayout",
                    FillDirection = Enum.FillDirection.Vertical,
                    SortOrder = Enum.SortOrder.LayoutOrder,
                    Padding = UDim.new(0, 3),
                },
                Children = {
                    e("TextLabel", {
                        LayoutOrder = 1,
                        BackgroundTransparency = 1,
                        Size = UDim2.new(1, 0, 0, 18),
                        Font = Enum.Font.GothamBold,
                        TextSize = 13,
                        TextXAlignment = Enum.TextXAlignment.Left,
                        TextColor3 = Theme.Colors.Text,
                        Text = "",
                        Ref = function(inst) rowRefs.name = inst end,
                    }),
                    e("TextLabel", {
                        LayoutOrder = 2,
                        BackgroundTransparency = 1,
                        Size = UDim2.new(1, 0, 0, 38),
                        Font = Enum.Font.Gotham,
                        TextSize = 11,
                        TextXAlignment = Enum.TextXAlignment.Left,
                        TextYAlignment = Enum.TextYAlignment.Top,
                        TextColor3 = Theme.Colors.TextMuted,
                        TextWrapped = true,
                        Text = "",
                        Ref = function(inst) rowRefs.desc = inst end,
                    }),
                },
            }),
        },
    })
    return row
end

function AugmentDisplay:Render()
    local refs = self.refs
    refs.rows = {}

    local rows = {}
    for i = 1, MAX_ROWS do
        table.insert(rows, buildRow(refs, i))
    end

    local panel = Primitives.Panel({
        Name = "AugmentDisplay",
        AnchorPoint = Vector2.new(0, 0.5),
        Position = UDim2.new(0, 16, 0.5, 0),
        Size = UDim2.fromOffset(PANEL_W, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        ZIndex = 25,
        Ref = function(inst) refs.panel = inst end,
        Padding = {
            PaddingLeft   = UDim.new(0, 12),
            PaddingRight  = UDim.new(0, 12),
            PaddingTop    = UDim.new(0, 12),
            PaddingBottom = UDim.new(0, 12),
        },
        Layout = {
            Type = "UIListLayout",
            FillDirection = Enum.FillDirection.Vertical,
            SortOrder = Enum.SortOrder.LayoutOrder,
            Padding = UDim.new(0, 8),
        },
        Children = {
            -- Header
            e("Frame", {
                LayoutOrder = 0,
                BackgroundTransparency = 1,
                Size = UDim2.new(1, 0, 0, 22),
                Children = {
                    e("TextLabel", {
                        BackgroundTransparency = 1,
                        Size = UDim2.new(1, -28, 1, 0),
                        Font = Enum.Font.GothamBold,
                        TextSize = 15,
                        TextXAlignment = Enum.TextXAlignment.Left,
                        TextColor3 = Theme.Colors.Accent,
                        Text = "★  Active Augments",
                        Ref = function(inst) refs.title = inst end,
                    }),
                    -- Close button
                    e("TextButton", {
                        AnchorPoint = Vector2.new(1, 0.5),
                        Position = UDim2.new(1, 0, 0.5, 0),
                        Size = UDim2.fromOffset(22, 22),
                        BackgroundColor3 = Color3.fromRGB(60, 66, 80),
                        Font = Enum.Font.GothamBold,
                        TextSize = 14,
                        TextColor3 = Theme.Colors.TextMuted,
                        Text = "✕",
                        AutoButtonColor = true,
                        BorderSizePixel = 0,
                        Corner = UDim.new(0, 4),
                        Events = {
                            MouseButton1Click = function()
                                refs.root.Enabled = false
                            end,
                        },
                    }),
                },
            }),
            -- Divider
            e("Frame", {
                LayoutOrder = 1,
                BackgroundColor3 = Theme.Colors.PanelStroke,
                BorderSizePixel = 0,
                Size = UDim2.new(1, 0, 0, 1),
            }),
            -- Augment rows (populated on Show)
            table.unpack(rows),
            -- Empty state
            e("TextLabel", {
                LayoutOrder = MAX_ROWS + 2,
                BackgroundTransparency = 1,
                Size = UDim2.new(1, 0, 0, 32),
                Font = Enum.Font.Gotham,
                TextSize = 13,
                TextColor3 = Theme.Colors.TextMuted,
                TextXAlignment = Enum.TextXAlignment.Center,
                Text = "No augments yet.",
                Visible = true,
                Ref = function(inst) refs.emptyLabel = inst end,
            }),
        },
    })

    return e("ScreenGui", {
        Name = "AugmentDisplay",
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        Enabled = false,
        Ref = function(inst) refs.root = inst end,
        Children = { panel },
    })
end

local function populateRows(refs, augmentIds)
    local hasAny = false
    for i = 1, MAX_ROWS do
        local rowRefs = refs.rows[i]
        if not rowRefs then continue end
        local id = augmentIds and augmentIds[i]
        local def = id and Augments.Get(id)
        if def then
            hasAny = true
            local rarityColor = RARITY_COLOR[def.rarity] or RARITY_COLOR.silver
            local accentColor = (type(def.color) == "table")
                and Color3.new(def.color[1], def.color[2], def.color[3])
                or rarityColor
            rowRefs.stripe.BackgroundColor3 = rarityColor
            rowRefs.icon.Text               = def.icon or "?"
            rowRefs.icon.TextColor3         = accentColor
            rowRefs.name.Text               = def.name or id
            rowRefs.name.TextColor3         = rarityColor
            rowRefs.desc.Text               = Augments.FormatDescription(def)
            rowRefs.frame.Visible           = true
        else
            rowRefs.frame.Visible = false
        end
    end
    if refs.emptyLabel then
        refs.emptyLabel.Visible = not hasAny
    end
    -- Update title count
    local count = augmentIds and #augmentIds or 0
    if refs.title then
        refs.title.Text = count > 0
            and string.format("★  Active Augments  (%d)", count)
            or  "★  Active Augments"
    end
end

function AugmentDisplay:Show(augmentIds)
    local refs = self.refs
    if not refs.root then return end
    populateRows(refs, augmentIds)
    refs.root.Enabled = true
end

function AugmentDisplay:Hide()
    if self.refs.root then self.refs.root.Enabled = false end
end

function AugmentDisplay:Toggle(augmentIds)
    local refs = self.refs
    if not refs.root then return end
    if refs.root.Enabled then
        refs.root.Enabled = false
    else
        self:Show(augmentIds)
    end
end

function AugmentDisplay:UpdateIfVisible(augmentIds)
    local refs = self.refs
    if refs.root and refs.root.Enabled then
        populateRows(refs, augmentIds)
    end
end

return AugmentDisplay
