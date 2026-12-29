--!strict

local Environment = require "./environment"
local Values = require "./ui-values"
local Reading = require "./ui-layout-reader"

type Instance = Reading.Instance
type Rectangle = Reading.Rectangle
type Order = { z: number, index: number }
type Hit = {
	object: Instance,
	screen: Instance,
	order: number,
	display: number,
	mode: string,
	z: number,
	index: number,
	path: { Order },
}
export type Turn = { x: number, y: number, angle: number }
export type Placement = { frame: Rectangle, around: { Turn } }
export type Test = (root: Instance, x: number, y: number, candidates: { Instance }?) -> { Instance }

local refuseIf, unsupported = Reading.refuseIf, Reading.unsupported

local function turnOf(rect: Rectangle, angle: number): Turn
	return { x = rect.x + rect.width / 2, y = rect.y + rect.height / 2, angle = angle }
end

local function rotate(x: number, y: number, turn: Turn, sign: number): (number, number)
	local radians = math.rad(turn.angle) * sign
	local c, s = math.cos(radians), math.sin(radians)
	local dx, dy = x - turn.x, y - turn.y
	return turn.x + dx * c - dy * s, turn.y + dx * s + dy * c
end

local function holds(left: number, top: number, width: number, height: number, x: number, y: number): boolean
	return width > 0 and height > 0 and x >= left and y >= top and x <= left + width and y <= top + height
end

local function create(
	environment: Environment.Environment,
	reader: Reading.Reader,
	placements: { [Instance]: Placement },
	prepare: (Instance) -> ()
): Test
	local read, enum, num = reader.read, reader.enum, reader.num
	return function(root: Instance, rawX: number, rawY: number, candidates: { Instance }?): { Instance }
		assert(
			rawX == rawX and rawY == rawY and math.abs(rawX) < math.huge and math.abs(rawY) < math.huge,
			"hit testing requires finite coordinates"
		)
		local x, y = math.floor(rawX + 0.5), math.floor(rawY + 0.5)
		local wanted: { [Instance]: boolean }?, targeted: { [Instance]: boolean }? = nil, nil
		if candidates then
			local nodes: { [Instance]: boolean }, targets: { [Instance]: boolean } = {}, {}
			for _, candidate in candidates do
				if not environment.isAlive(candidate) then
					continue
				end
				targets[candidate] = true
				local current: Instance? = candidate
				while current and not nodes[current] do
					nodes[current] = true
					current = environment.parentOf(current)
				end
			end
			if not nodes[root] then
				return {}
			end
			wanted, targeted = nodes, targets
		else
			prepare(root)
		end
		local hits: { Hit }, screenOrders: { [Instance]: number } = {}, {}
		local index = 0
		local function contains(object: Instance, ownRotation: number): boolean
			local drawn = placements[object]
			if drawn and (#drawn.around > 0 or ownRotation ~= 0) then
				local frame, around = drawn.frame, drawn.around
				local px, py = x, y
				for ordinal = #around, 1, -1 do
					px, py = rotate(px, py, around[ordinal], -1)
				end
				if ownRotation ~= 0 then
					px, py = rotate(px, py, turnOf(frame, ownRotation), -1)
				end
				return holds(frame.x, frame.y, frame.width, frame.height, px, py)
			end
			local at = Values.vector(environment.propertyOf(object, "AbsolutePosition"))
			local extent = Values.vector(environment.propertyOf(object, "AbsoluteSize"))
			return holds(at.X, at.Y, extent.X, extent.Y, x, y)
		end
		local visit: (Instance, Instance?, number, boolean, { Order }) -> ()
		visit = function(object: Instance, screen: Instance?, sibling: number, clipped: boolean, path: { Order })
			local isScreen = object:IsA "ScreenGui"
			if isScreen or object:IsA "LayerCollector" then
				if read(object, "Enabled") == false then
					return
				elseif not isScreen then
					unsupported(object, object.ClassName .. " hit testing")
				end
				screen, path = object, {}
			end
			local drawable = object:IsA "GuiObject"
			if drawable then
				if read(object, "Visible") == false then
					return
				elseif screen == nil then
					unsupported(object, "hit testing outside ScreenGui")
				end
				index += 1
				local z = num(object, "ZIndex", 1)
				table.insert(path, { z = z, index = sibling })
				local ownRotation, drawn = num(object, "Rotation", 0), placements[object]
				local clips = read(object, "ClipsDescendants") == true
					and ownRotation == 0
					and not (drawn ~= nil and #drawn.around > 0)
				local wanting = targeted == nil or targeted[object] == true
				local inside = not clipped and (wanting or clips) and contains(object, ownRotation)
				if inside and wanting then
					local owner = assert(screen)
					local mode = enum(owner, "ZIndexBehavior", "Sibling")
					refuseIf(mode ~= "Sibling" and mode ~= "Global", object, "ZIndexBehavior." .. mode)
					local order = screenOrders[owner] or environment.descendantOrderOf(root, owner) or 0
					screenOrders[owner] = order
					table.insert(hits, {
						object = object,
						screen = owner,
						order = order,
						display = num(owner, "DisplayOrder", 0),
						mode = mode,
						z = z,
						index = index,
						path = table.clone(path),
					})
				end
				clipped = clipped or clips and not inside
			end
			local folder = object:IsA "Folder"
			local nonGuiContainer = not drawable and not isScreen and not folder
			local required = wanted
			for ordinal, child in object:GetChildren() do
				if required and not required[child] then
					continue
				end
				refuseIf(child:IsA "GuiObject" and nonGuiContainer, child, "non-GuiObject hit-testing parent")
				visit(child, screen, if folder then sibling + ordinal / 1000 else ordinal, clipped, path)
			end
			if drawable then
				table.remove(path)
			end
		end
		visit(root, nil, 1, false, {})
		table.sort(hits, function(a: Hit, b: Hit): boolean
			if a.display ~= b.display then
				return a.display > b.display
			end
			if a.screen ~= b.screen then
				return a.order > b.order
			end
			if a.mode == "Global" then
				return if a.z ~= b.z then a.z > b.z else a.index > b.index
			end
			for ordinal = 1, math.min(#a.path, #b.path) do
				local f, s = a.path[ordinal], b.path[ordinal]
				if f.z ~= s.z then
					return f.z > s.z
				end
				if f.index ~= s.index then
					return f.index > s.index
				end
			end
			return #a.path > #b.path
		end)
		local result: { Instance } = {}
		for i, hit in hits do
			result[i] = hit.object
		end
		return result
	end
end

return { create = create, rotate = rotate, turnOf = turnOf }
