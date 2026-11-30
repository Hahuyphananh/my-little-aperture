--!strict
-- Static configuration for My Little Aperture.
--
-- This module holds *tunable values only*: no logic, no state, no engine access.
-- It is frozen so an accidental write becomes an immediate error rather than a
-- silent divergence between server and client copies.
--
-- Numeric balance tables live in `Constants` (the single source of truth for
-- rank/grade maths) so the same capacity formula is never restated here.

local Config = table.freeze({
	Game = table.freeze({
		Name = "My Little Aperture",
		Version = "0.1.0",
		-- Bumped whenever the persisted schema changes shape. Must match
		-- ProfileSchema.CURRENT_VERSION; the test suite asserts they agree.
		SchemaVersion = 1,
	}),

	Persistence = table.freeze({
		-- Store name. Scope is appended per environment so Studio test sessions
		-- can never touch a live key.
		StoreName = "MLA_PlayerProfiles",
		-- Studio runs against an in-memory adapter unless this is false.
		UseMockInStudio = true,
		AutosaveIntervalSeconds = 120,
		-- Must exceed AutosaveIntervalSeconds + worst-case shutdown (30 s).
		LeaseSeconds = 600,
		MaxLoadAttempts = 4,
		RetryBaseDelaySeconds = 2,
		-- A save that fails this many times in a row is reported loudly.
		MaxConsecutiveSaveFailures = 5,
	}),

	Economy = table.freeze({
		StartingSpiritStones = 100,
	}),

	Aperture = table.freeze({
		StartingRank = "Mortal",
		-- Placeholder until the generation phase assigns a real grade.
		DefaultGrade = "Unformed",
		StartingInnateCharacteristic = nil :: string?,
	}),

	Inventory = table.freeze({
		StartingCapacity = 20,
	}),

	Networking = table.freeze({
		-- Token bucket applied at the remote boundary, per player, per remote.
		BucketCapacity = 10,
		BucketRefillPerSecond = 5,
		MaxStringLength = 64,
	}),

	Debug = table.freeze({
		-- Development-only surfaces (debug service, verbose logging, test runner).
		-- Bootstrap forces this off when not in Studio regardless of this value.
		Enabled = true,
		LogLevel = "Debug",
	}),
})

return Config
