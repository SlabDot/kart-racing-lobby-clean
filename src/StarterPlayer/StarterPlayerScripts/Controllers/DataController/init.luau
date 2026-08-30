--@title: DataController
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Client wrapper for the local player's DataService Replica. Generic Get over the
	Data table, OnChange subscriptions (dot or array path), fires Ready on first
	replica.

	API:
		DataController:IsReady(): boolean
		DataController:OnReady(fn): fires fn now if already ready
		DataController:Get(path)
		DataController:GetAll(): whole Data table
		DataController:OnChange(path, (new, old) -> ())
		DataController:GetReplica(): raw Replica
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts

local Replica = require(script:WaitForChild("ReplicaClient"))
local Signal = require(Shared:WaitForChild("Signal"))

local function pathArray(path: {any} | string): {any}
	if type(path) == "string" then return { path } end
	return path
end

local function getByPath(root: any, path: {any}): any
	local t = root
	for i = 1, #path do
		if type(t) ~= "table" then return nil end
		t = t[path[i]]
		if t == nil then return nil end
	end
	return t
end

local DataController = {}
DataController.Ready = Signal.New()

local replica: any = nil
local isReady = false
local player = Players.LocalPlayer

function DataController:Init()
	Replica.OnNew("PlayerData", function(newReplica: any)
		if newReplica.Tags.UserId ~= player.UserId then return end
		replica = newReplica
		isReady = true
		DataController.Ready:Fire()
	end)
end

function DataController:Start()
	Replica.RequestData()
end

function DataController:IsReady(): boolean
	return isReady
end

function DataController:OnReady(fn: () -> ())
	if isReady then
		task.spawn(fn)
		return
	end
	local conn
	conn = DataController.Ready:Connect(function()
		conn:Disconnect()
		fn()
	end)
end

function DataController:Get(path: {any} | string): any
	if not replica then return nil end
	return getByPath(replica.Data, pathArray(path))
end

function DataController:GetAll(): any
	if not replica then return nil end
	return replica.Data
end

-- Fires for a write AT `path` and for any write BENEATH it. Replica keys its own set listeners on the
-- exact joined path, so a subscription to a branch ("Ranked") heard nothing from the leaf writes that
-- move it ("Ranked.Trophies") -- a panel bound to the branch simply never repainted. `new`/`old` are
-- only meaningful for the exact path; a deeper write hands the listener nothing and expects it to
-- re-read what it needs.
function DataController:OnChange(path: {any} | string, listener: (new: any, old: any) -> ())
	if not replica then
		error("[DataController] OnChange called before data is ready. Use OnReady(fn) first.", 2)
	end
	local keys = pathArray(path)
	local exact = replica:OnSet(keys, listener)
	local prefix = table.concat(keys, ".") .. "."
	local deeper = replica:OnChange(function(_action, changed: {any})
		if #changed > #keys and (table.concat(changed, ".") .. "."):sub(1, #prefix) == prefix then
			listener(nil, nil)
		end
	end)
	return {
		Disconnect = function()
			exact:Disconnect()
			deeper:Disconnect()
		end,
	}
end

function DataController:GetReplica(): any
	return replica
end

return DataController
