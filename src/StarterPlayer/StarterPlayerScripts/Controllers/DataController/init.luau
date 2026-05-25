--@title: DataController
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Client side wrapper for the Replica the DataService creates for the
	local player. Exposes generic Get on the current Data table plus
	OnChange subscriptions with dot or array path access, and fires
	Ready once the first replica arrives.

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

local Shared = ReplicatedStorage.Shared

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

function DataController:OnChange(path: {any} | string, listener: (new: any, old: any) -> ())
	if not replica then
		error("[DataController] OnChange called before data is ready. Use OnReady(fn) first.", 2)
	end
	return replica:OnSet(pathArray(path), listener)
end

function DataController:GetReplica(): any
	return replica
end

return DataController
