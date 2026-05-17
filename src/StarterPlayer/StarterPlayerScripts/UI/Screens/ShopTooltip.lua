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
local Layout     = require(Framework:WaitForChild("Layout"))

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

-- Format an effect's per-star value tuple. Effect amounts are either a
-- single number, a 3-entry table { ★, ★★, ★★★ }, or absent. Returns nil if
-- no number is present (e.g. pure CC effect like a stun).
local function fmtEffectValue(amount)
    if not amount then return nil end
    if type(amount) == "number" then return tostring(math.floor(amount + 0.5)) end
    if type(amount) == "table" then
        local parts = {}
        for i = 1, 3 do
            local v = amount[i] or amount[#amount]
            parts[i] = (type(v) == "number") and tostring(math.floor(v + 0.5)) or "?"
        end
        return table.concat(parts, "/")
    end
    return nil
end

-- Build a stats-by-effect summary so players see real numbers even when
-- the description text uses placeholder Xs. Each effect contributes a line
-- like "Damage: 80/120/180 · Heal: 300/375/575".
local function fmtAbilityEffects(ab)
    if not ab or not ab.effects then return nil end
    local out = {}
    for _, eff in ipairs(ab.effects) do
        local label
        if eff.type == "damage" or eff.type == "aoe_damage" or eff.type == "chain_damage" then
            label = "Damage"
        elseif eff.type == "heal" then
            label = "Heal"
        elseif eff.type == "shield" then
            label = "Shield"
        elseif eff.type == "dot" then
            label = "DoT (total)"
        elseif eff.type == "execute" then
            label = "Execute below"
        elseif eff.type == "stun" or eff.type == "aoe_stun" then
            -- Stuns track duration, not amount.
            local dur = fmtEffectValue(eff.duration or eff.amount)
            if dur then table.insert(out, ("Stun: %ss"):format(dur)) end
            continue
        elseif eff.type == "buff" then
            label = (eff.stat or "Buff"):upper() .. " buff ×"
        end
        local v = fmtEffectValue(eff.amount)
        if label and v then
            table.insert(out, ("%s: %s"):format(label, v))
        end
    end
    if #out == 0 then return nil end
    return table.concat(out, "  ·  ")
end

local function fmtTraits(def)
    if not def or not def.traits or #def.traits == 0 then return "" end
    return table.concat(def.traits, " · ")
end

local function fmtBaseStats(def)
    if not def then return "" end
    local rangeLabel = (def.range or 1) <= 1 and "Melee" or ("Range " .. tostring(def.range))
    return string.format("HP %d  ·  AD %d  ·  AS %.2f  ·  %s",
        def.hp or 0, def.ad or 0, def.as or 0, rangeLabel)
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
            -- Effect values line — shows real numbers per star tier so the
            -- player sees what "X damage" actually means in the description.
            e("TextLabel", {
                LayoutOrder = 3,
                BackgroundTransparency = 1,
                Size = UDim2.new(1, 0, 0, 16),
                Font = Theme.Font,
                TextSize = 12,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextColor3 = Color3.fromRGB(180, 220, 255),
                Text = "",
                Visible = false,
                Ref = function(i) refs.abilityValues = i end,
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
            -- Header row: champion name (cost-tinted) + mana cost summary.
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
            -- Traits row.
            e("TextLabel", {
                BackgroundTransparency = 1,
                Size = UDim2.new(1, 0, 0, 14),
                LayoutOrder = 2,
                Font = Theme.FontRegular,
                TextSize = 11,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextColor3 = Color3.fromRGB(170, 180, 200),
                Text = "",
                Ref = function(i) refs.traitsLabel = i end,
            }),
            -- Base stats row.
            e("TextLabel", {
                BackgroundTransparency = 1,
                Size = UDim2.new(1, 0, 0, 14),
                LayoutOrder = 3,
                Font = Theme.FontRegular,
                TextSize = 11,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextColor3 = Color3.fromRGB(200, 210, 230),
                Text = "",
                Ref = function(i) refs.statsLabel = i end,
            }),
            -- Ability box (name + description + effect values).
            abilityBox,
        },
    })

    return e("ScreenGui", {
        Name = "ShopTooltip",
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        -- Float above PermanentHUD layer so the ability/stat card isn't
        -- clipped by Traits / Augments / other persistent panels.
        DisplayOrder = Layout.Z.Tooltip,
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

    -- Traits + base stats — give the player a quick read on the unit
    -- without forcing them to right-click open the full StatsPanel.
    if refs.traitsLabel then refs.traitsLabel.Text = fmtTraits(def) end
    if refs.statsLabel  then refs.statsLabel.Text  = fmtBaseStats(def) end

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
        local values = fmtAbilityEffects(ab)
        if values and refs.abilityValues then
            refs.abilityValues.Text = "★/★★/★★★  " .. values
            refs.abilityValues.Visible = true
        elseif refs.abilityValues then
            refs.abilityValues.Visible = false
        end
    else
        refs.manaLabel.Text = ""
        refs.abilityName.Text = "No Ability"
        refs.abilityDesc.Text = ""
        if refs.abilityValues then refs.abilityValues.Visible = false end
    end

    refs.root.Enabled = true
end

function ShopTooltip:Hide()
    if self.refs.root then self.refs.root.Enabled = false end
end

return ShopTooltip
