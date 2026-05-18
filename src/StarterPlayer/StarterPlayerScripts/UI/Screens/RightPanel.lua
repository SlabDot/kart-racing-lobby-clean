--[[
    RightPanel — TFT-style right rail combining the Leaderboard and CombatStats.

    Layout (single vertical stack, right-anchored):

        ┌──────────────────────────┐
        │  CONTENT  (switches)     │  LBContent  –or–  StatsContent
        ├──────────────────────────┤
        │  [☰]  [⚔]  [🛡]  [♥]   │  TabBar — visible only when stats are available
        └──────────────────────────┘

    Modes:
      • No stats  (planning phase):   only LBContent visible, no tab bar
      • Stats + LIST tab:   LBContent visible + TabBar visible
      • Stats + stat tab:   StatsContent visible + TabBar visible

    The tab bar is a SIBLING of the content, not a child of it, so hiding the
    stats content never hides the tabs.

    Public API:
        :Update({ snapshot, selfSlot })   — refresh leaderboard rows
        :SetRowClickHandler(fn)           — click-to-spectate
        :ShowStats(payload)               — switch to stats mode (auto-selects DMG)
        :HideStats()                      — return to pure leaderboard mode
        :SetEnabled(bool)                 — show/hide root ScreenGui
--]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Tokens     = require(Framework:WaitForChild("Tokens"))
local Touch      = require(Framework:WaitForChild("Touch"))
local Layout     = require(Framework:WaitForChild("Layout"))
local Platform   = require(Framework:WaitForChild("Platform"))
local Champions  = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))

-- ─── Leaderboard constants ────────────────────────────────────────────────────
local LB_MAX    = 8
local LB_ROW_W  = Tokens.Pick(Tokens.RightPanel.RowW)
local LB_ROW_H  = Tokens.Pick(Tokens.RightPanel.RowH)
local LB_HERO_W = Tokens.Pick(Tokens.RightPanel.HeroW)
local LB_HERO_H = Tokens.Pick(Tokens.RightPanel.HeroH)
local LB_GAP    = 3
local LB_AV_SM  = 30
local LB_AV_LG  = 44

-- ─── Stats constants ──────────────────────────────────────────────────────────
local ST_W        = 200
local ST_PAD_H    = 10
local ST_PAD_V    = 8
local ST_HEADER_H = 52
local ST_ROW_H    = 34
local ST_MAX_ROWS = 8
local ST_CIRCLE   = 28
local ST_BAR_H    = 8
local ST_NUM_W    = 52
local ORB_SIZE    = 36

-- ─── Tab bar constants ────────────────────────────────────────────────────────
local TAB_H = 40
local TAB_W = LB_HERO_W  -- same width as hero row so everything lines up

-- ─── Colors ───────────────────────────────────────────────────────────────────
local ST_BG      = Color3.fromRGB(20, 24, 34)
local TB_BG      = Color3.fromRGB(18, 22, 32)
local STROKE_COL = Theme.Colors.PanelStroke
local TAB_ACT_BG = Color3.fromRGB(42, 36, 14)
local TAB_DIM_BG = Color3.fromRGB(26, 30, 42)
local TAB_ACT_ST = Theme.Colors.Accent
local TAB_DIM_ST = Color3.fromRGB(55, 65, 90)
local DIVIDER_C  = Color3.fromRGB(80, 100, 140)

-- ─── Tab definitions (icon-only, TFT style) ───────────────────────────────────
local TAB_DEFS = {
    { icon = "\xe2\x98\xb0",     label = "Players",      key = nil,           color = Theme.Colors.Accent           },
    { icon = "\xe2\x9a\x94",     label = "Damage Dealt", key = "damageDealt", color = Color3.fromRGB(240, 120,  40) },
    { icon = "\xf0\x9f\x9b\xa1", label = "Defense",      key = "damageTaken", color = Color3.fromRGB( 80, 160, 240) },
    { icon = "\xe2\x99\xa5",     label = "Healing",      key = "healingDone", color = Color3.fromRGB( 80, 210, 110) },
}

-- ─── Helpers ─────────────────────────────────────────────────────────────────
local function thumbUrl(uid)
    if not uid or uid <= 0 then return "" end
    return ("rbxthumb://type=AvatarHeadShot&id=%d&w=48&h=48"):format(uid)
end

local function hpColor(hp)
    hp = math.clamp(hp or 0, 0, 100)
    if hp >= 60 then return Color3.fromRGB(90, 210, 110) end
    if hp >= 30 then return Color3.fromRGB(235, 185,  60) end
    return Color3.fromRGB(220, 65, 65)
end

local champCache = {}
local function getChamp(id)
    if champCache[id] ~= nil then return champCache[id] or nil end
    local ok, d = pcall(Champions.Get, id)
    champCache[id] = (ok and d) or false
    return ok and d or nil
end
local function cColor(id)  local d = getChamp(id); return d and d.color or Color3.fromRGB(110,120,140) end
local function cLetter(id) local d = getChamp(id); return d and string.upper(string.sub(d.name,1,1)) or "?" end

-- ─── Component ───────────────────────────────────────────────────────────────
local RightPanel = Component.extend("RightPanel")
Component.bindNew(RightPanel)

RightPanel.Transitions = { enter = "FadeScale", exit = "Fade" }

function RightPanel:Render()
    local refs = self.refs

    ---------------------------------------------------------------------------
    -- Leaderboard rows (individual cards, no outer background)
    ---------------------------------------------------------------------------
    refs.lbRows = {}
    local lbRowFrames = {}

    for i = 1, LB_MAX do
        local r = {}
        refs.lbRows[i] = r

        -- Eliminated X overlay helper
        local function xOverlay(ref)
            return e("Frame", {
                Size = UDim2.fromScale(1,1),
                BackgroundColor3 = Color3.new(0,0,0),
                BackgroundTransparency = 0.45,
                BorderSizePixel = 0, Corner = UDim.new(1,0), Visible = false,
                Ref = ref,
                Children = {
                    e("Frame",{AnchorPoint=Vector2.new(.5,.5),Position=UDim2.fromScale(.5,.5),
                        Size=UDim2.new(.65,0,0,3),BackgroundColor3=Color3.fromRGB(220,50,50),
                        BorderSizePixel=0,Rotation=45,Corner=UDim.new(1,0)}),
                    e("Frame",{AnchorPoint=Vector2.new(.5,.5),Position=UDim2.fromScale(.5,.5),
                        Size=UDim2.new(.65,0,0,3),BackgroundColor3=Color3.fromRGB(220,50,50),
                        BorderSizePixel=0,Rotation=-45,Corner=UDim.new(1,0)}),
                },
            })
        end

        lbRowFrames[i] = e("TextButton", {
            Name = "Row"..i,
            Size = UDim2.fromOffset(LB_ROW_W, LB_ROW_H),
            BackgroundColor3 = Color3.fromRGB(16, 20, 28),
            BackgroundTransparency = 0.08,
            BorderSizePixel = 0, LayoutOrder = i, Visible = false,
            Text = "", AutoButtonColor = false,
            Corner = UDim.new(0, 5),
            Stroke = { Color=Color3.fromRGB(60,72,95), Thickness=1, Transparency=0.5 },
            Ref = function(inst)
                r.frame = inst
                -- Activated covers both mouse click and touch tap.
                inst.Activated:Connect(function()
                    if r.slot and self._onRowClick then self._onRowClick(r.slot) end
                end)
                -- Hover-style highlight: on desktop fires on enter/leave, on
                -- touch toggles per tap so the row briefly highlights when
                -- selected before scouting takes over the camera.
                self:Track(Touch.BindHover(inst,
                    function() inst.BackgroundTransparency = 0    end,
                    function() inst.BackgroundTransparency = 0.08 end))
            end,
            Children = {
                -- Self accent bar (left gold strip)
                e("Frame",{Name="Acc",Size=UDim2.new(0,3,1,-8),Position=UDim2.new(0,0,0.5,0),
                    AnchorPoint=Vector2.new(0,.5),BackgroundColor3=Theme.Colors.Accent,
                    BorderSizePixel=0,BackgroundTransparency=1,Corner=UDim.new(1,0),
                    Ref=function(i) r.accent=i end}),
                -- Name
                Primitives.Label({Name="Name",Position=UDim2.new(0,8,0,0),
                    Size=UDim2.new(1,-(LB_AV_SM+28),.5,0),Font=Theme.Font,TextSize=13,
                    TextColor3=Theme.Colors.Text,TextXAlignment=Enum.TextXAlignment.Left,
                    TextTruncate=Enum.TextTruncate.AtEnd,Ref=function(i) r.nameLabel=i end}),
                -- HP number
                Primitives.Label({Name="HP",Position=UDim2.new(0,8,.5,0),
                    Size=UDim2.new(1,-(LB_AV_SM+28),.5,0),Font=Theme.Font,TextSize=14,
                    TextColor3=Theme.Colors.Text,TextXAlignment=Enum.TextXAlignment.Left,
                    Ref=function(i) r.hpNum=i end}),
                -- HP bar track
                e("Frame",{Name="Track",AnchorPoint=Vector2.new(0,1),
                    Position=UDim2.new(0,8,1,-5),Size=UDim2.new(1,-(LB_AV_SM+20),0,3),
                    BackgroundColor3=Color3.fromRGB(35,42,55),BorderSizePixel=0,Corner=UDim.new(1,0),
                    Children={e("Frame",{Size=UDim2.new(1,0,1,0),
                        BackgroundColor3=Color3.fromRGB(90,210,110),BorderSizePixel=0,
                        Corner=UDim.new(1,0),Ref=function(i) r.hpFill=i end})}}),
                -- Avatar
                e("ImageLabel",{Name="Av",AnchorPoint=Vector2.new(1,.5),
                    Position=UDim2.new(1,-6,.5,0),Size=UDim2.fromOffset(LB_AV_SM,LB_AV_SM),
                    BackgroundColor3=Color3.fromRGB(35,42,55),BorderSizePixel=0,
                    Image="",ScaleType=Enum.ScaleType.Crop,Corner=UDim.new(1,0),
                    Stroke={Color=Color3.fromRGB(70,88,120),Thickness=1.5,Transparency=0.2},
                    Ref=function(i) r.avatar=i; r.avStroke=i:FindFirstChildOfClass("UIStroke") end,
                    Children={ xOverlay(function(i) r.elimX=i end) }}),
            },
        })
    end

    ---------------------------------------------------------------------------
    -- Stats content (single unified dark panel — no tab bar inside)
    ---------------------------------------------------------------------------
    refs.stRows = {}
    local stRowFrames = {}
    for i = 1, ST_MAX_ROWS do
        local bag = {}
        refs.stRows[i] = bag
        stRowFrames[i] = e("Frame",{
            Name="SR"..i, Size=UDim2.new(1,0,0,ST_ROW_H),
            BackgroundTransparency=1, BorderSizePixel=0, Visible=false, LayoutOrder=i,
            Ref=function(inst) bag.frame=inst end,
            Children={
                e("Frame",{Size=UDim2.fromOffset(ST_CIRCLE,ST_CIRCLE),
                    AnchorPoint=Vector2.new(0,.5),Position=UDim2.new(0,0,.5,0),
                    BackgroundColor3=Color3.fromRGB(110,120,140),BorderSizePixel=0,Corner=UDim.new(1,0),
                    Ref=function(i) bag.circle=i end,
                    Children={Primitives.Label({Text="?",Font=Theme.Font,TextSize=12,
                        TextColor3=Color3.new(1,1,1),Size=UDim2.fromScale(1,1),
                        TextXAlignment=Enum.TextXAlignment.Center,TextYAlignment=Enum.TextYAlignment.Center,
                        Ref=function(i) bag.letter=i end})}}),
                Primitives.Label({Text="0",Font=Theme.Font,TextSize=13,
                    TextColor3=Color3.new(1,1,1),AnchorPoint=Vector2.new(0,.5),
                    Position=UDim2.new(0,ST_CIRCLE+5,.5,0),Size=UDim2.fromOffset(ST_NUM_W,ST_ROW_H),
                    TextXAlignment=Enum.TextXAlignment.Right,Ref=function(i) bag.numLabel=i end}),
                e("Frame",{AnchorPoint=Vector2.new(0,.5),
                    Position=UDim2.new(0,ST_CIRCLE+ST_NUM_W+10,.5,0),
                    Size=UDim2.new(1,-(ST_CIRCLE+ST_NUM_W+12),0,ST_BAR_H),
                    BackgroundColor3=Color3.fromRGB(18,22,30),BorderSizePixel=0,Corner=UDim.new(1,0),
                    Children={e("Frame",{Size=UDim2.fromScale(1,1),
                        BackgroundColor3=TAB_DEFS[2].color,BorderSizePixel=0,Corner=UDim.new(1,0),
                        Ref=function(i) bag.barFill=i end})}}),
            },
        })
    end

    local statsContent = e("Frame",{
        Name="StatsContent",
        Size=UDim2.fromOffset(ST_W, 0), AutomaticSize=Enum.AutomaticSize.Y,
        BackgroundColor3=ST_BG, BackgroundTransparency=0.06,
        BorderSizePixel=0,
        Corner=UDim.new(0,8),
        Stroke={Color=STROKE_COL,Thickness=1,Transparency=0.25},
        Padding={PaddingLeft=UDim.new(0,ST_PAD_H),PaddingRight=UDim.new(0,ST_PAD_H),
                 PaddingTop=UDim.new(0,ST_PAD_V),PaddingBottom=UDim.new(0,ST_PAD_V)},
        Layout={Type="UIListLayout",FillDirection=Enum.FillDirection.Vertical,
            SortOrder=Enum.SortOrder.LayoutOrder,HorizontalAlignment=Enum.HorizontalAlignment.Left,
            Padding=UDim.new(0,ST_PAD_V)},
        Ref=function(i) refs.statsContent=i end,
        Children={
            -- Header: HP orb + player name + active-stat label
            e("Frame",{Name="Hdr",Size=UDim2.new(1,0,0,ST_HEADER_H),
                BackgroundTransparency=1,LayoutOrder=1,
                Children={
                    e("Frame",{Name="Orb",Size=UDim2.fromOffset(ORB_SIZE,ORB_SIZE),
                        AnchorPoint=Vector2.new(0,.5),Position=UDim2.new(0,0,.5,0),
                        BackgroundColor3=Color3.fromRGB(50,130,220),BorderSizePixel=0,
                        Corner=UDim.new(1,0),
                        Stroke={Color=Color3.fromRGB(180,220,255),Thickness=1.5,Transparency=0.3},
                        Ref=function(i) refs.stOrbFrame=i end,
                        Children={Primitives.Label({Text="—",Font=Theme.Font,TextSize=16,
                            TextColor3=Color3.new(1,1,1),Size=UDim2.fromScale(1,1),
                            TextXAlignment=Enum.TextXAlignment.Center,
                            TextYAlignment=Enum.TextYAlignment.Center,
                            Ref=function(i) refs.stHP=i end})}}),
                    Primitives.Label({Name="PName",Position=UDim2.new(0,ORB_SIZE+8,0,4),
                        Size=UDim2.new(1,-(ORB_SIZE+8),0,22),Font=Theme.Font,TextSize=13,
                        TextColor3=Color3.new(1,1,1),TextXAlignment=Enum.TextXAlignment.Left,
                        TextTruncate=Enum.TextTruncate.AtEnd,Ref=function(i) refs.stName=i end}),
                    Primitives.Label({Name="StatLbl",Position=UDim2.new(0,ORB_SIZE+8,0,26),
                        Size=UDim2.new(1,-(ORB_SIZE+8),0,18),Font=Theme.FontRegular,TextSize=11,
                        TextColor3=Theme.Colors.TextMuted,TextXAlignment=Enum.TextXAlignment.Left,
                        Ref=function(i) refs.stLabel=i end}),
                }}),
            -- Divider
            e("Frame",{Size=UDim2.new(1,0,0,1),BackgroundColor3=DIVIDER_C,
                BackgroundTransparency=0.4,BorderSizePixel=0,LayoutOrder=2}),
            -- Unit rows
            e("Frame",{Name="Rows",
                Size=UDim2.new(1,0,0,ST_MAX_ROWS*ST_ROW_H+(ST_MAX_ROWS-1)*2),
                BackgroundTransparency=1,LayoutOrder=3,
                Layout={Type="UIListLayout",FillDirection=Enum.FillDirection.Vertical,
                    SortOrder=Enum.SortOrder.LayoutOrder,
                    HorizontalAlignment=Enum.HorizontalAlignment.Left,Padding=UDim.new(0,2)},
                Children=stRowFrames,
                Ref=function(i) refs.stRowsFrame=i end}),
        },
    })

    ---------------------------------------------------------------------------
    -- Tab bar — SIBLING of content, not inside it
    ---------------------------------------------------------------------------
    refs.tabBtns = {}
    local tabBtnFrames = {}
    for ti, td in ipairs(TAB_DEFS) do
        local tb = {}
        refs.tabBtns[ti] = tb
        tabBtnFrames[ti] = e("TextButton",{
            Name="Tab"..ti,
            Size=UDim2.new(1/#TAB_DEFS,-3,1,0),
            BackgroundColor3=TAB_DIM_BG,BorderSizePixel=0,
            Text="",AutoButtonColor=false,Corner=UDim.new(0,5),
            Stroke={Color=TAB_DIM_ST,Thickness=1,Transparency=0},
            Ref=function(inst)
                tb.btn=inst; tb.stroke=inst:FindFirstChildOfClass("UIStroke")
                inst.Activated:Connect(function()
                    self:_switchTab(ti)
                end)
            end,
            Children={Primitives.Label({
                Text=td.icon,Font=Theme.Font,TextSize=18,
                TextColor3=Theme.Colors.Text,Size=UDim2.fromScale(1,1),
                TextXAlignment=Enum.TextXAlignment.Center,
                TextYAlignment=Enum.TextYAlignment.Center,
                Ref=function(i) tb.iconLbl=i end})},
        })
    end

    local tabBar = e("Frame",{
        Name="TabBar",
        Size=UDim2.fromOffset(TAB_W, TAB_H),
        BackgroundColor3=TB_BG,BackgroundTransparency=0.1,
        BorderSizePixel=0,Visible=false,
        Corner=UDim.new(0,8),
        Stroke={Color=STROKE_COL,Thickness=1,Transparency=0.4},
        Layout={Type="UIListLayout",FillDirection=Enum.FillDirection.Horizontal,
            SortOrder=Enum.SortOrder.LayoutOrder,VerticalAlignment=Enum.VerticalAlignment.Center,
            Padding=UDim.new(0,3)},
        Padding={PaddingLeft=UDim.new(0,4),PaddingRight=UDim.new(0,4)},
        Ref=function(i) refs.tabBar=i end,
        Children=tabBtnFrames,
    })

    ---------------------------------------------------------------------------
    -- Root: transparent vertical stack — [LBContent] [StatsContent] [TabBar]
    -- Only one of LBContent / StatsContent is visible at a time.
    -- TabBar is the last item so it's always at the bottom.
    ---------------------------------------------------------------------------

    local lbContent = e("Frame",{
        Name="LBContent",
        Size=UDim2.fromOffset(LB_HERO_W+8, 0),
        AutomaticSize=Enum.AutomaticSize.Y,
        BackgroundTransparency=1,BorderSizePixel=0,Visible=true,
        LayoutOrder=1,
        Layout={Type="UIListLayout",FillDirection=Enum.FillDirection.Vertical,
            SortOrder=Enum.SortOrder.LayoutOrder,HorizontalAlignment=Enum.HorizontalAlignment.Right,
            Padding=UDim.new(0,LB_GAP)},
        Children=lbRowFrames,
        Ref=function(i) refs.lbContent=i end,
    })

    local stWrapper = e("Frame",{
        Name="StWrapper",
        Size=UDim2.fromOffset(ST_W,0),
        AutomaticSize=Enum.AutomaticSize.Y,
        BackgroundTransparency=1,BorderSizePixel=0,Visible=false,
        LayoutOrder=1,
        Children={statsContent},
        Ref=function(i) refs.stWrapper=i end,
    })

    return e("ScreenGui",{
        Name="RightPanel",ResetOnSpawn=false,
        IgnoreGuiInset=true,ZIndexBehavior=Enum.ZIndexBehavior.Sibling,
        Ref=function(i) refs.root=i end,
        Children={
            -- Outer container: transparent, stacks content + tab bar vertically
            e("Frame",{
                Name="Rail",
                -- Desktop: right-edge vertical rail. Mobile: centered
                -- drawer panel (visibility owned by MobileShell).
                AnchorPoint = Platform.IsMobile()
                    and Layout.MobileRegions.Drawer.AnchorPoint
                    or Vector2.new(1, .5),
                Position = Platform.IsMobile()
                    and Layout.MobileRegions.Drawer.Position
                    or UDim2.new(1, -6, .5, 0),
                Size=UDim2.fromOffset(LB_HERO_W+8,0),
                AutomaticSize=Enum.AutomaticSize.Y,
                BackgroundTransparency=1,BorderSizePixel=0,
                Layout={Type="UIListLayout",FillDirection=Enum.FillDirection.Vertical,
                    SortOrder=Enum.SortOrder.LayoutOrder,
                    HorizontalAlignment=Enum.HorizontalAlignment.Right,
                    Padding=UDim.new(0,4)},
                Ref=function(i) refs.rail=i end,
                Children={
                    lbContent,
                    stWrapper,
                    tabBar,
                },
            }),
        },
    })
end

-- ─── Tab styling ─────────────────────────────────────────────────────────────

function RightPanel:_applyTabStyle(activeIdx)
    for i, tb in ipairs(self.refs.tabBtns or {}) do
        local on = (i == activeIdx)
        if tb.btn    then tb.btn.BackgroundColor3    = on and TAB_ACT_BG or TAB_DIM_BG end
        if tb.stroke then
            tb.stroke.Color     = on and TAB_ACT_ST or TAB_DIM_ST
            tb.stroke.Thickness = on and 1.5 or 1
        end
        if tb.iconLbl then
            tb.iconLbl.TextColor3 = on and Theme.Colors.Accent or Theme.Colors.Text
        end
    end
end

-- ─── Tab switching ────────────────────────────────────────────────────────────

function RightPanel:_switchTab(idx)
    self.state._activeTab = idx
    local refs = self.refs

    local isLB = (idx == 1)

    -- Toggle which content block is visible
    if refs.lbContent then refs.lbContent.Visible = isLB      end
    if refs.stWrapper  then refs.stWrapper.Visible  = not isLB end

    -- Update the active stat label when on a stat tab
    if not isLB and refs.stLabel then
        refs.stLabel.Text = TAB_DEFS[idx] and TAB_DEFS[idx].label or ""
    end

    self:_applyTabStyle(idx)

    -- Render stat rows for stat tabs
    if not isLB then
        self:_renderStatRows(idx)
    end
end

-- ─── Leaderboard rendering ────────────────────────────────────────────────────

local function sortedEntries(snapshot)
    local out = {}
    for slot, info in pairs(snapshot or {}) do
        out[#out+1] = { slot=slot, name=info.name or "?",
            userId=info.userId, health=info.health or 0, eliminated=info.eliminated }
    end
    table.sort(out, function(a, b)
        if a.eliminated ~= b.eliminated then return not a.eliminated end
        if a.health     ~= b.health     then return a.health > b.health end
        return a.slot < b.slot
    end)
    return out
end

function RightPanel:_renderLeaderboard()
    local entries  = sortedEntries(self.state.snapshot)
    local selfSlot = self.state.selfSlot
    local rows     = self.refs.lbRows or {}

    for i = 1, LB_MAX do
        local r     = rows[i]
        local entry = entries[i]
        if not r or not r.frame then continue end

        if not entry then r.frame.Visible = false; continue end

        local isSelf = (entry.slot == selfSlot)
        local isElim = entry.eliminated == true
        r.slot       = entry.slot
        r.frame.Visible = true

        local w  = isSelf and LB_HERO_W or LB_ROW_W
        local h  = isSelf and LB_HERO_H or LB_ROW_H
        local av = isSelf and LB_AV_LG  or LB_AV_SM

        r.frame.Size            = UDim2.fromOffset(w, h)
        r.frame.BackgroundColor3 = isSelf and Color3.fromRGB(28,34,20) or Color3.fromRGB(16,20,28)
        if r.accent then r.accent.BackgroundTransparency = isSelf and 0 or 1 end

        local stroke = r.frame:FindFirstChildOfClass("UIStroke")
        if stroke then
            stroke.Color       = isSelf and Theme.Colors.Accent or Color3.fromRGB(60,72,95)
            stroke.Thickness   = isSelf and 1.5 or 1
            stroke.Transparency = isSelf and 0.3 or 0.5
        end

        if r.nameLabel then
            r.nameLabel.Text       = entry.name
            r.nameLabel.TextSize   = isSelf and 15 or 13
            r.nameLabel.TextColor3 = isElim and Theme.Colors.TextMuted
                or (isSelf and Theme.Colors.Accent or Theme.Colors.Text)
            r.nameLabel.Size = UDim2.new(1,-(av+28),.5,0)
        end
        if r.hpNum then
            r.hpNum.Text       = isElim and "—" or tostring(math.floor(entry.health or 0))
            r.hpNum.TextSize   = isSelf and 20 or 14
            r.hpNum.TextColor3 = isElim and Theme.Colors.TextMuted or hpColor(entry.health)
            r.hpNum.Size       = UDim2.new(1,-(av+28),.5,0)
        end
        if r.hpFill then
            r.hpFill.Size = UDim2.new(math.clamp((entry.health or 0)/100,0,1),0,1,0)
            r.hpFill.BackgroundColor3 = hpColor(entry.health)
        end
        if r.avatar then
            r.avatar.Size  = UDim2.fromOffset(av, av)
            r.avatar.Image = thumbUrl(entry.userId)
            if r.avStroke then
                r.avStroke.Color     = isSelf and Theme.Colors.Accent
                    or (isElim and Color3.fromRGB(160,40,40) or Color3.fromRGB(70,88,120))
                r.avStroke.Thickness = isSelf and 2.5 or 1.5
            end
        end
        if r.elimX then r.elimX.Visible = isElim end
    end
end

-- ─── Stat rows rendering ──────────────────────────────────────────────────────

function RightPanel:_renderStatRows(tabIdx)
    local def = TAB_DEFS[tabIdx]
    if not def or not def.key then return end

    local units  = self.state.stUnits or {}
    local sorted = {}
    for _, u in ipairs(units) do
        sorted[#sorted+1] = { unit=u, val=u[def.key] or 0 }
    end
    table.sort(sorted, function(a,b) return a.val > b.val end)

    local maxVal = 1
    for _, en in ipairs(sorted) do if en.val > maxVal then maxVal = en.val end end

    local rows = self.refs.stRows or {}
    for i = 1, ST_MAX_ROWS do
        local bag   = rows[i]
        local entry = sorted[i]
        if not bag then continue end
        if not entry or entry.val == 0 then
            if bag.frame then bag.frame.Visible = false end
            continue
        end
        local id = entry.unit.championId or ""
        if bag.circle   then bag.circle.BackgroundColor3   = cColor(id)  end
        if bag.letter   then bag.letter.Text               = cLetter(id) end
        if bag.numLabel then bag.numLabel.Text             = tostring(math.floor(entry.val)) end
        if bag.barFill  then
            bag.barFill.Size             = UDim2.fromScale(entry.val/maxVal, 1)
            bag.barFill.BackgroundColor3 = def.color
        end
        if bag.frame then bag.frame.Visible = true end
    end
end

-- ─── Public API ───────────────────────────────────────────────────────────────

function RightPanel:SetRowClickHandler(fn)
    self._onRowClick = fn
end

function RightPanel:OnUpdate(state)
    if state.snapshot ~= nil or state.selfSlot ~= nil then
        self:_renderLeaderboard()
    end
end

function RightPanel:ShowStats(payload)
    if not self._mounted then return end
    local refs = self.refs

    self.state.stUnits   = payload.units        or {}
    self.state._hasStats = true

    if refs.stHP   then refs.stHP.Text   = tostring(math.floor(payload.playerHealth or 0)) end
    if refs.stName then refs.stName.Text = payload.playerName or "—" end

    -- Show tab bar
    if refs.tabBar then refs.tabBar.Visible = true end

    -- Switch to DMG tab (auto-selects tab 2)
    self:_switchTab(2)
end

function RightPanel:HideStats()
    self.state._hasStats = false
    self.state.stUnits   = {}
    local refs = self.refs

    -- Hide tab bar, return to pure leaderboard
    if refs.tabBar     then refs.tabBar.Visible     = false end
    if refs.lbContent  then refs.lbContent.Visible  = true  end
    if refs.stWrapper  then refs.stWrapper.Visible  = false end
    self.state._activeTab = 1
    self:_applyTabStyle(1)
end

-- ─── Lifecycle ────────────────────────────────────────────────────────────────

function RightPanel:OnMount()
    self.state._activeTab = 1
    self.state._hasStats  = false
    local refs = self.refs
    if refs.lbContent then refs.lbContent.Visible = true  end
    if refs.stWrapper  then refs.stWrapper.Visible  = false end
    if refs.tabBar     then refs.tabBar.Visible     = false end
    self:_applyTabStyle(1)
end

return RightPanel
