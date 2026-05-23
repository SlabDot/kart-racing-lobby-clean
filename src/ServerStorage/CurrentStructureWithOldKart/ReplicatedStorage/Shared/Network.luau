--@title: network
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Thin wrapper over RemoteEvents and RemoteFunctions so callers never have
	to pre-declare remotes or reach into ReplicatedStorage. Remotes live in
	a single ReplicatedStorage.Events folder that this module lazily creates
	the first time it is required.

	Servers auto create a remote of the requested class on first access;
	clients wait for the server's instance to replicate in. Either side can
	then fire, invoke, or connect to it by name.

	USAGE:
		-- Fetch (or create) a raw instance if you need the object itself
		-- note: you need the remote object for both .OnServerInvoke and .OnClientInvoke
		Network.getRemoteEvent(name: string): RemoteEvent
		Network.getRemoteFunction(name: string): RemoteFunction

		-- Client -> server
		Network:FireServer(name: string, ...)
		Network:InvokeServer(name: string, ...): any

		-- Server -> client
		Network:FireClient(name: string, client: Player, ...)
		Network:FireAllClients(name: string, ...)
		Network:InvokeClient(name: string, client: Player, ...): any

		-- Signals for :Connect
		Network.OnServerEvent(name: string): RBXScriptSignal
		Network.OnClientEvent(name: string): RBXScriptSignal

	FEATURES:
		Lazy remote creation, no central registration step
		Server creates on demand, client waits for replication automatically
		Single Events folder under ReplicatedStorage keeps remotes discoverable
		Same name resolves to the same remote across the module's whole API
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = {}

local remotesFolder = ReplicatedStorage:FindFirstChild("Events")
if not remotesFolder then
	remotesFolder = Instance.new("Folder")
	remotesFolder.Name = "Events"
	remotesFolder.Parent = ReplicatedStorage
end

-- Returns a remote event or creates and returns a new one
local function getRemoteEvent(remoteName: string, remoteClassName: "RemoteEvent" | "RemoteFunction"?): RemoteEvent | RemoteFunction
	remoteClassName = remoteClassName or "RemoteEvent"
	
	local existing = remotesFolder:FindFirstChild(remoteName)
	if existing then
		return existing
	else
		if RunService:IsClient() then
			return remotesFolder:WaitForChild(remoteName)
		else
			local newEvent = Instance.new(remoteClassName)
			newEvent.Name = remoteName
			newEvent.Parent = remotesFolder
			return newEvent
		end
	end
end

function Network.getRemoteEvent(remoteName: string): RemoteEvent
	return getRemoteEvent(remoteName, "RemoteEvent")
end

function Network.getRemoteFunction(remoteName: string): RemoteFunction
	return getRemoteEvent(remoteName, "RemoteFunction")
end

function Network:FireServer(remoteName: string, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireServer(...)
end

function Network:InvokeServer(remoteName: string, ...)
	local remoteFunction = getRemoteEvent(remoteName, "RemoteFunction")
	return remoteFunction:InvokeServer(...)
end

function Network:FireClient(remoteName: string, client: Player, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireClient(client, ...)
end

function Network:FireAllClients(remoteName: string, ...)
	local remoteEvent = getRemoteEvent(remoteName)
	remoteEvent:FireAllClients(...)
end

function Network:InvokeClient(remoteName: string, client: Player, ...)
	local remoteFunction = getRemoteEvent(remoteName, "RemoteFunction")
	return remoteFunction:InvokeClient(client, ...)
end

function Network.OnServerEvent(remoteName: string): RBXScriptSignal
	local remoteEvent = getRemoteEvent(remoteName)
	return remoteEvent.OnServerEvent
end

function Network.OnClientEvent(remoteName: string): RBXScriptSignal
	local remoteEvent = getRemoteEvent(remoteName)
	return remoteEvent.OnClientEvent
end

return Network
