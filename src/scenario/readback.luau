--!strict

export type Names = { read folder: string, read run: string, read results: string, read done: string }
export type Sink<N> = {
	read createFolder: (string) -> N,
	read writeString: (N, string, string) -> (),
	read writeBool: (N, string, boolean) -> (),
}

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

return { write = write }
