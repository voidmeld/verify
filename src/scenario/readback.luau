--!strict

local Opaque = require "../core/opaque"

export type Names = { read folder: string, read run: string, read results: string, read done: string }
export type Sink<N> = {
	read createFolder: (string) -> N,
	read writeString: (N, string, string) -> (),
	read writeBool: (N, string, boolean) -> (),
}

local put = Opaque.value(function(object: { [string]: unknown }, key: string, value: unknown)
	object[key] = value
end)
local call = Opaque.value(
	function(object: { [string]: (...unknown) -> ...unknown }, method: string, ...: unknown): unknown
		return (object[method](object, ...))
	end
)

local function childrenOf<N>(parent: N): { read [string]: N }
	return setmetatable({}, {
		__index = function(_, name: string): unknown
			return (Opaque.invoke(call, parent, "FindFirstChild", name))
		end,
	})
end

local function write<N>(sink: Sink<N>, names: Names, runId: string, payload: string?): N
	local folder = sink.createFolder(names.folder)
	sink.writeBool(folder, names.done, false)
	sink.writeString(folder, names.run, runId)
	sink.writeString(folder, names.results, payload or "")
	if payload ~= nil then
		sink.writeBool(folder, names.done, true)
	end
	return folder
end

local function instances<N>(create: (className: string, parent: nil) -> N, parent: N): Sink<N>
	local function place(within: N, className: string, name: string, value: unknown): N
		local found = Opaque.invoke(call, within, "FindFirstChild", name)
		if found ~= nil and Opaque.invoke(call, found, "IsA", className) ~= true then
			error(("the readback needs a %s named %s, but another object has that name"):format(className, name), 0)
		end
		local object = if found ~= nil then childrenOf(within)[name] else create(className, nil)
		if value ~= nil then
			Opaque.invoke(put, object, "Value", value)
		end
		if found == nil then
			Opaque.invoke(put, object, "Name", name)
			Opaque.invoke(put, object, "Parent", within)
		end
		return object
	end
	return {
		createFolder = function(name: string): N
			return place(parent, "Folder", name, nil)
		end,
		writeString = function(folder: N, name: string, value: string)
			place(folder, "StringValue", name, value)
		end,
		writeBool = function(folder: N, name: string, value: boolean)
			place(folder, "BoolValue", name, value)
		end,
	}
end

return { write = write, instances = instances }
