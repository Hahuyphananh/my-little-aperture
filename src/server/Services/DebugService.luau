--!strict
-- DebugService -- development-only diagnostics.
--
-- Registered by Bootstrap only when running in Studio with `Config.Debug.Enabled`.
-- It is never constructed in a live server, so its cost there is exactly zero.
--
-- Provides: profile inspection, load/save status, service initialisation status,
-- and a way to seed test player data without touching real records (it only
-- operates on the in-session profile, which the mock adapter keeps in memory).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")

local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))
local Utilities = require(Shared:WaitForChild("Utilities"))

local Infrastructure = script.Parent.Parent:WaitForChild("Infrastructure")
local PersistenceFolder = Infrastructure:WaitForChild("Persistence")
local ProfileSchema = require(PersistenceFolder:WaitForChild("ProfileSchema"))

local EconomyService = require(script.Parent:WaitForChild("EconomyService"))
local DataService = require(script.Parent:WaitForChild("DataService"))

local DebugService = {}
DebugService.Name = "DebugService"
DebugService.Dependencies = { "DataService", "NetworkingService" }

local logger: any = nil
local registry: any = nil

function DebugService.Init(serviceRegistry: any)
	registry = serviceRegistry
	logger = serviceRegistry:GetLogger():Child("Debug")
end

function DebugService.Start()
	logger:Info("debug surfaces enabled (Studio only)")
end

-- Service initialisation + persistence mode, one line per service.
function DebugService.DumpServiceStatus(): { { name: string, state: string } }
	local rows = registry:GetStatus()
	for _, row in ipairs(rows) do
		logger:Info("service %-18s %s", row.name, row.state)
	end
	return rows
end

-- Human-readable profile inspection. Returns a multi-line string so it can be
-- printed to the Output window or asserted on in tests.
function DebugService.InspectProfile(player: Player): string
	local profile: Types.Profile? = DataService.GetProfile(player)
	if profile == nil then
		return string.format("%s: no profile loaded", player.Name)
	end

	local session = DataService.GetSession(player)
	local aperture = profile.Aperture

	local lines = {
		string.format("── %s (%d) ──", profile.Player.DisplayName, profile.Player.UserId),
		string.format("  DataVersion      %d", profile.DataVersion),
		string.format("  Rank / Grade     %s / %s", aperture.Rank, aperture.Grade),
		string.format("  Capacity         %d used / %d total", aperture.UsedCapacity, aperture.Capacity),
		string.format("  Currency         %s spirit stones", Utilities.formatNumber(profile.Currency.SpiritStones)),
		string.format("  Level / XP       %d / %d", profile.Progression.Level, profile.Progression.Experience),
		string.format("  Regions          %d", Utilities.countArray(aperture.Regions)),
		string.format("  Resource points  %d", Utilities.countArray(aperture.ResourcePoints)),
		string.format("  Creatures        %d", Utilities.countArray(aperture.Creatures)),
		string.format("  Play time        %s", Utilities.formatDuration(profile.Statistics.PlayTimeSeconds)),
		string.format("  Sessions         %d", profile.Player.SessionCount),
	}

	if session ~= nil then
		lines[#lines + 1] =
			string.format("  Loaded / failed  %s / %s", tostring(session.Loaded), tostring(session.LoadFailed))
		lines[#lines + 1] = string.format("  Dirty            %s", tostring(session.Dirty))
		lines[#lines + 1] = string.format("  Save failures    %d", session.ConsecutiveFailures)
	end

	return table.concat(lines, "\n")
end

function DebugService.PrintProfile(player: Player)
	print(DebugService.InspectProfile(player))
end

-- Load/save status across the whole server.
function DebugService.DumpPersistenceStatus()
	local status = DataService.GetStatus()
	local info = DataService.GetPersistenceInfo()
	logger:Info(
		"persistence mode=%s players=%d loaded=%d dirty=%d",
		tostring(info and info.mode),
		status.playerCount,
		status.loadedCount,
		status.dirtyCount
	)
end

-- Grants test currency to the current in-memory profile. Studio-only by
-- construction (this service is not registered elsewhere), and it still refuses
-- to run against the live DataStore adapter so a test can never alter real data.
function DebugService.GrantTestCurrency(player: Player, amount: number): (boolean, string)
	local info = DataService.GetPersistenceInfo()
	if info == nil or info.mode ~= "mock" then
		return false, "refused: test data requires the mock adapter"
	end

	local profile = DataService.GetProfile(player)
	if profile == nil then
		return false, "no profile loaded"
	end

	local ok, balance = EconomyService.Add(profile, math.floor(amount))
	if not ok then
		return false, "invalid amount"
	end

	DataService.MarkDirty(player)
	return true, string.format("balance is now %d", balance)
end

-- Restores a player's in-session profile to a brand-new state, for re-testing
-- first-join flows without restarting the server.
function DebugService.ResetTestProfile(player: Player): boolean
	local info = DataService.GetPersistenceInfo()
	if info == nil or info.mode ~= "mock" then
		return false
	end
	local profile = DataService.GetProfile(player)
	if profile == nil then
		return false
	end

	local fresh = ProfileSchema.createDefault(player.UserId, player.Name, os.time())

	for key, value in pairs(fresh) do
		profile[key] = value
	end

	DataService.MarkDirty(player)
	return true
end

return DebugService
