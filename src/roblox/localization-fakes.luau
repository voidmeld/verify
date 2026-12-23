--!strict
local Env = require "./environment-types"
local Hidden = require "./hidden-state"

export type Entry = { Key: string?, Source: string?, Context: string?, Values: { [string]: string }? }
export type Translator = {
	LocaleId: string,
	FormatByKey: (Translator, key: string, arguments: { [string | number]: unknown }?) -> string,
	Translate: (Translator, context: unknown, text: string) -> string,
}

local EMPTY: { Entry } = {}
local function copyEntries(entries: { Entry }): { Entry }
	local out: { Entry } = {}
	for _, e in entries do
		out[#out + 1] = {
			Key = e.Key,
			Source = e.Source,
			Context = e.Context,
			Values = if e.Values then table.clone(e.Values) else {},
		}
	end
	return out
end
local function format(text: string, args: { [string | number]: unknown }?): string
	if args == nil then
		return text
	end
	return (
		string.gsub(text, "{([%w_]+)}", function(name: string): string
			local i = tonumber(name)
			local v = if i ~= nil then args[i] else args[name]
			return if v ~= nil then tostring(v) else "{" .. name .. "}"
		end)
	)
end
local attachTables = Hidden.registry<<{ Entry }>>("localization entries", function(e: { Entry }): { Entry }
	return table.clone(e)
end)

local function attach(env: Env.Environment)
	local tables = attachTables(env)
	env.fake("LocalizationTable.SetEntries", function(obj: Env.Instance, entries: { Entry })
		assert(type(entries) == "table", "SetEntries expects a table of entries")
		tables[obj] = copyEntries(entries)
		env.hiddenChanged(obj, "localization entries")
	end)
	env.fake("LocalizationTable.GetEntries", function(obj: Env.Instance): { Entry }
		return copyEntries(tables[obj] or EMPTY)
	end)
	env.fake("LocalizationTable.GetTranslator", function(obj: Env.Instance, locale: string): Translator
		local function tr(e: Entry): string
			return (if e.Values then e.Values[locale] else nil) or e.Source or ""
		end
		return {
			LocaleId = locale,
			FormatByKey = function(_: Translator, key: string, args: { [string | number]: unknown }?): string
				for _, e in tables[obj] or EMPTY do
					if e.Key == key then
						return format(tr(e), args)
					end
				end
				error(`LocalizationTable has no entry for key {key}`, 2)
			end,
			Translate = function(_: Translator, _: unknown, text: string): string
				for _, e in tables[obj] or EMPTY do
					if e.Source == text then
						return tr(e)
					end
				end
				return text
			end,
		}
	end)
end

return { attach = attach }
