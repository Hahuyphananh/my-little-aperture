--!strict
-- Input validation and the shared result envelope.
--
-- Every remote handler funnels client input through these helpers *before* any
-- gameplay service sees it. Validation is ordered cheapest-first: type, shape,
-- finiteness, length, allowlist membership. Only then does expensive work run.

local Config = require(game:GetService("ReplicatedStorage"):WaitForChild("Shared"):WaitForChild("Config"))
local Utilities = require(game:GetService("ReplicatedStorage"):WaitForChild("Shared"):WaitForChild("Utilities"))

local Validation = {}

-- Error codes are a stable contract: the client may localise on them, and tests
-- assert on them. Never change a code's meaning, only add new ones.
Validation.Codes = table.freeze({
	OK = "OK",
	InvalidPayload = "InvalidPayload",
	InvalidType = "InvalidType",
	RateLimited = "RateLimited",
	NotReady = "NotReady",
	NotLoaded = "NotLoaded",
	Unauthorised = "Unauthorised",
	NotFound = "NotFound",
	InsufficientFunds = "InsufficientFunds",
	CapacityExceeded = "CapacityExceeded",
	InternalError = "InternalError",
})

-- Builds a successful result.
function Validation.ok<T>(data: T?): { ok: boolean, code: string, message: string?, data: T? }
	return { ok = true, code = Validation.Codes.OK, data = data }
end

-- Builds a failed result with a stable code and a human-readable message.
function Validation.err(code: string, message: string?): { ok: boolean, code: string, message: string }
	return { ok = false, code = code, message = message or code }
end

function Validation.isFiniteNumber(value: any): boolean
	if type(value) ~= "number" then
		return false
	end
	if value ~= value or value == math.huge or value == -math.huge then
		return false
	end
	return true
end

function Validation.isPositiveInteger(value: any): boolean
	return Validation.isFiniteNumber(value) and value > 0 and value % 1 == 0
end

function Validation.isNonNegativeInteger(value: any): boolean
	return Validation.isFiniteNumber(value) and value >= 0 and value % 1 == 0
end

-- Sanitises a client-supplied identifier. Returns nil for anything that is not a
-- short, control-character-free string, so callers can reject with a code rather
-- than propating junk into gameplay logic.
function Validation.sanitizeId(value: any): string?
	return Utilities.sanitizeString(value, Config.Networking.MaxStringLength)
end

function Validation.isArray(value: any): boolean
	if type(value) ~= "table" then
		return false
	end
	local count = 0
	for _ in pairs(value) do
		count += 1
	end
	return count == #value
end

function Validation.isPlainTable(value: any): boolean
	return type(value) == "table" and typeof(value) ~= "Instance"
end

-- Rejects any payload containing an Instance or a function. A remote that accepts
-- an Instance invites the "arbitrary object" class of exploit, so we make it
-- impossible here rather than relying on each handler.
function Validation.hasNoInstances(value: any, depth: number?): boolean
	local currentDepth = depth or 0
	if currentDepth > 12 then
		return false
	end
	if typeof(value) == "Instance" or type(value) == "function" then
		return false
	end
	if type(value) ~= "table" then
		return true
	end
	for key, item in pairs(value) do
		if typeof(key) == "Instance" or type(key) == "function" then
			return false
		end
		if not Validation.hasNoInstances(item, currentDepth + 1) then
			return false
		end
	end
	return true
end

-- Validates that a number is an integer within [minimum, maximum].
function Validation.integerInRange(value: any, minimum: number, maximum: number): boolean
	if not Validation.isFiniteNumber(value) or value % 1 ~= 0 then
		return false
	end
	return value >= minimum and value <= maximum
end

return table.freeze(Validation)
