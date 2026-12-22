--!strict

local Lute = require "../../src/lute"

type Files = {
	exists: (path: string) -> boolean,
	fileType: (path: string) -> string,
	listDirectory: typeof(Lute.fixture.files.listDirectory),
}

return function(files: { [string]: string }): { host: Lute.FixturePlaceHost, files: Files }
	local base, disk = Lute.fixture.host, Lute.fixture.files
	return {
		host = {
			readFile = function(path: string): string
				return files[path] or base.readFile(path)
			end,
			compile = base.compile,
			load = base.load,
			encodeJson = base.encodeJson,
			decodeJson = base.decodeJson,
		},
		files = {
			exists = function(path: string): boolean
				return files[path] ~= nil or disk.exists(path)
			end,
			fileType = function(path: string): string
				return if files[path] ~= nil then "file" else disk.fileType(path)
			end,
			listDirectory = disk.listDirectory,
		},
	}
end
