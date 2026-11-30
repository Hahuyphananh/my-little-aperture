--!strict
-- EconomyService -- the only code allowed to change a currency balance.
--
-- Every mutation is integer-only and bounded. A negative balance is impossible
-- because `TrySpend` checks before it subtracts, and the check and the subtraction
-- happen in the same synchronous block with no yield in between, so two rapid
-- spends cannot both pass the check.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")

local Types = require(Shared:WaitForChild("Types"))

local Infrastructure = script.Parent.Parent:WaitForChild("Infrastructure")
local Validation = require(Infrastructure:WaitForChild("Validation"))

local EconomyService = {}
EconomyService.Name = "EconomyService"
EconomyService.Dependencies = {}

-- Upper bound per single grant/spend. Anything larger is treated as a bug or an
-- exploit attempt rather than a legitimate transaction.
local MAX_TRANSACTION = 1_000_000_000

function EconomyService.Init(_registry: any) end

function EconomyService.GetBalance(profile: Types.Profile): number
	return profile.Currency.SpiritStones
end

function EconomyService.CanAfford(profile: Types.Profile, amount: number): boolean
	if not Validation.isPositiveInteger(amount) then
		return false
	end
	return profile.Currency.SpiritStones >= amount
end

-- Adds currency and records it in lifetime statistics. Returns the new balance.
function EconomyService.Add(profile: Types.Profile, amount: number): (boolean, number, string?)
	if not Validation.isPositiveInteger(amount) or amount > MAX_TRANSACTION then
		return false, profile.Currency.SpiritStones, Validation.Codes.InvalidPayload
	end

	profile.Currency.SpiritStones += amount
	profile.Statistics.CurrencyEarned += amount
	return true, profile.Currency.SpiritStones, nil
end

-- Spends currency atomically. Returns (ok, newBalance, code).
function EconomyService.TrySpend(profile: Types.Profile, amount: number): (boolean, number, string?)
	if not Validation.isPositiveInteger(amount) or amount > MAX_TRANSACTION then
		return false, profile.Currency.SpiritStones, Validation.Codes.InvalidPayload
	end

	-- Claim before any other work: no yield exists between check and apply, so
	-- this pair cannot interleave with a second request.
	if profile.Currency.SpiritStones < amount then
		return false, profile.Currency.SpiritStones, Validation.Codes.InsufficientFunds
	end

	profile.Currency.SpiritStones -= amount
	profile.Statistics.CurrencySpent += amount
	return true, profile.Currency.SpiritStones, nil
end

-- Sets an absolute balance. Server-internal only: used by migration/repair and
-- admin tooling, never reachable from a remote.
function EconomyService.SetBalance(profile: Types.Profile, balance: number): boolean
	if not Validation.isNonNegativeInteger(balance) or balance > MAX_TRANSACTION then
		return false
	end
	profile.Currency.SpiritStones = balance
	return true
end

return EconomyService
