--!strict

local Test = require "../harness"

local W = require "../lib/input-world"

local expect = Test.expect

local ORDER = { "Button", "ActiveFrame", "Frame", "Label", "Box", "ScrollerEmpty", "Inner", "World" }

export type World = W.World

export type Instance = typeof(W.world(function() end).screen)

local function world(own: W.Own, opts: W.WorldOpts?): World
	local o: W.WorldOpts = opts or {}
	o.dynamic, o.raise = true, true
	return W.world(own, o)
end

local function controls(w: World, at: (Instance) -> W.Point): ({ [string]: Instance }, { [string]: W.Point })
	local u2 = w.lib.UDim2.fromOffset
	local scroller = w.placed("ScrollingFrame", 520, 100, 160, 160, { CanvasSize = u2(160, 400) })
	local items: { [string]: Instance } = {
		Button = w.placed("TextButton", 20, 100, 80, 60),
		ActiveFrame = w.placed("Frame", 120, 100, 80, 60, { Active = true }),
		Frame = w.placed("Frame", 220, 100, 80, 60, { Active = false }),
		Label = w.placed("TextLabel", 320, 100, 80, 60, { Active = false }),
		Box = w.placed("TextBox", 420, 100, 80, 60, { ClearTextOnFocus = false, Text = "" }),
		Scroller = scroller,
		Inner = w.make("Frame", { Parent = scroller, Size = u2(60, 40), Active = false }),
	}
	local pts: { [string]: W.Point } = {}
	for name, obj in items do
		if name ~= "Scroller" then
			pts[name] = at(obj)
		end
	end
	local corner = at(scroller)
	pts.ScrollerEmpty, pts.World = { X = corner.X + 50, Y = corner.Y + 50 }, { X = 400, Y = 450 }
	return items, pts
end

local function reach(w: World, at: { [string]: W.Point }, log: W.Log, btn: ("left" | "right")?): W.Log
	local out: W.Log = {}
	for _, name in ORDER do
		local before = #log
		w.click(at[name], btn)
		if #log == before + 2 then
			table.insert(out, name)
		else
			expect(#log):toBe(before)
		end
	end
	return out
end

local function composite(w: World): Instance
	local c = w.lib.Enum.KeyCode
	return (w.action("Unknown", "Direction2D", nil, { Up = c.W, Down = c.S, Left = c.A, Right = c.D }))
end

return { world = world, controls = controls, reach = reach, composite = composite }
