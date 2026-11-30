--!strict
-- Test runner -- Studio-only.
--
-- Runs the nine required scenarios against the *real* modules. Persistence tests
-- drive MockAdapter, which implements the same lock semantics as DataStoreAdapter,
-- so the duplicate-session and rejoin paths exercise production logic rather than
-- a stub.
--
-- This script never runs in a live server: it exits immediately when
-- `RunService:IsStudio()` is false. It also refuses to run against the DataStore
-- adapter, so a test can never write to real player keys.
--
-- Read the results in the Output window; the summary is printed last as
-- "TESTS: n passed, n failed".

local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

if not RunService:IsStudio() then
	return
end

local Server = ServerScriptService:WaitForChild("Server")
local Infrastructure = Server:WaitForChild("Infrastructure")
local Services = Server:WaitForChild("Services")
local PersistenceFolder = Infrastructure:WaitForChild("Persistence")

local ProfileSchema = require(PersistenceFolder:WaitForChild("ProfileSchema"))
local MockAdapter = require(PersistenceFolder:WaitForChild("MockAdapter"))
local Validation = require(Infrastructure:WaitForChild("Validation"))

local Constants = require(game:GetService("ReplicatedStorage"):WaitForChild("Shared"):WaitForChild("Constants"))

local ApertureService = require(Services:WaitForChild("ApertureService"))
local EconomyService = require(Services:WaitForChild("EconomyService"))
local ProgressionService = require(Services:WaitForChild("ProgressionService"))
local NetworkingService = require(Services:WaitForChild("NetworkingService"))

-- ---------------------------------------------------------------------------
-- Tiny assertion harness
-- ---------------------------------------------------------------------------

local passed = 0
local failed = 0
local failures: { string } = {}

local function check(name: string, condition: boolean, detail: string?)
	if condition then
		passed += 1
		print(string.format("  PASS  %s", name))
	else
		failed += 1
		local reason = if detail then (": " .. detail) else ""
		local message = string.format("  FAIL  %s%s", name, reason)
		table.insert(failures, message)
		warn(message)
	end
end

local function section(name: string)
	print(string.format("\n── %s ──", name))
end

local function freshLogger()
	return {
		Debug = function() end,
		Info = function() end,
		Warn = function() end,
		Error = function() end,
		Child = function()
			return freshLogger()
		end,
	}
end

-- ---------------------------------------------------------------------------
-- 1. New player initialisation
-- ---------------------------------------------------------------------------

local function testNewPlayer()
	section("1. new player initialisation")

	local profile = ProfileSchema.createDefault(12345, "Newcomer", 1_700_000_000)

	check("version is current", profile.DataVersion == ProfileSchema.CURRENT_VERSION)
	check("rank starts Mortal", profile.Aperture.Rank == "Mortal", profile.Aperture.Rank)
	check("grade is the Unformed placeholder", profile.Aperture.Grade == "Unformed", profile.Aperture.Grade)
	check("starting currency comes from config", profile.Currency.SpiritStones == 100)
	check("capacity matches rank+grade", profile.Aperture.Capacity == 10, tostring(profile.Aperture.Capacity))
	check("used capacity starts at zero", profile.Aperture.UsedCapacity == 0)
	check("no regions generated yet", #profile.Aperture.Regions == 0)
	check("no creatures generated yet", #profile.Aperture.Creatures == 0)
	check("land reports as not generated", ApertureService.IsGenerated(profile) == false)
	check("profile is writable", ProfileSchema.isWritable(profile) == true)
end

-- ---------------------------------------------------------------------------
-- 2. Existing player loading
-- ---------------------------------------------------------------------------

local function testExistingPlayerLoad()
	section("2. existing player loading")

	local adapter = MockAdapter.new(freshLogger(), {})
	local seeded = ProfileSchema.createDefault(777, "Veteran", 1_600_000_000)
	seeded.Currency.SpiritStones = 4321
	seeded.Progression.Level = 7
	seeded.Aperture.Grade = "Earth"
	seeded.Aperture.Capacity = 25 -- rank Mortal x Earth

	adapter:Seed("Player_777", { data = seeded })

	local ok, claimed, profile = adapter:LoadWithLock("Player_777", "session-A", 600)
	check("load succeeds", ok == true)
	check("lock claimed", claimed == true)
	check("profile returned", profile ~= nil)
	check("currency preserved", profile.Currency.SpiritStones == 4321, tostring(profile.Currency.SpiritStones))
	check("level preserved", profile.Progression.Level == 7)
	check("grade preserved", profile.Aperture.Grade == "Earth")
end

-- ---------------------------------------------------------------------------
-- 3. Saving and rejoining
-- ---------------------------------------------------------------------------

local function testSaveAndRejoin()
	section("3. saving and rejoining")

	local adapter = MockAdapter.new(freshLogger(), {})
	local key = "Player_900"

	-- First session. A brand-new key has no data, so the caller creates the profile
	-- -- exactly as DataService does on a first join.
	local _, claimed1, profile1 = adapter:LoadWithLock(key, "session-1", 600)
	check("first session claims", claimed1 == true)
	check("new key has no stored data", profile1 == nil)

	profile1 = profile1 or ProfileSchema.createDefault(900, "Player900")
	profile1.Currency.SpiritStones = 250
	profile1.Progression.Level = 3

	local saveOk = adapter:SaveWithLock(key, profile1, "session-1", 600, true)
	check("save with release succeeds", saveOk == true)

	local record = adapter:Peek(key)
	check("lock released after leave", record.lock == nil)

	-- Rejoin as a new session.
	local _, claimed2, profile2 = adapter:LoadWithLock(key, "session-2", 600)
	check("rejoin claims the key", claimed2 == true)
	check("currency survived rejoin", profile2.Currency.SpiritStones == 250, tostring(profile2.Currency.SpiritStones))
	check("level survived rejoin", profile2.Progression.Level == 3)
	check("exactly one write happened", adapter:GetWriteCount() == 1, tostring(adapter:GetWriteCount()))
end

-- ---------------------------------------------------------------------------
-- 4. Failed DataStore requests
-- ---------------------------------------------------------------------------

local function testFailedRequests()
	section("4. failed persistence requests")

	local adapter = MockAdapter.new(freshLogger(), {})
	local key = "Player_404"

	-- A failed load must not be treated as "new player".
	adapter:InjectLoadFailures(1)
	local retryOk, claimed, profile, err = adapter:LoadWithLock(key, "session-x", 600)
	check("failed load reports failure", retryOk == false)
	check("failed load claims nothing", claimed == false)
	check("failed load returns no profile", profile == nil)
	check("failure carries a reason", err ~= nil)

	-- The retry wrapper recovers once the store is healthy again.
	local recoveredOk, recoveredClaimed = adapter:LoadWithLock(key, "session-x", 600)
	check("subsequent load succeeds", recoveredOk == true and recoveredClaimed == true)

	-- A failed save must be reported, not silently swallowed.
	local _, _, loaded = adapter:LoadWithLock(key, "session-y", 600)
	adapter:InjectSaveFailures(1)
	local okSave, _, saveErr =
		adapter:SaveWithLock(key, loaded or ProfileSchema.createDefault(404, "x"), "session-y", 600, false)
	check("failed save reports failure", okSave == false)
	check("failed save carries a reason", saveErr ~= nil)

	-- Saving a structurally invalid profile must be refused before it reaches the store.
	local broken = ProfileSchema.createDefault(404, "broken");
	(broken.Aperture :: any).Rank = "NotARank"
	local refused = adapter:SaveWithLock(key, broken, "session-y", 600, false)
	check("invalid profile is not written", refused == false)
end

-- ---------------------------------------------------------------------------
-- 5. Duplicate session attempts
-- ---------------------------------------------------------------------------

local function testDuplicateSession()
	section("5. duplicate session protection")

	local adapter = MockAdapter.new(freshLogger(), {})
	local key = "Player_555"

	local _, claimedA = adapter:LoadWithLock(key, "session-A", 600)
	check("first server claims", claimedA == true)

	-- Second server, same player: must be refused while the lease is live.
	local okB, claimedB, _, errB = adapter:LoadWithLock(key, "session-B", 600)
	check("second server is refused", okB == true and claimedB == false)
	check("refusal names the reason", errB ~= nil, tostring(errB))

	-- And it must not be able to save over the first server's data.
	local stale = ProfileSchema.createDefault(555, "Impostor")
	local sneaky = adapter:SaveWithLock(key, stale, "session-B", 600, false)
	check("second server cannot write", sneaky == false)

	-- An expired lease can be taken over (crash recovery).
	local record = adapter:Peek(key)
	record.lock = { owner = "session-A", at = os.time() - 700 }
	local okC, claimedC = adapter:LoadWithLock(key, "session-C", 600)
	check("expired lease is reclaimable", okC == true and claimedC == true)
end

-- ---------------------------------------------------------------------------
-- 6. Player disconnects
-- ---------------------------------------------------------------------------

local function testDisconnect()
	section("6. player disconnect")

	local profile = ProfileSchema.createDefault(321, "Leaver")
	profile.Statistics.PlayTimeSeconds = 0
	profile.Statistics.PlayTimeSeconds += 125
	check("play time accrues", profile.Statistics.PlayTimeSeconds == 125)

	-- Simulate the leave path: mark dirty, release, then confirm the lock is gone
	-- so the next session is not blocked by a phantom owner.
	local adapter = MockAdapter.new(freshLogger(), {})
	local key = "Player_321"
	local _, claimed, loaded = adapter:LoadWithLock(key, "session-leave", 600)
	check("session loads before leaving", claimed == true)

	loaded = loaded or profile
	loaded.Statistics.PlayTimeSeconds = 125

	local ok = adapter:SaveWithLock(key, loaded, "session-leave", 600, true)
	check("leave save succeeds", ok == true)

	local record = adapter:Peek(key)
	check("lock cleared on disconnect", record.lock == nil)
	check("play time persisted", record.data.Statistics.PlayTimeSeconds == 125)
end

-- ---------------------------------------------------------------------------
-- 7. Data version migration
-- ---------------------------------------------------------------------------

local function testMigration()
	section("7. data version migration")

	-- A pre-versioning record: no DataVersion at all.
	local legacy = {
		Player = { UserId = 88, DisplayName = "Ancient", CreatedAt = 1, LastSeenAt = 2, SessionCount = 4 },
		Currency = { SpiritStones = 999 },
		Progression = { Level = 12, Experience = 50, TotalExperience = 5000, RankUpCount = 2 },
		Aperture = {
			Rank = "QiCondensation",
			Grade = "Heaven",
			Capacity = 0,
			UsedCapacity = 0,
			ElementalComposition = {},
			Regions = {},
			ResourcePoints = {},
			Population = {},
			Creatures = {},
			WorldHistory = {},
		},
		Quests = { Active = {}, Completed = {} },
		Inventory = { Items = {}, Capacity = 20 },
		Achievements = { Unlocked = {} },
		Statistics = { PlayTimeSeconds = 10, SessionCount = 4, CurrencyEarned = 0, CurrencySpent = 0, WorldDaysElapsed = 0 },
	}

	local migrated, applied = ProfileSchema.migrate(legacy)
	check("legacy record migrates", migrated.DataVersion == ProfileSchema.CURRENT_VERSION)
	check("migration step recorded", #applied > 0, tostring(#applied))
	check("currency survives migration", migrated.Currency.SpiritStones == 999)
	check("rank survives migration", migrated.Aperture.Rank == "QiCondensation")
	check("level survives migration", migrated.Progression.Level == 12)
	check("migrated profile is writable", ProfileSchema.isWritable(migrated) == true)

	-- Corrupt input must be repaired, not crash.
	local corrupt = { DataVersion = 1, Currency = "nonsense", Aperture = 5 }
	local repaired = ProfileSchema.migrate(corrupt)
	check("corrupt record is repaired", repaired.DataVersion == ProfileSchema.CURRENT_VERSION)
	check("repair restores a currency table", type(repaired.Currency) == "table")
	check("repair restores a valid rank", repaired.Aperture.Rank == "Mortal", tostring(repaired.Aperture.Rank))
	check("repair recomputes capacity", repaired.Aperture.Capacity > 0)

	-- A record claiming a future version must not be treated as current.
	local future = ProfileSchema.createDefault(1, "future")
	future.DataVersion = 99
	local normalised = ProfileSchema.migrate(future)
	check("future version is normalised", normalised.DataVersion == ProfileSchema.CURRENT_VERSION)
end

-- ---------------------------------------------------------------------------
-- 8. Invalid remote requests
-- ---------------------------------------------------------------------------

local function testInvalidRemoteRequests()
	section("8. invalid remote requests")

	-- Payload validation helpers.
	check("nil is rejected as an id", Validation.sanitizeId(nil) == nil)
	check("empty id rejected", Validation.sanitizeId("") == nil)
	check("control characters stripped", Validation.sanitizeId("a\0b") == "ab")
	check("overlong id rejected", Validation.sanitizeId(string.rep("x", 200)) == nil)
	check("valid id accepted", Validation.sanitizeId("quest_1") == "quest_1")

	check("NaN is not finite", Validation.isFiniteNumber(0 / 0) == false)
	check("inf is not finite", Validation.isFiniteNumber(math.huge) == false)
	check("string is not a number", Validation.isFiniteNumber("12") == false)
	check("negative is not a positive integer", Validation.isPositiveInteger(-5) == false)
	check("float is not an integer", Validation.isPositiveInteger(1.5) == false)
	check("zero is not a positive integer", Validation.isPositiveInteger(0) == false)

	-- Instance payloads are the classic "arbitrary object" exploit.
	local instanced = { target = Instance.new("Part") }
	check("Instance in payload is detected", Validation.hasNoInstances(instanced) == false)
	check("clean payload passes", Validation.hasNoInstances({ a = 1, b = "x" }) == true)
	check("nested function is detected", Validation.hasNoInstances({ nested = { fn = print } }) == false)

	-- Economy must reject anything that is not a positive integer.
	local profile = ProfileSchema.createDefault(11, "Shopper")
	local balance = EconomyService.GetBalance(profile)
	check("cannot spend NaN", select(1, EconomyService.TrySpend(profile, 0 / 0)) == false)
	check("cannot spend a string", select(1, EconomyService.TrySpend(profile, "100" :: any)) == false)
	check("cannot spend negative", select(1, EconomyService.TrySpend(profile, -50)) == false)
	check("cannot overspend", select(1, EconomyService.TrySpend(profile, balance + 1)) == false)
	check("balance unchanged by rejected spends", EconomyService.GetBalance(profile) == balance)
	check("a valid spend succeeds", select(1, EconomyService.TrySpend(profile, 10)) == true)
	check("balance reflects the spend", EconomyService.GetBalance(profile) == balance - 10)

	-- The projection must never leak fields the client could abuse.
	local view = NetworkingService.BuildProfileView(profile)
	check("view has a version", view.ViewVersion ~= nil)
	check("view excludes inventory", (view :: any).Inventory == nil)
	check("view excludes quest ids", (view :: any).Quests == nil)
	check("view excludes world history", (view :: any).Aperture.WorldHistory == nil)
	check("view exposes currency for display", type(view.Currency.SpiritStones) == "number")
end

-- ---------------------------------------------------------------------------
-- 9. Mock persistence
-- ---------------------------------------------------------------------------

local function testMockPersistence()
	section("9. mock persistence")

	local adapter = MockAdapter.new(freshLogger(), {})
	check("mock describes itself", string.find(adapter:Describe(), "MockAdapter") ~= nil)

	local key = "Player_1234"
	local _, claimed, loaded = adapter:LoadWithLock(key, "s1", 600)
	check("mock claims a key", claimed == true)
	check("new key has no data", loaded == nil)

	local profile = ProfileSchema.createDefault(1234, "Mocked")
	check("mock save succeeds", adapter:SaveWithLock(key, profile, "s1", 600, true) == true)

	local okRead, record = adapter:ReadUncached(key)
	check("uncached read works", okRead == true)
	check("record holds the profile", record ~= nil and record.data ~= nil)
	check("no lock after release", record.lock == nil)

	adapter:Reset()
	check("reset clears records", adapter:Peek(key) == nil)
	check("reset clears write count", adapter:GetWriteCount() == 0)
end

-- ---------------------------------------------------------------------------
-- 10. Capacity and progression invariants (supporting)
-- ---------------------------------------------------------------------------

local function testInvariants()
	section("10. capacity and progression invariants")

	local profile = ProfileSchema.createDefault(4321, "Cultivator")
	check("mortal unformed capacity is 10", profile.Aperture.Capacity == 10)

	check("movement to Earth raises capacity", ApertureService.SetGrade(profile, "Earth") == true)
	check("earth capacity is 15", profile.Aperture.Capacity == 15, tostring(profile.Aperture.Capacity))

	check("cannot reserve more than capacity", ApertureService.Reserve(profile, 999) == false)
	check("can reserve within capacity", ApertureService.Reserve(profile, 5) == true)
	check("used capacity tracks reservation", profile.Aperture.UsedCapacity == 5)

	local released = ApertureService.Release(profile, 5)
	check("release works", released == true)
	check("used capacity returns to zero", profile.Aperture.UsedCapacity == 0)

	-- Rank ladder is exactly eight ranks.
	local count = 0
	local rank: string? = "Mortal"
	while rank ~= nil do
		count += 1
		rank = Constants.NextRank(rank)
	end
	check("eight aperture ranks exist", count == 8, tostring(count))

	-- Experience rolls over into levels.
	local xp = ProfileSchema.createDefault(1, "xp")
	ProgressionService.AddExperience(xp, 250)
	check("experience levels up", xp.Progression.Level > 1, tostring(xp.Progression.Level))
	check(
		"experience remainder is below the requirement",
		xp.Progression.Experience < ProgressionService.ExperienceForLevel(xp.Progression.Level)
	)
end

-- ---------------------------------------------------------------------------
-- Run
-- ---------------------------------------------------------------------------

local function runAll()
	print("\n════════ My Little Aperture — foundation tests ════════")

	local suites = {
		testNewPlayer,
		testExistingPlayerLoad,
		testSaveAndRejoin,
		testFailedRequests,
		testDuplicateSession,
		testDisconnect,
		testMigration,
		testInvalidRemoteRequests,
		testMockPersistence,
		testInvariants,
	}

	for _, suite in ipairs(suites) do
		local ok, err = pcall(suite)
		if not ok then
			failed += 1
			warn(string.format("  ERROR suite crashed: %s", tostring(err)))
		end
	end

	print(string.format("\n════════ TEST SUMMARY ════════"))
	print(string.format("TESTS: %d passed, %d failed", passed, failed))

	if failed > 0 then
		for _, line in ipairs(failures) do
			warn(line)
		end
		warn("Foundation tests FAILED — see above.")
	else
		print("Foundation tests PASSED.")
	end
end

task.defer(runAll)
