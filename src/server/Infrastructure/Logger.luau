--!strict
-- Structured logging with levels and a context tag.
--
-- One logger is created by Bootstrap and shared; every service receives it
-- through `Init(registry)` rather than calling `print` directly, so output has a
-- consistent shape and can be filtered by level.

local Config = require(game:GetService("ReplicatedStorage"):WaitForChild("Shared"):WaitForChild("Config"))

export type Level = "Debug" | "Info" | "Warn" | "Error"

export type Logger = {
	Debug: (message: string, ...any) -> (),
	Info: (message: string, ...any) -> (),
	Warn: (message: string, ...any) -> (),
	Error: (message: string, ...any) -> (),
	Child: (context: string) -> Logger,
	GetContext: () -> string,
}

local LEVEL_ORDER: { [string]: number } = {
	Debug = 1,
	Info = 2,
	Warn = 3,
	Error = 4,
}

local function render(...: any): string
	local packed = table.pack(...)
	if packed.n == 0 then
		return ""
	end
	local parts = {}
	for index = 1, packed.n do
		local value = packed[index]
		parts[index] = if type(value) == "table" then "<table>" else tostring(value)
	end
	return " " .. table.concat(parts, " ")
end

-- Creates a logger. `minimumLevel` is the lowest level that is emitted.
local function create(minimumLevel: string?, context: string?): Logger
	local minimum = LEVEL_ORDER[minimumLevel or "Info"] or LEVEL_ORDER.Info
	local tag = context or "MLA"

	local function emit(level: Level, message: string, ...: any)
		if (LEVEL_ORDER[level] or 0) < minimum then
			return
		end
		local line = string.format("[%s][%s] %s%s", tag, level, message, render(...))
		if level == "Debug" or level == "Info" then
			print(line)
		else
			warn(line)
		end
	end

	local logger = {} :: Logger

	function logger.Debug(message: string, ...: any)
		emit("Debug", message, ...)
	end

	function logger.Info(message: string, ...: any)
		emit("Info", message, ...)
	end

	function logger.Warn(message: string, ...: any)
		emit("Warn", message, ...)
	end

	function logger.Error(message: string, ...: any)
		emit("Error", message, ...)
	end

	function logger.Child(childContext: string): Logger
		return create(minimumLevel, string.format("%s:%s", tag, childContext))
	end

	function logger.GetContext(): string
		return tag
	end

	return logger
end

local function defaultLevel(): string
	local RunService = game:GetService("RunService")
	if not RunService:IsStudio() then
		return "Info"
	end
	return Config.Debug.LogLevel
end

return {
	new = create,
	defaultLevel = defaultLevel,
}
