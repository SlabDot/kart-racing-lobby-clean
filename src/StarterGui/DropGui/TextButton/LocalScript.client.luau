local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local dropEvent = Remotes.DropItemEvent
local button = script.Parent
local player = Players.LocalPlayer

button.Visible = false
print("🔍 Drop Button Scanner: ONLINE!")

local function getDrillItemCount()
	local searchTargets = workspace:FindFirstChild("SpawnedVehicles") and workspace.SpawnedVehicles:GetChildren() or workspace:GetChildren()

	for _, obj in ipairs(searchTargets) do
		-- 1. Does it have "drill" in the name?
		if obj:IsA("Model") and string.find(string.lower(obj.Name), "drill") then

			-- 2. Is it owned by the local player?
			if tostring(obj:GetAttribute("Owner")) == tostring(player.UserId) then

				local dropzone = obj:FindFirstChild("Dropzone", true)

				-- 3. If the Dropzone has loaded over the network, count the items!
				if dropzone then
					local count = 0
					for _, item in ipairs(dropzone:GetChildren()) do
						if item:GetAttribute("SourceFolder") then 
							count += 1 
						end
					end
					return count, obj
				end

				-- Note: If we are here, the drill exists but the Dropzone hasn't loaded yet.
				-- We just quietly ignore it. The loop will catch it in the next 0.5 seconds!
			end
		end
	end
	return 0, nil
end

-- 👀 Constantly watch the drill
task.spawn(function()
	while task.wait(0.5) do
		local count = getDrillItemCount()

		if count > 0 then
			if not button.Visible then 
				print("✅ Brainrot detected in drill! Showing button.")
				button.Visible = true 
			end
		else
			if button.Visible then 
				print("💨 Drill is empty! Hiding button.")
				button.Visible = false 
			end
		end
	end
end)

-- 🗑️ THE EJECT BUTTON CLICK
button.MouseButton1Click:Connect(function()
	local count = getDrillItemCount()
	if count > 0 then
		print("🤾 Ejecting item!")
		button.Visible = false 
		dropEvent:FireServer()
	end
end)