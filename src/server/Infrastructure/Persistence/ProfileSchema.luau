--!strict
-- The persisted profile schema: defaults, migration and repair.
--
-- This module is the only place that knows what a *new* profile looks like and
-- how an old one becomes a current one. It is pure data logic with no DataStore
-- access, which is what makes migration unit-testable.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")

local Config = require(Shared:WaitForChild("Config"))
local Constants = require(Shared:WaitForChild("Constants"))
local Types = require(Shared:WaitForChild("Types"))
local Utilities = require(Shared:WaitForChild("Utilities"))

local ProfileSchema = {}

ProfileSchema.CURRENT_VERSION = 1

-- A brand-new profile. The Blessed Land is deliberately NOT generated here:
-- rank is Mortal, grade is the Unformed placeholder, and every world collection
-- is empty. The generation phase fills them in later.
function ProfileSchema.createDefault(userId: number, displayName: string, now: number?): Types.Profile
	local timestamp = now or os.time()
	local rank = Config.Aperture.StartingRank
	local grade = Config.Aperture.DefaultGrade

	return {
		DataVersion = ProfileSchema.CURRENT_VERSION,
		Player = {
			UserId = userId,
			DisplayName = displayName,
			CreatedAt = timestamp,
			LastSeenAt = timestamp,
			SessionCount = 0,
		},
		Currency = {
			SpiritStones = Config.Economy.StartingSpiritStones,
		},
		Progression = {
			Level = 1,
			Experience = 0,
			TotalExperience = 0,
			RankUpCount = 0,
		},
		Aperture = {
			Rank = rank,
			Grade = grade,
			Capacity = Constants.CapacityFor(rank, grade),
			UsedCapacity = 0,
			ElementalComposition = {},
			InnateCharacteristic = nil,
			Regions = {},
			ResourcePoints = {},
			Population = {},
			Creatures = {},
			WorldHistory = {},
		},
		Quests = {
			Active = {},
			Completed = {},
		},
		Inventory = {
			Items = {},
			Capacity = Config.Inventory.StartingCapacity,
		},
		Achievements = {
			Unlocked = {},
		},
		Statistics = {
			PlayTimeSeconds = 0,
			SessionCount = 0,
			CurrencyEarned = 0,
			CurrencySpent = 0,
			WorldDaysElapsed = 0,
		},
	}
end

-- Fills in any field that a corrupt or partially-written record is missing,
-- without ever discarding data that is present. `repair` is intentionally
-- conservative: it clamps nonsense, it does not invent progress.
function ProfileSchema.repair(profile: any): (Types.Profile, { string })
	local issues: { string } = {}

	-- Corrupt data can make `profile.Player` a number or a string; indexing those
	-- throws, so the identity is read defensively before anything else runs.
	local rawUserId = 0
	if type(profile) == "table" and type(profile.Player) == "table" then
		rawUserId = Utilities.toFiniteInteger(profile.Player.UserId, 0)
	end

	local defaults = ProfileSchema.createDefault(rawUserId, "Unknown")

	local function ensure(path: string, current: any, fallback: any): any
		if current == nil or type(current) ~= type(fallback) then
			issues[#issues + 1] = path
			return Utilities.deepCopy(fallback)
		end
		return current
	end

	local repaired: any = profile or {}
	repaired.DataVersion = Utilities.toFiniteInteger(repaired.DataVersion, 0)

	for _, field in
		{ "Player", "Currency", "Progression", "Aperture", "Quests", "Inventory", "Achievements", "Statistics" }
	do
		repaired[field] = ensure(field, repaired[field], (defaults :: any)[field])
	end

	-- Numeric fields that must never be negative or non-finite.
	repaired.Currency.SpiritStones = math.max(0, Utilities.toFiniteInteger(repaired.Currency.SpiritStones, 0))
	repaired.Progression.Level = math.max(1, Utilities.toFiniteInteger(repaired.Progression.Level, 1))
	repaired.Progression.Experience = math.max(0, Utilities.toFiniteInteger(repaired.Progression.Experience, 0))
	repaired.Progression.TotalExperience = math.max(0, Utilities.toFiniteInteger(repaired.Progression.TotalExperience, 0))
	repaired.Progression.RankUpCount = math.max(0, Utilities.toFiniteInteger(repaired.Progression.RankUpCount, 0))

	local aperture = repaired.Aperture
	if not Constants.IsValidRank(aperture.Rank) then
		issues[#issues + 1] = "Aperture.Rank"
		aperture.Rank = Config.Aperture.StartingRank
	end
	if not Constants.IsValidGrade(aperture.Grade) then
		issues[#issues + 1] = "Aperture.Grade"
		aperture.Grade = Config.Aperture.DefaultGrade
	end

	aperture.Capacity =
		math.max(0, Utilities.toFiniteInteger(aperture.Capacity, Constants.CapacityFor(aperture.Rank, aperture.Grade)))
	aperture.UsedCapacity = math.max(0, Utilities.toFiniteInteger(aperture.UsedCapacity, 0))
	if aperture.UsedCapacity > aperture.Capacity then
		issues[#issues + 1] = "Aperture.UsedCapacity"
		aperture.UsedCapacity = aperture.Capacity
	end

	for _, collection in { "Regions", "ResourcePoints", "Population", "Creatures", "WorldHistory" } do
		if type(aperture[collection]) ~= "table" then
			issues[#issues + 1] = "Aperture." .. collection
			aperture[collection] = {}
		end
	end
	if type(aperture.ElementalComposition) ~= "table" then
		aperture.ElementalComposition = {}
	end
	if type(aperture.InnateCharacteristic) ~= "string" then
		aperture.InnateCharacteristic = nil
	end

	repaired.Inventory.Capacity =
		math.max(0, Utilities.toFiniteInteger(repaired.Inventory.Capacity, Config.Inventory.StartingCapacity))
	if type(repaired.Inventory.Items) ~= "table" then
		repaired.Inventory.Items = {}
	end

	repaired.Statistics.PlayTimeSeconds = math.max(0, Utilities.toFiniteInteger(repaired.Statistics.PlayTimeSeconds, 0))
	repaired.Statistics.SessionCount = math.max(0, Utilities.toFiniteInteger(repaired.Statistics.SessionCount, 0))
	repaired.Statistics.CurrencyEarned = math.max(0, Utilities.toFiniteInteger(repaired.Statistics.CurrencyEarned, 0))
	repaired.Statistics.CurrencySpent = math.max(0, Utilities.toFiniteInteger(repaired.Statistics.CurrencySpent, 0))
	repaired.Statistics.WorldDaysElapsed = math.max(0, Utilities.toFiniteInteger(repaired.Statistics.WorldDaysElapsed, 0))

	repaired.DataVersion = ProfileSchema.CURRENT_VERSION
	return repaired :: Types.Profile, issues
end

-- Migration steps, keyed by the version being migrated *from*. Each step must be
-- idempotent-safe: it runs once per load, and a crash between steps must not
-- corrupt the record because the whole chain is applied in memory before the next
-- save.
local MIGRATIONS: { [number]: (any) -> any } = {
	-- v0 -> v1: records written before versioning existed. They may already carry
	-- the v1 shape, so this only normalises and stamps the version.
	[0] = function(profile: any): any
		profile.DataVersion = 1
		return profile
	end,
	-- Future migrations go here, e.g. [1] = function(p) ... p.DataVersion = 2 end.
}

-- Migrates a loaded record to the current version. Returns the profile and the
-- list of versions applied (useful in logs and tests).
function ProfileSchema.migrate(raw: any): (Types.Profile, { number })
	local applied: { number } = {}
	local profile = raw

	if type(profile) ~= "table" then
		return ProfileSchema.createDefault(0, "Unknown"), applied
	end

	local version = Utilities.toFiniteInteger(profile.DataVersion, 0)

	-- Guard against a record claiming a *newer* version than this build knows
	-- about: refuse to "migrate" backwards and let repair normalise it.
	if version > ProfileSchema.CURRENT_VERSION then
		profile.DataVersion = ProfileSchema.CURRENT_VERSION
		version = ProfileSchema.CURRENT_VERSION
	end

	while version < ProfileSchema.CURRENT_VERSION do
		local step = MIGRATIONS[version]
		if step == nil then
			break
		end
		profile = step(profile)
		table.insert(applied, version)
		version = Utilities.toFiniteInteger(profile.DataVersion, version + 1)
	end

	local repaired = ProfileSchema.repair(profile)
	return repaired, applied
end

-- Structural sanity check used before a write. Returns true when the profile is
-- safe to persist; a failure here means we must NOT write (writing would replace
-- good remote data with something broken).
function ProfileSchema.isWritable(profile: any): (boolean, string?)
	if type(profile) ~= "table" then
		return false, "profile is not a table"
	end
	if profile.DataVersion ~= ProfileSchema.CURRENT_VERSION then
		return false, "profile version is not current"
	end
	if type(profile.Player) ~= "table" or type(profile.Player.UserId) ~= "number" then
		return false, "profile.Player.UserId missing"
	end
	if not Constants.IsValidRank(profile.Aperture.Rank) then
		return false, "invalid aperture rank"
	end
	if type(profile.Currency.SpiritStones) ~= "number" then
		return false, "currency missing"
	end
	return true, nil
end

return ProfileSchema
