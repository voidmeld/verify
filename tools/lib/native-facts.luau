--!strict

local fs = require "@std/fs"
local json = require "@std/json"
local Core = require "../../src/core"
local Lute = require "../../src/lute"
local Faces = require "./text-faces"
local Labels = require "../../tests/fixtures/text-label-cases"
local LABEL_READINGS = require "../../tests/fixtures/text-label-readings"
local DEVICE_READINGS = require "./device-readings"
local NativeCode = require "./native-code"

export type Reported = { report: Core.Report?, problem: string? }
export type Session = {
	read execute: (datamodel: string, code: string) -> { ok: boolean, text: string?, detail: string? },
	read play: (start: boolean) -> { ok: boolean, detail: string? },
	read ready: (datamodel: string, seconds: number) -> { ok: boolean, detail: string? },
	read report: (datamodel: string, code: string, runId: string) -> Reported,
}
export type Options = {
	directory: string,
	log: (line: string) -> (),
	faces: { Faces.Face }?,
	characters: { string }?,
	texts: { string }?,
	labels: { Labels.Case }?,
	devices: { string }?,
}

local ROOT = "VerifyNativeFacts"
local MODELS: { "Client" | "Edit" } = { "Client", "Edit" }
local ROOTS = { "src/core" }
local MODULES = { "tools/lib/text-capture.luau" }

local function quoted(value: unknown): string
	return string.format("%q", Lute.encode(value))
end

local STEADY = [==[
local function steady(probes, measure)
 local params = Instance.new("GetTextBoundsParams")
 local function widths()
  local found = {}
  for index, probe in probes do
   params.Font, params.Text, params.Size, params.Width = probe.font, probe.text, 100, 0
   found[index] = game:GetService("TextService"):GetTextBoundsAsync(params).X
  end
  return table.concat(found, " ")
 end
 for _ = 1, 4 do
  local before, same = widths(), 0
  while same < 4 do
   task.wait(0.25)
   local now = widths()
   same = if now == before then same + 1 else 0
   before = now
  end
  local measured = measure()
  if widths() == before then
   params:Destroy()
   return measured, before
  end
 end
 error("a font was still loading while its characters were measured, four times in a row; run the capture again")
end
]==]

local function reported(name: string, runId: string, body: string): string
	return NativeCode(
		ROOT,
		([==[
local http = game:GetService("HttpService")
local runId = %q
local root = game:GetService("ReplicatedStorage").%s
local Core = require(root.src.core)
local harness = Core.createHarness {now = os.clock}
%s
harness:case(%q, function(check)
%s
end)
return http:JSONEncode({runId = runId, report = harness:run {
 executor = "native-facts",
 environment = {engineVersion = version()},
 attachments = {maxBytes = 16000000, maxTotalBytes = 16000000},
}})
]==]):format(runId, ROOT, STEADY, name, body)
	)
end

local MEASURE = [==[
 local request = http:JSONDecode(%s)
 local params = Instance.new("GetTextBoundsParams")
 check:defer(function() params:Destroy() end)
 params.Font = Font.new(request.family, Enum.FontWeight[request.weight], Enum.FontStyle[request.style])
 local service = game:GetService("TextService")
 local function bounds(text, size, limit)
  params.Text, params.Size, params.Width = text, size, limit
  local value = service:GetTextBoundsAsync(params)
  return value.X, value.Y
 end
 local fallback = Font.new(request.fallback, params.Font.Weight, params.Font.Style)
 local text = table.concat(request.characters)
 local probes = {{font = fallback, text = text}, {font = params.Font, text = text}}
 local slice = os.clock()
 local host = {
  bounds = bounds,
  pause = function()
   if os.clock() - slice > 0.05 then
    task.wait()
    slice = os.clock()
   end
  end,
 }
]==]

local CAPTURE = [==[
 local Capture = require(root.tools.lib["text-capture"])
 local captured, widths = steady(probes, function()
  return Capture.capture(host, request.characters, request.texts)
 end)
 captured.probe = widths
 check:attach("facts.json", "application/json", http:JSONEncode(captured))
]==]

local COMPARE = [==[
 local Conformance = require(root.tools.lib["text-conformance"])
 local Metrics = require(root.src.roblox["text-metrics"])
 local data = http:JSONDecode(require(root[".lute"].tmp["native-facts"][request.name]))
 local comparison = steady(probes, function()
  return Conformance.compare(host, Metrics.create(data), data.tokens, request.texts)
 end)
 comparison.engineVersion = data.engineVersion
 comparison.description = Conformance.describe(comparison)
 check:attach("facts.json", "application/json", http:JSONEncode(comparison))
]==]

local LABELS = [==[
 local casesJson, settleSeconds = %s, 1
 check:attach("facts.json", "application/json", (function()
%s
 end)())
]==]

local function artifact(report: Core.Report?, problem: string?): (string?, string?)
	if report == nil then
		return nil, problem or "Studio returned no report"
	end
	local result = report.results[1]
	if result == nil or result.status ~= "passed" then
		return nil, Core.format(report)
	end
	for _, entry in result.artifacts do
		if entry.name == "facts.json" and entry.content ~= nil then
			return entry.content, nil
		end
	end
	return nil, "Studio returned no facts"
end

local function engineVersion(report: Core.Report?): string
	local version = if report ~= nil then report.environment.engineVersion else nil
	assert(type(version) == "string" and version ~= "", "the capture names no engine version")
	return version
end

local SCALE = [==[
 local params = Instance.new("GetTextBoundsParams")
 check:defer(function() params:Destroy() end)
 params.Font = Font.new(%q)
 local Capture = require(root.tools.lib["text-capture"])
 local host = {pause = function() end}
 function host.bounds(text, size, limit)
  params.Text, params.Size, params.Width = text, size, limit
  local value = game:GetService("TextService"):GetTextBoundsAsync(params)
  return value.X, value.Y
 end
 local scale = steady({{font = params.Font, text = Capture.SEPARATOR}}, function()
  return Capture.displayScale(host)
 end)
 check:attach("facts.json", "application/json", http:JSONEncode(scale))
]==]

local function displayScale(session: Session): (number?, string?)
	local runId = "native-scale"
	local reply = session.report("Client", reported("display scale", runId, SCALE:format(Faces.FALLBACK)), runId)
	local facts, problem = artifact(reply.report, reply.problem)
	if facts == nil then
		return nil, problem
	end
	return tonumber(facts), nil
end

local function wrapped(version: string, facts: string): json.Object
	return json.object { engineVersion = version, facts = json.deserialize(facts) }
end

export type Outcome = { failed: (label: string, detail: string?) -> (), failures: { string } }

local function outcome(log: (line: string) -> ()): Outcome
	local failures: { string } = {}
	return {
		failures = failures,
		failed = function(label: string, detail: string?)
			table.insert(failures, label .. ": " .. tostring(detail))
			log(label .. ": FAILED " .. tostring(detail))
		end,
	}
end

local function enter(session: Session, datamodel: "Client" | "Edit"): (boolean, string?)
	local toggled = session.play(datamodel == "Client")
	local reply = if toggled.ok then session.ready(datamodel, 90) else toggled
	return reply.ok, reply.detail
end

local function measureFace(session: Session, options: Options, face: Faces.Face, body: string): (json.Object?, string?)
	local runId = "native-face-" .. face.name
	local request = quoted {
		name = face.name,
		family = face.family,
		fallback = Faces.FALLBACK,
		weight = face.weight,
		style = face.style,
		characters = options.characters or Faces.CHARACTERS,
		texts = options.texts or Faces.TEXTS,
	}
	local reply = session.report("Client", reported(face.name, runId, MEASURE:format(request) .. body), runId)
	local facts, problem = artifact(reply.report, reply.problem)
	if facts == nil then
		return nil, problem
	end
	return wrapped(engineVersion(reply.report), facts), nil
end

local function captureFace(session: Session, options: Options, face: Faces.Face): (json.Object?, string?)
	return measureFace(session, options, face, CAPTURE)
end

local function compareFace(session: Session, options: Options, face: Faces.Face): (json.Object?, string?)
	return measureFace(session, options, face, COMPARE)
end

local function captureLabels(session: Session, cases: { Labels.Case }): (json.Object?, string?)
	local runId = "native-labels"
	local body = LABELS:format(quoted(cases), LABEL_READINGS)
	local reply = session.report("Client", reported("text labels", runId, body), runId)
	local facts, problem = artifact(reply.report, reply.problem)
	if facts == nil then
		return nil, problem
	end
	local result = wrapped(engineVersion(reply.report), facts)
	local readings = assert(json.asArray(result.facts))
	if #readings ~= #cases then
		return nil, ("Studio returned %d of %d label readings"):format(#readings, #cases)
	end
	return result, nil
end

local function readDevice(session: Session, datamodel: string, id: string): (json.Object?, string?)
	local reply = session.execute(
		datamodel,
		("local deviceId, isClient = %q, %s\n"):format(id, tostring(datamodel == "Client")) .. DEVICE_READINGS
	)
	local parsed, value = pcall(function(): json.Object
		return assert(json.asObject(json.deserialize(reply.text or "")))
	end)
	if not reply.ok or not parsed then
		return nil, reply.detail or reply.text
	end
	return value, nil
end

local function deviceIds(session: Session): ({ string }?, string?)
	local listed = session.execute(
		"Client",
		[==[
local simulator = game:GetService("StudioDeviceSimulatorService")
local ids = {}
for _, id in simulator:GetDeviceListAsync() do
 local info = simulator:GetDeviceInfoAsync(id)
 if not info.IsCustom and info.DeviceForm.Name ~= "VR" then table.insert(ids, id) end
end
return game:GetService("HttpService"):JSONEncode(ids)
]==]
	)
	local parsed, found = pcall(function(): { string }
		local ids: { string } = {}
		for _, id in assert(json.asArray(json.deserialize(listed.text or ""))) do
			table.insert(ids, tostring(id))
		end
		table.sort(ids)
		return ids
	end)
	if not listed.ok or not parsed then
		return nil, listed.detail or listed.text
	end
	return found, nil
end

local function summary(reading: json.Object): string
	local sizes: { string } = {}
	for orientation, shape in assert(json.asObject(reading.shapes)) do
		if type(orientation) ~= "string" then
			continue
		end
		local viewport = assert(json.asArray(assert(json.asObject(shape)).viewport))
		table.insert(sizes, ("%s %sx%s"):format(orientation, tostring(viewport[1]), tostring(viewport[2])))
	end
	table.sort(sizes)
	return table.concat(sizes, ", ")
end

local function captureDevices(
	session: Session,
	chosen: { string }?,
	log: (line: string) -> (),
	result: Outcome
): json.Object?
	local ids, unlisted = chosen, nil
	if ids == nil then
		ids, unlisted = deviceIds(session)
	end
	if ids == nil then
		result.failed("device list", unlisted)
		return nil
	end
	local version = session.execute("Client", "return version()").text
	assert(version ~= nil and version ~= "", "the capture names no engine version")
	local capture: json.Object = json.object { engineVersion = version }
	for _, datamodel in MODELS do
		if datamodel == "Edit" then
			local entered, detail = enter(session, "Edit")
			if not entered then
				result.failed("stop", detail)
				return nil
			end
		end
		local devices: json.Object = json.object {}
		for _, id in ids do
			local reading, detail = readDevice(session, datamodel, id)
			if reading == nil then
				result.failed(`device {id} in {datamodel}`, detail)
				continue
			end
			local info = json.asObject(reading.info)
			devices[id] = reading
			log(
				`device {id} in {datamodel} ({if info ~= nil then tostring(info.form) else "no info"}): {summary(
					reading
				)}`
			)
		end
		capture[string.lower(datamodel)] = devices
		local stopped, detail = readDevice(session, datamodel, "")
		if stopped == nil then
			result.failed("device stop in " .. datamodel, detail)
			continue
		end
		capture[string.lower(datamodel) .. "Stopped"] = stopped
		log(`device after stop in {datamodel}: {tostring(stopped.device)}`)
	end
	return capture
end

local function capture(session: Session, options: Options): { string }
	local log = options.log
	local result = outcome(log)
	fs.createDirectory(options.directory .. "/faces", { makeParents = true })
	local entered, detail = enter(session, "Client")
	if not entered then
		result.failed("play", detail)
		return result.failures
	end
	local scale, unmeasured = displayScale(session)
	if scale == nil then
		result.failed("display scale", unmeasured)
		return result.failures
	end
	for _, face in options.faces or Faces.faces do
		local path, label = `{options.directory}/faces/{face.name}.json`, "text " .. face.name
		if fs.exists(path) then
			log(label .. ": kept from an earlier run")
			continue
		end
		local began = os.clock()
		local captured, problem = captureFace(session, options, face)
		if captured == nil then
			result.failed(label, problem)
			continue
		end
		fs.writeStringToFile(path, json.serialize(captured))
		local facts = assert(json.asObject(captured.facts))
		log(
			("%s: display scale %s, %d tokens, %d kerned pairs, %d texts apart from their neighbours, probe %s, %.0f s"):format(
				label,
				tostring(facts.displayScale),
				#assert(json.asArray(facts.tokens)),
				#assert(json.asArray(facts.pairs)),
				#assert(json.asArray(facts.lone)),
				tostring(facts.probe),
				os.clock() - began
			)
		)
	end
	local labelPath = options.directory .. "/labels.json"
	if fs.exists(labelPath) then
		log "labels: kept from an earlier run"
	else
		local captured, problem = captureLabels(session, options.labels or Labels)
		if captured == nil then
			result.failed("labels", problem)
		else
			captured.displayScale = scale
			fs.writeStringToFile(labelPath, json.serialize(captured))
			log(("labels: %d readings"):format(#assert(json.asArray(captured.facts))))
		end
	end
	local devicePath = options.directory .. "/devices.json"
	if fs.exists(devicePath) then
		log "devices: kept from an earlier run"
		return result.failures
	end
	local before = #result.failures
	local captured = captureDevices(session, options.devices, log, result)
	if captured ~= nil and #result.failures == before then
		captured.displayScale = scale
		fs.writeStringToFile(devicePath, json.serialize(captured))
	end
	return result.failures
end

local function session(opened: Lute.StudioSession): Session
	return {
		execute = opened.execute,
		play = opened.play,
		ready = opened.ready,
		report = function(datamodel: string, code: string, runId: string): Reported
			return opened.report(datamodel, code, runId)
		end,
	}
end

return {
	capture = capture,
	session = session,
	displayScale = displayScale,
	compareFace = compareFace,
	captureLabels = captureLabels,
	captureDevices = captureDevices,
	enter = enter,
	outcome = outcome,
	ROOT = ROOT,
	ROOTS = ROOTS,
	MODULES = MODULES,
}
