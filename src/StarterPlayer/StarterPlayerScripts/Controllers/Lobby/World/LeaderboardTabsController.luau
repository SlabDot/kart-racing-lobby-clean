--!strict
--@title: LeaderboardTabsController
--[[@description:
	Makes the world leaderboard board interactive: its stat tabs press and swell, its player rows
	brighten under the cursor, and the row list scrolls.

	  * Tab -> asks the server to show that stat (LeaderboardService pins it so it can't rotate away
	    under you).
	  * Row -> opens that player's profile card. Leaderboard rows are the GLOBAL top N, so the target
	    is usually in another server; ProfileService reads their saved profile for the card.

	A world SurfaceGui takes input through a raycast at its part, so its buttons are inert until that
	part is queryable — the art ships DisplaySurface non-queryable and LeaderboardService creates it
	that way, so the one line that makes any of this work is the CanQuery below (same trick as
	AbilityShopDisplay). With it on, MouseEnter/Activated and the ScrollingFrame's wheel all behave
	exactly as they do on screen.

	Rows are server-painted and thrown away on every repaint, so they are bound as they arrive rather
	than once at startup. Client-only; no board in this place = nothing to bind. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UiSound = require(Controllers:WaitForChild("Shared"):WaitForChild("UiSound"))
local WorldPanelInput = require(Controllers:WaitForChild("Shared"):WaitForChild("WorldPanelInput"))
local PlayerProfileController =
	require(Controllers:WaitForChild("Lobby"):WaitForChild("Panels"):WaitForChild("PlayerProfileController"))
local Network = require(ReplicatedStorage.Scripts.Network)
local Config = require(ReplicatedStorage.Config.LeaderboardConfig)

local LeaderboardTabsController = {}

local TAB_HOVER = 1.14
-- How far a hovered row is lifted towards white. Applied to whatever the server painted it, so the
-- top row and the rest each brighten from their own fill — same idea as the Tab board's FrameHovered.
local ROW_LIFT = 0.18

-- Nodes currently wearing a hover pose, each with the call that takes it off again. Tracked because a
-- hover can end without MouseLeave: the row list is hidden for the duration of a repaint, and a menu
-- opening drops the whole surface's input. Either way the node under the cursor would keep its hover
-- pose forever — the "sometimes it sticks" bug — so hover is released explicitly at those two moments.
local hoverPosed: { [GuiObject]: () -> () } = {}

local function releaseHover()
	for node, release in hoverPosed do
		if node.Parent then
			release()
		end
	end
	table.clear(hoverPosed)
end

-- `pose(on)` is whatever wearing the hover looks like for this node; releaseHover replays pose(false).
local function trackHover(hit: TextButton, node: GuiObject, pose: ((boolean) -> ())?)
	hit.MouseEnter:Connect(function()
		hoverPosed[node] = if pose then function()
			pose(false)
		end else function() end
		if pose then
			pose(true)
		end
	end)
	hit.MouseLeave:Connect(function()
		hoverPosed[node] = nil
		if pose then
			pose(false)
		end
	end)
end

-- A full-width row swelling like a tab reads as the list lurching, so it brightens instead of moving.
-- The rest colour tracks the SERVER's repaints (rank changes, top-row styling) instead of being
-- captured once — restoring a stale fill on leave would undo a repaint that landed mid-hover.
local function tintOnHover(hit: TextButton, row: Frame)
	local rest = row.BackgroundColor3
	local hovered = false
	local function lit(): Color3
		return rest:Lerp(Color3.new(1, 1, 1), ROW_LIFT)
	end
	local function pose(on: boolean)
		hovered = on
		row.BackgroundColor3 = if on then lit() else rest
	end
	row:GetPropertyChangedSignal("BackgroundColor3"):Connect(function()
		local now = row.BackgroundColor3
		if not hovered then
			rest = now
		elseif now ~= lit() then
			rest = now -- repainted underneath us; keep the hover on top of the new fill
			pose(true)
		end
	end)
	trackHover(hit, row, pose)
end

-- The authored art has no press targets, so each one gets a transparent button on top. Above
-- everything (the rows carry their own stroke/gradient children) so nothing can eat the press.
local function hitTarget(parent: GuiObject, name: string): TextButton
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("TextButton") then
		return existing
	end
	local hit = Instance.new("TextButton")
	hit.Name = name
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.ZIndex = 50
	hit.Active = true
	hit.Parent = parent
	return hit
end

local function bindTab(tab: GuiObject, index: number)
	local hit = hitTarget(tab, "TabHit")
	UIAnim.bindButton(hit, { hover = TAB_HOVER, target = tab })
	trackHover(hit, tab, function(on)
		if not on then
			UIAnim.scaleTo(tab, 1)
		end
	end)
	hit.Activated:Connect(function()
		-- Belt and braces with the CanQuery drop: a press already in flight when a menu opened still
		-- lands, and switching the board from behind a menu you can't see it through is nonsense.
		if WorldPanelInput.blocked() then
			return
		end
		UiSound.play(UiSound.OPEN, 0.45)
		Network:FireServer("LeaderboardTabRequest", index)
	end)
end

-- Bound for ANY row, and the identity is read at press time rather than here. Gating the bind on the
-- attribute made every row dead: a row arrives by replication, and there is no guarantee its
-- attributes land in the same frame as the instance — a row that missed the check was never revisited.
local function bindRow(row: GuiObject, template: GuiObject?)
	if row == template or not row:IsA("Frame") or row:FindFirstChild("RowHit") then
		return
	end
	local hit = hitTarget(row, "RowHit")
	tintOnHover(hit, row :: Frame)

	local lastFire = 0
	local function openProfile()
		-- Activated and InputEnded can both land for one press; whichever arrives first wins.
		if os.clock() - lastFire < 0.3 then
			return
		end
		if WorldPanelInput.blocked() then
			return
		end
		local userId = row:GetAttribute("UserId")
		if typeof(userId) ~= "number" then
			return
		end
		lastFire = os.clock()
		local display = row:GetAttribute("DisplayName")
		local user = row:GetAttribute("Username")
		UiSound.play(UiSound.OPEN, 0.5)
		PlayerProfileController.openUserId(
			userId :: number,
			if typeof(display) == "string" then display else nil,
			if typeof(user) == "string" then user else nil
		)
	end

	-- Activated is NOT trusted on its own for a row. Unlike the tabs (which work), rows sit inside a
	-- ScrollingFrame with Active = true — it claims the press for drag-to-scroll, and a claimed press
	-- means Activated may never fire, which is indistinguishable from a dead button. InputBegan/Ended
	-- on the overlay still arrive whenever the press reached it at all, so the press is taken from
	-- whichever path delivers.
	local armed = false
	local function isPress(input: InputObject): boolean
		return input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
	end
	hit.InputBegan:Connect(function(input)
		if isPress(input) then
			armed = true
		end
	end)
	hit.InputEnded:Connect(function(input)
		if armed and isPress(input) then
			armed = false
			openProfile()
		end
	end)
	hit.MouseLeave:Connect(function()
		armed = false -- dragged off the row: that was a scroll, not a press
	end)
	hit.Activated:Connect(openProfile)
end

local boundPart: BasePart? = nil

local function bindBoard(): boolean
	local lobby = Workspace:FindFirstChild("Lobby")
	local folder = (lobby and lobby:FindFirstChild("Leaderboards", true))
		or Workspace:FindFirstChild("Leaderboards", true)
	local model = folder and folder:FindFirstChild(Config.StatBoardModel)
	local part = model and model:FindFirstChild("DisplaySurface")
	if not (part and part:IsA("BasePart")) then
		return false
	end
	local gui = part:FindFirstChild("LeaderboardDisplay")
	if not (gui and gui:IsA("SurfaceGui")) then
		return false
	end
	-- The whole point (see the header): input only exists while the part is queryable. Ownership of
	-- that flag passes to WorldPanelInput, which drops it while a lobby menu is open so the board
	-- can't be hovered or pressed from behind a panel. Local-only either way — the saved place
	-- property is left alone.
	boundPart = part :: BasePart
	WorldPanelInput.register(part :: BasePart, releaseHover)

	local tabsFrame = gui:FindFirstChild("Tabs")
	if tabsFrame then
		for i = 1, #Config.Boards do
			local tab = tabsFrame:FindFirstChild("Tab" .. i)
			if tab and tab:IsA("GuiObject") then
				bindTab(tab, i)
			end
		end
	end

	local holder = gui:FindFirstChild("DisplayHolder")
	local list = holder and holder:FindFirstChild("ScrollingFrame")
	if list and list:IsA("ScrollingFrame") then
		list.ScrollingEnabled = true
		-- The template stays parented inside the list it is painted into, so it must never be bound;
		-- it is the one child that is not a row. Bar thickness is left exactly as authored (0) — the
		-- wheel scrolls without it, and the board's art doesn't ship one.
		local template = list:FindFirstChild("UserSlot") :: GuiObject?
		for _, child in list:GetChildren() do
			if child:IsA("GuiObject") then
				bindRow(child, template)
			end
		end
		list.ChildAdded:Connect(function(child)
			if child:IsA("GuiObject") then
				bindRow(child, template)
			end
		end)
		-- The server hides this list for the duration of a repaint (so a tab swap can't be seen half
		-- applied). A row hidden under the cursor never sends MouseLeave, so its hover pose would stick.
		list:GetPropertyChangedSignal("Visible"):Connect(function()
			if not list.Visible then
				releaseHover()
			end
		end)
	end
	return true
end

function LeaderboardTabsController:Init() end

-- The board STREAMS: it arrives after the client boots, and driving far enough away replaces it with
-- a new instance on return — which would leave the tabs holding hit targets on a dead part and the
-- board silently uninteractive for the rest of the session. Bind on arrival, and re-arm the moment
-- the part we bound goes away. Polling only ever runs while nothing is bound, so a place with no
-- leaderboard (a match server) costs 30 lookups and then nothing.
local function watch()
	task.spawn(function()
		for _ = 1, 30 do
			if bindBoard() then
				local part = boundPart :: BasePart
				local conn: RBXScriptConnection
				conn = part.AncestryChanged:Connect(function()
					if not part:IsDescendantOf(Workspace) then
						conn:Disconnect()
						boundPart = nil
						watch()
					end
				end)
				return
			end
			task.wait(1)
		end
	end)
end

function LeaderboardTabsController:Start()
	watch()
end

return LeaderboardTabsController
