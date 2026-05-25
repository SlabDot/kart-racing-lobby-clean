--@title: ServerInit
--@author: wharkk
--@date: 04/22/26
--[[@description:
    Server entry point. Hands ServerScriptService.Services to the
    ModuleLoader which requires every child, calls :Init() on each,
    then :Start() on each (two sequential phases).

    Add new services by dropping a ModuleScript under
    ServerScriptService.Services, add :Init()/:Start() 
    and you're good to go!
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local ModuleLoader = require(ReplicatedStorage.ModuleLoader)

ModuleLoader.Start(ServerScriptService.Services)