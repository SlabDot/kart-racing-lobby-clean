cam = game.Workspace.CurrentCamera
local MarketplaceService = game:GetService("MarketplaceService")
local LOG = "[TrollUi]"
print(LOG, "LocalScript loaded")

local button = script.Parent.Parent:WaitForChild("LeftHudGui"):WaitForChild("Frame"):WaitForChild("Troll")
local title  = script.Parent:WaitForChild("Troll"):WaitForChild("Spectate"):WaitForChild("Username"):WaitForChild("TextLabel") 
local prev   = script.Parent:WaitForChild("Troll"):WaitForChild("Spectate"):WaitForChild("Previous") 
local nex    = script.Parent:WaitForChild("Troll"):WaitForChild("Spectate"):WaitForChild("Next")
local trols  = script.Parent:WaitForChild("Troll"):WaitForChild("Buttons")

local p      = game.Players.LocalPlayer
local spectating

task.wait(1)

local IDs = {
	["Fire"] = game.ReplicatedStorage.RemoteEvents.TrollEvent.IDs.Fire.Value,
	["Jumpscare"] = game.ReplicatedStorage.RemoteEvents.TrollEvent.IDs.Jumpscare.Value,
	["Clown"] = game.ReplicatedStorage.RemoteEvents.TrollEvent.IDs.Clown.Value,
}
print(LOG, "Resolved IDs — Fire:", IDs.Fire, "Jumpscare:", IDs.Jumpscare, "Clown:", IDs.Clown)
local targetValue = script.Parent:FindFirstChild("Target")
print(LOG, "Target StringValue present under TrollUi?", targetValue ~= nil,
	targetValue and ("initial value='" .. tostring(targetValue.Value) .. "'") or "")

title.Text = p.Name

function get()
	for _,v in pairs(game.Players:GetPlayers())do
		if v.Name == title.Text then
			return(_)
		end
	end
end

----------------------- FUNCTIONS 

function updateTarget()
	print(LOG, "updateTarget -> firing TrollEvent for target:", spectating and spectating.Name)
	game.ReplicatedStorage.RemoteEvents.TrollEvent:FireServer(spectating.Name)
end

-- Returns the list of players who are valid spectate targets (everyone except LocalPlayer)
local function getOthers()
	local others = {}
	for _, v in game.Players:GetPlayers() do
		if v ~= p then
			table.insert(others, v)
		end
	end
	return others
end

-- Pick a target by stepping `step` positions (+1 / -1) through the others list,
-- anchored on whoever is currently in the title. Always skips LocalPlayer.
local function pickTarget(step)
	local others = getOthers()
	if #others == 0 then
		return nil
	end

	-- Find current index in `others`, by matching the title text
	local currentIdx = 0
	for i, v in others do
		if v.Name == title.Text then
			currentIdx = i
			break
		end
	end

	local nextIdx
	if currentIdx == 0 then
		-- Not currently pointing at anyone in the list (e.g. title shows self). Start at first/last.
		nextIdx = step >= 0 and 1 or #others
	else
		nextIdx = ((currentIdx - 1 + step) % #others) + 1
	end

	return others[nextIdx]
end

local function setSpectate(target)
	if target == nil then
		spectating = nil
		title.Text = "No players"
		if p.Character and p.Character:FindFirstChildOfClass("Humanoid") then
			cam.CameraSubject = p.Character:FindFirstChildOfClass("Humanoid")
		end
		return
	end

	spectating = target
	title.Text = target.Name
	if target.Character and target.Character:FindFirstChildOfClass("Humanoid") then
		cam.CameraSubject = target.Character:FindFirstChildOfClass("Humanoid")
	end
end

function openOrClose()
	script.Parent.Troll.Visible = not script.Parent.Troll.Visible

	if script.Parent.Troll.Visible then
		-- Opening: auto-start spectating someone (never self)
		setSpectate(pickTarget(1))
	else
		-- Closing: stop spectating, camera back to self
		spectating = nil
		title.Text = p.Name
		if p.Character and p.Character:FindFirstChildOfClass("Humanoid") then
			cam.CameraSubject = p.Character:FindFirstChildOfClass("Humanoid")
		end
	end
end

script.Parent.Troll.Close.MouseButton1Click:Connect(function()
	openOrClose()
end)
button.MouseButton1Click:Connect(function()
	openOrClose()
end)

-------------------- TROLLS

for _,TrollButton in pairs(trols:GetChildren()) do
	if TrollButton:IsA("ImageButton") then
		print(LOG, "Hooked troll button:", TrollButton.Name, "ID:", IDs[TrollButton.Name])
		TrollButton.MouseButton1Click:Connect(function()
			print(LOG, TrollButton.Name, "clicked. spectating=", spectating and spectating.Name or "nil")
			if spectating == nil then
				warn(LOG, TrollButton.Name, "ignored — no spectate target selected")
				return
			end
			local id = IDs[TrollButton.Name]
			if not id or id == 0 then
				warn(LOG, TrollButton.Name, "missing/zero product ID:", id)
				return
			end
			updateTarget()
			print(LOG, TrollButton.Name, "PromptProductPurchase id=", id, "target=", spectating.Name)
			MarketplaceService:PromptProductPurchase(p, id)
		end)
	end
end

MarketplaceService.PromptProductPurchaseFinished:Connect(function(userId, productId, purchased)
	for name, id in IDs do
		if id == productId then
			print(LOG, "PromptProductPurchaseFinished", name, "productId=", productId, "purchased=", purchased)
			return
		end
	end
end)

-------------------- SPECTATE

function alternate(v)
	setSpectate(pickTarget(v))
end


prev.MouseButton1Click:connect(function()
	alternate(-1)
end)

nex.MouseButton1Click:connect(function()
	alternate(1)
end)
