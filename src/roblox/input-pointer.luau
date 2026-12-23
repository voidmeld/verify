--!strict
local Environment = require "./environment"
local Datatypes = require "./datatypes"
local Values = require "./ui-values"

type Instance = Environment.Instance
type Point = { X: number, Y: number }
type Motion = { origin: Point, target: Point, last: Point, started: number? }
export type Controller = {
	send: (Point, { [string]: unknown }) -> boolean,
	drag: ({ Instance }, number, number) -> boolean,
	step: () -> (),
	close: () -> (),
}
export type Options = {
	service: Instance,
	library: Datatypes.Library,
	input: (unknown) -> Instance,
	hits: (Point) -> { Instance },
	inset: () -> Point,
	read: (Instance, string) -> unknown,
	changed: () -> (),
	wheel: (({ Instance }, number) -> ())?,
}

local VALID_ACTIONS: { [string]: boolean } = { Wheel = true, Pan = true, Pinch = true }
local ZERO_POINT: Point, SPRING_RATE = { X = 0, Y = 0 }, math.sqrt(800)

local function finite(value: unknown): number
	if value == nil then
		return 0
	end
	assert(
		type(value) == "number" and value == value and math.abs(value) < math.huge,
		"pointer actions require finite numbers"
	)
	return value
end

local function create(env: Environment.Environment, options: Options): Controller
	local library, read = options.library, options.read
	local motions: { [Instance]: Motion }, wheelInput: Instance? = {}, nil
	local function scroll(objects: { Instance }, x: number, y: number, touch: boolean): boolean
		local consumed, planned: { [Instance]: Motion }, current: Instance? = false, {}, nil
		for _, object in objects do
			local ok = object:IsA "ScrollingFrame"
				or read(object, "Active") == true
					and (object.ClassName ~= "Frame" or touch and Values.enumName(
						read(object, "InputSink"),
						"InputSink"
					) == "All")
			if ok then
				current = object
				break
			end
		end
		while current and (x ~= 0 or y ~= 0) do
			if current:IsA "ScrollingFrame" and read(current, "ScrollingEnabled") ~= false then
				local canvas, win, pos =
					Values.vector(read(current, "AbsoluteCanvasSize")),
					Values.vector(read(current, "AbsoluteWindowSize")),
					Values.vector(read(current, "CanvasPosition"))
				local target = if motions[current] then motions[current].target else pos
				local dir = Values.enumName(read(current, "ScrollingDirection"), "ScrollingDirection")
				local nx = if dir ~= "Y" then math.clamp(target.X + x, 0, math.max(0, canvas.X - win.X)) else target.X
				local ny = if dir ~= "X" then math.clamp(target.Y + y, 0, math.max(0, canvas.Y - win.Y)) else target.Y
				local ext = Values.vector(read(current, "AbsoluteSize"))
				local overX = Values.enumName(read(current, "VerticalScrollBarInset"), "ScrollBarInset") == "None"
					and nx > math.max(0, canvas.X - ext.X)
				local overY = Values.enumName(read(current, "HorizontalScrollBarInset"), "ScrollBarInset") == "None"
					and ny > math.max(0, canvas.Y - ext.Y)
				if overX or overY then
					error("unsupported_simulated_input: pointer scrolling beyond the authored layout clamp", 0)
				end
				if nx ~= target.X or ny ~= target.Y then
					planned[current] = { origin = pos, target = { X = nx, Y = ny }, last = pos }
					x, y, consumed = if nx ~= target.X then 0 else x, if ny ~= target.Y then 0 else y, true
				end
			end
			current = current.Parent
		end
		for object, motion in planned do
			motions[object] = if touch then nil else motion
			if touch then
				env.poke(object, "CanvasPosition", library.Vector2.new(motion.target.X, motion.target.Y))
			end
		end
		return consumed
	end
	return {
		drag = function(objects, x, y)
			return scroll(objects, x, y, true)
		end,
		send = function(at, action)
			for key in action do
				assert(VALID_ACTIONS[key], "unknown pointer action")
			end
			local wheel, pinch = finite(action.Wheel), finite(action.Pinch)
			local pan = if action.Pan ~= nil then Values.vector(action.Pan) else ZERO_POINT
			finite(pan.X)
			finite(pan.Y)
			if wheel == 0 and pinch == 0 and pan.X == 0 and pan.Y == 0 then
				return false
			end
			local count = (if wheel ~= 0 then 1 else 0)
				+ (if pinch ~= 0 then 1 else 0)
				+ (if pan.X ~= 0 or pan.Y ~= 0 then 1 else 0)
			assert(count == 1, "unsupported_simulated_input: combined pointer actions")
			local objects = options.hits(at)
			local consumed = scroll(objects, -pan.X * 100 / 30, -(wheel + pinch) * 100 - pan.Y * 100 / 30, false)
			options.changed()
			local object = wheelInput or options.input(library.Enum.UserInputType.MouseWheel)
			wheelInput = object
			local inset = options.inset()
			env.publish(object, "UserInputState", library.Enum.UserInputState.Change)
			env.publish(object, "Position", library.Vector3.new(at.X - inset.X, at.Y - inset.Y, wheel + pinch + pan.Y))
			env.publish(object, "Delta", library.Vector3.zero)
			for _, target in objects do
				env.fire(target, "InputChanged", object)
				if target:IsA "GuiButton" then
					break
				end
			end
			local active = consumed
			for _, target in objects do
				if read(target, "Active") == true then
					active = true
					break
				end
			end
			env.fire(options.service, "InputChanged", object, active)
			if wheel ~= 0 and options.wheel then
				options.wheel(objects, wheel)
			end
			env.fire(
				options.service,
				"PointerAction",
				wheel,
				library.Vector2.new(pan.X * 2.5, pan.Y * 2.5),
				pinch,
				consumed
			)
			return true
		end,
		step = function()
			for object, m in motions do
				if not env.isAlive(object) or read(object, "ScrollingEnabled") == false then
					motions[object] = nil
					continue
				end
				local pos = Values.vector(read(object, "CanvasPosition"))
				if pos.X ~= m.last.X or pos.Y ~= m.last.Y then
					motions[object] = nil
					continue
				end
				local started = m.started or env.now()
				m.started = started
				local t = (env.now() - started) * SPRING_RATE
				local rem = (1 + t) * math.exp(-t)
				if rem < 0.00001 then
					rem, motions[object] = 0, nil
				end
				local v = library.Vector2.new(
					m.target.X + (m.origin.X - m.target.X) * rem,
					m.target.Y + (m.origin.Y - m.target.Y) * rem
				)
				m.last = Values.vector(v)
				env.poke(object, "CanvasPosition", v)
			end
		end,
		close = function()
			table.clear(motions)
		end,
	}
end

return { create = create }
