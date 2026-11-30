--!strict
-- My Little Aperture -- server entry point.
--
-- Bootstrap owns exactly three things:
--   1. build the logger
--   2. register services in one place (the only list of what exists)
--   3. start them in dependency order, and stop them cleanly
--
-- It contains no gameplay logic. If a behaviour belongs to the game, it belongs
-- in a service; Bootstrap only wires.

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

local Server = script.Parent
local ServicesFolder = Server:WaitForChild("Services")
local Infrastructure = Server:WaitForChild("Infrastructure")

local Logger = require(Infrastructure:WaitForChild("Logger"))
local ServiceRegistry = require(Infrastructure:WaitForChild("ServiceRegistry"))

local IS_STUDIO = RunService:IsStudio()
local DEBUG_ENABLED = IS_STUDIO and Config.Debug.Enabled

local logger = Logger.new(Logger.defaultLevel(), "MLA")

logger:Info("booting %s v%s (%s)", Config.Game.Name, Config.Game.Version, if IS_STUDIO then "Studio" else "Live")

-- One registry for the whole server. Services look each other up through it, so
-- no service module ever requires another service module directly.
local registry = ServiceRegistry.new(logger)

local SERVICE_ORDER = {
	"DataService",
	"PlayerService",
	"ApertureService",
	"ResourceService",
	"ProgressionService",
	"QuestService",
	"EconomyService",
	"WorldService",
	"NetworkingService",
}

for _, serviceName in ipairs(SERVICE_ORDER) do
	local moduleScript = ServicesFolder:FindFirstChild(serviceName)
	if moduleScript == nil then
		error(string.format("Bootstrap: service module %q is missing from Services", serviceName), 0)
	end

	local service = require(moduleScript)
	registry:Register(service)
end

-- Debug surfaces exist only in Studio, and only when enabled.
if DEBUG_ENABLED then
	local debugModule = ServicesFolder:FindFirstChild("DebugService")
	if debugModule ~= nil then
		registry:Register(require(debugModule))
	else
		logger:Warn("DebugService not found; debug surfaces disabled")
	end
end

local started, failedService = registry:Start()

if not started then
	logger:Error("startup aborted: %s failed to initialise", tostring(failedService))
	-- Refuse to run a half-initialised server: a partial service graph is worse
	-- than a clearly failed one.
	error(string.format("My Little Aperture failed to start (%s)", tostring(failedService)), 0)
end

logger:Info("%s is live — %d services running", Config.Game.Name, #registry:GetStatus())

if DEBUG_ENABLED then
	-- Late-bound so Bootstrap does not depend on the debug service existing.
	local debugService = if registry:Has("DebugService") then registry:Get("DebugService") else nil
	if debugService then
		task.defer(function()
			debugService.DumpServiceStatus()
			debugService.DumpPersistenceStatus()
		end)
	end
end

-- Graceful shutdown is handled by DataService's BindToClose (registered in its
-- Start). Services are stopped in reverse dependency order for tidiness.
game:BindToClose(function()
	task.wait(0.2)
	registry:Stop()
end)
