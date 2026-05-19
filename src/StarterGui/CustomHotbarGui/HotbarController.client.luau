local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local StarterGui = game:GetService("StarterGui")

local player = Players.LocalPlayer
local character = player.Character or player.CharacterAdded:Wait()
local backpack = player:WaitForChild("Backpack")

local gui = script.Parent
local frame = gui:WaitForChild("HotbarContainer") 

-- 🎯 THE FIX: Look INSIDE the script for the master copy
local template = script:WaitForChild("TemplateSquare")

-- 🛑 Force hide default hotbar
task.spawn(function()
	local success = false
	while not success do
		success = pcall(function()
			StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Backpack, false)
		end)
		task.wait(0.5)
	end
end)

local keyMap = {
	[Enum.KeyCode.One] = 1, [Enum.KeyCode.Two] = 2, [Enum.KeyCode.Three] = 3,
	[Enum.KeyCode.Four] = 4, [Enum.KeyCode.Five] = 5, [Enum.KeyCode.Six] = 6,
	[Enum.KeyCode.Seven] = 7, [Enum.KeyCode.Eight] = 8, [Enum.KeyCode.Nine] = 9,
	[Enum.KeyCode.Zero] = 10
}

local toolSlots, toolOrder, updating = {}, {}, false

-- 🎒 EQUIP LOGIC
local function equipTool(i)
	local tool = toolSlots[i]
	if not tool or not tool.Parent then return end

	local char = player.Character
	if not char then return end
	local humanoid = char:FindFirstChildOfClass("Humanoid")

	if humanoid then
		if tool.Parent == char then
			humanoid:UnequipTools()
		else
			humanoid:EquipTool(tool)
		end
	end
end

-- 🔄 REFRESH LOGIC
local function refresh()
	if updating then return end
	updating = true

	-- 1. Clear UI (Safe to clear everything because Template is inside the script)
	for _, slot in ipairs(frame:GetChildren()) do
		if slot:IsA("TextButton") or slot:IsA("ImageButton") then 
			slot:Destroy() 
		end
	end

	toolSlots = {}

	-- 2. Clean up toolOrder
	for i = #toolOrder, 1, -1 do
		local t = toolOrder[i]
		if not t or (t.Parent ~= backpack and (not player.Character or t.Parent ~= player.Character)) then
			table.remove(toolOrder, i)
		end
	end

	-- 3. Add new tools
	local seen = {}
	for _, tool in ipairs(toolOrder) do seen[tool] = true end

	local currentSources = {backpack}
	if player.Character then table.insert(currentSources, player.Character) end

	for _, src in ipairs(currentSources) do
		for _, t in ipairs(src:GetChildren()) do
			if t:IsA("Tool") and not seen[t] then
				table.insert(toolOrder, t)
				seen[t] = true
			end
		end
	end

	-- 4. Check equipped tool
	local equippedTool = nil
	if player.Character then
		equippedTool = player.Character:FindFirstChildOfClass("Tool")
	end

	-- 5. Create UI Slots
	for i, tool in ipairs(toolOrder) do
		if i > 10 then break end

		local slot = template:Clone()

		slot.Visible = true 
		slot.Name = "Slot" .. i
		slot.LayoutOrder = i 
		slot.Text = tool.Name

		local numLabel = slot:FindFirstChild("NumberLabel")
		if numLabel then
			numLabel.Text = tostring(i % 10 == 0 and 0 or i)
		end

		-- Visual State
		if tool == equippedTool then
			slot.BackgroundColor3 = Color3.fromRGB(100, 200, 100)
			slot.BackgroundTransparency = 0.4
		else
			slot.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
			slot.BackgroundTransparency = 0.7
		end

		slot.Parent = frame
		toolSlots[i] = tool
		slot.MouseButton1Click:Connect(function() 
			equipTool(i) 
		end)
	end

	updating = false
end

-- 📡 Inventory Watcher
local function watch(char)
	if not char then return end
	backpack.ChildAdded:Connect(function() task.defer(refresh) end)
	backpack.ChildRemoved:Connect(function() task.defer(refresh) end)
	char.ChildAdded:Connect(function() task.defer(refresh) end)
	char.ChildRemoved:Connect(function() task.defer(refresh) end)
end

-- ⌨️ Keyboard Input
UIS.InputBegan:Connect(function(input, gp)
	if gp then return end
	local i = keyMap[input.KeyCode]
	if i then equipTool(i) end
end)

player.CharacterAdded:Connect(function(c)
	character = c
	watch(c)
	refresh()
end)

watch(character)
refresh()