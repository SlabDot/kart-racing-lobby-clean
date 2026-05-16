--[[
    ShopTooltip — champion ability + stats panel shown above the shop bar
    when the player hovers a shop card.

    Public API:
      :Show(championId)  -- populate and make visible
      :Hide()            -- hide
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))

local COST_COLOR = {
    [1] = Color3.fromRGB(180, 180, 180),
    [2] = Color3.fromRGB(120, 200, 120),
    [3] = Color3.fromRGB(80,  160, 220),
    [4] = Color3.fromRGB(200, 100, 220),
    [5] = Color3.fromRGB(240, 200,  80),
}

local function cleanDesc(text)
    if not text then return "" end
    text = text:gsub("&nbsp;", " ")
    text = text:gsub("@[^@]+@", "?")
    text = text:gsub("{{[^}]+}}", "")
    text = text:gsub("%s+", " ")
    return text:match("^%s*(.-)%s*$")
end

-- Shop bar geometry (keep in sync with Shop.lua constants).
-- barH = max(cardH=94, colH=136) + 20 = 156; bottom margin = 16; gap = 8
local BOTTOM_OFFSET = 156 + 16 + 8   -- 180px above screen bottom
local PANEL_W = 460

local ShopTooltip = Component.extend("ShopTooltip")
Component.bindNew(ShopTooltip)

function ShopTooltip:Render()
    local refs = self.refs

    local abilityBox = e("Frame", {
        LayoutOrder = 4,
        BackgroundColor3 = Color3.fromRGB(18, 22, 30),
        BorderSizePixel = 0,
        AutomaticSize = Enum.AutomaticSize.Y,
        Size = UDim2.new(1, 0, 0, 0),
        Corner = UDim.new(0, 6),
        Padding = {
            PaddingLeft   = UDim.new(0, 10),
            PaddingRight  = UDim.new(0, 10),
            PaddingTop    = UDim.new(0, 8),
            PaddingBottom = UDim.new(0, 8),
        },
        Layout = {
            Type = "UIListLayout",
            FillDirection = Enum.FillDirection.Vertical,
            SortOrder = Enum.SortOrder.LayoutOrder,
            Padding = UDim.new(0, 4),
        },
        Children = {
            e("TextLabel", {
                LayoutOrder = 1,
                BackgroundTransparency = 1,
                Size = UDim2.new(1, 0, 0, 18),
                Font = Theme.Font,
                TextSize = 14,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextColor3 = Color3.fromRGB(255, 220, 100),
                Text = "",
                Ref = function(i) refs.abilityName = i end,
            }),
            e("TextLabel", {
                LayoutOrder = 2,
                BackgroundTransparency = 1,
                AutomaticSize = Enum.AutomaticSize.Y,
                Size = UDim2.new(1, 0, 0, 0),
                Font = Theme.FontRegular,
                TextSize = 12,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextYAlignment = Enum.TextYAlignment.Top,
                TextWrapped = true,
                TextColor3 = Theme.Colors.Text,
                Text = "",
                Ref = function(i) refs.abilityDesc = i end,
            }),
        },
    })

    local card = Primitives.Panel({
        Name = "ShopTooltip",
        AnchorPoint = Vector2.new(0.5, 1),
        Position = UDim2.new(0.5, 0, 1, -BOTTOM_OFFSET),
        AutomaticSize = Enum.AutomaticSize.Y,
        Size = UDim2.fromOffset(PANEL_W, 0),
        Visible = false,
        ZIndex = 30,
        Ref = function(i) refs.card = i end,
        Padding = {
            PaddingLeft   = UDim.new(0, 14),
            PaddingRight  = UDim.new(0, 14),
            PaddingTop    = UDim.new(0, 12),
            PaddingBottom = UDim.new(0, 12),
        },
        Layout = {
            Type = "UIListLayout",
            FillDirection = Enum.FillDirection.Vertical,
            SortOrder = Enum.SortOrder.LayoutOrder,
            Padding = UDim.new(0, 6),
            HorizontalAlignment = Enum.HorizontalAlignment.Left,
        },
        Children = {
            -- Slim header: champion name + mana cost only. No cost stripe,
            -- no traits row, no stats line — the user only wants the ABILITY
            -- here. Full stats live in the RMB StatsPanel.
            e("Frame", {
                BackgroundTransparency = 1,
                Size = UDim2.new(1, 0, 0, 20),
                LayoutOrder = 1,
                Children = {
                    e("TextLabel", {
                        BackgroundTransparency = 1,
                        Size = UDim2.new(0.7, 0, 1, 0),
                        Font = Theme.Font,
                        TextSize = 14,
                        TextXAlignment = Enum.TextXAlignment.Left,
                        TextColor3 = Theme.Colors.TextMuted,
                        Text = "—",
                        Ref = function(i) refs.champName = i end,
                    }),
                    e("TextLabel", {
                        BackgroundTransparency = 1,
                        Position = UDim2.new(0.7, 0, 0, 0),
                        Size = UDim2.new(0.3, 0, 1, 0),
                        Font = Theme.FontRegular,
                        TextSize = 12,
                        TextXAlignment = Enum.TextXAlignment.Right,
                        TextColor3 = Color3.fromRGB(100, 160, 255),
                        Text = "",
                        Ref = function(i) refs.manaLabel = i end,
                    }),
                },
            }),
            -- Ability box (name + description only).
            abilityBox,
        },
    })

    return e("ScreenGui", {
        Name = "ShopTooltip",
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        Enabled = false,
        Ref = function(i) refs.root = i end,
        Children = { card },
    })
end

function ShopTooltip:Show(championId)
    local refs = self.refs
    if not refs.card then return end
    local def = championId and Champions.Get(championId)
    if not def then self:Hide(); return end

    local costColor = COST_COLOR[def.cost] or Color3.fromRGB(180, 180, 180)
    refs.champName.Text = def.name
    refs.champName.TextColor3 = costColor

    local ab = def.ability
    if ab then
        local manaStr
        if (ab.startingMana or 0) > 0 then
            manaStr = string.format("Mana  %d / %d", ab.startingMana, ab.manaCost or 0)
        else
            manaStr = string.format("Mana  %d", ab.manaCost or 0)
        end
        refs.manaLabel.Text = manaStr
        refs.abilityName.Text = ab.name or "?"
        refs.abilityDesc.Text = cleanDesc(ab.description)
    else
        refs.manaLabel.Text = ""
        refs.abilityName.Text = "No Ability"
        refs.abilityDesc.Text = ""
    end

    refs.root.Enabled = true
end

function ShopTooltip:Hide()
    if self.refs.root then self.refs.root.Enabled = false end
end

return ShopTooltip
