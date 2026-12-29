--!strict

local Test = require "./harness"
local Client = require "./client-probe"

local M = " matches the same native conformance assertions"
local P: { [string]: string } = {
	["input-focus-events"] = require "./fixtures/input-focus-events",
	["ui-aspect-flex"] = require "./fixtures/ui-aspect-flex",
	["ui-aspect-interactions"] = require "./fixtures/ui-aspect-interactions",
	["ui-aspect-layout"] = require "./fixtures/ui-aspect-layout",
	["ui-aspect-wrapped"] = require "./fixtures/ui-aspect-wrapped",
	["ui-auto-constraints"] = require "./fixtures/ui-auto-constraints",
	["ui-automatic-parent"] = require "./fixtures/ui-automatic-parent",
	["ui-content-text"] = require "./fixtures/ui-content-text",
	["ui-grid-constraints"] = require "./fixtures/ui-grid-constraints",
	["ui-grid-layout"] = require "./fixtures/ui-grid-layout",
	["ui-grid-text"] = require "./fixtures/ui-grid-text",
	["ui-legacy-text"] = require "./fixtures/ui-legacy-text",
	["ui-list-flex"] = require "./fixtures/ui-list-flex",
	["ui-list-spacing"] = require "./fixtures/ui-list-spacing",
	["ui-list-wrap"] = require "./fixtures/ui-list-wrap",
	["ui-scrolling-flex"] = require "./fixtures/ui-scrolling-flex",
	["ui-selection-assignment"] = require "./fixtures/ui-selection-assignment",
	["ui-selection-scroll"] = require "./fixtures/ui-selection-scroll",
	["ui-text-clipping"] = require "./fixtures/ui-text-clipping",
	["ui-text-flex"] = require "./fixtures/ui-text-flex",
	["ui-text-height-limits"] = require "./fixtures/ui-text-height-limits",
	["ui-text-line-height"] = require "./fixtures/ui-text-line-height",
	["ui-text-space-fit"] = require "./fixtures/ui-text-space-fit",
	["ui-truncation-lines"] = require "./fixtures/ui-truncation-lines",
	["ui-wrap-interactions"] = require "./fixtures/ui-wrap-interactions",
	["ui-wrap-mutations"] = require "./fixtures/ui-wrap-mutations",
}

local function check(
	name: string,
	frames: number,
	title: string,
	client: string?,
	options: Client.Options?,
	names: { string }?
)
	local probes: { string } = {}
	for _, key in names or { name } do
		table.insert(probes, assert(P[key]))
	end
	Test.it(title, Client.matches(client or "Text", name, frames, probes, options))
end

check("ui-wrap-mutations", 6000, "wrap mutations" .. M)
check("ui-wrap-interactions", 6000, "wrap interactions" .. M)
check("ui-truncation-lines", 1200, "wrapped and unwrapped truncation retains native line bounds")
check("ui-text-space-fit", 1200, "unwrapped labels fit the final space gap without changing service bounds")
check("ui-text-line-height", 1200, "scaled multiline text accumulates native raster heights")
check("ui-text-clipping", 1200, "text clipping" .. M)
check("ui-selection-scroll", 1200, "selection scrolls enabled ancestors in screen pixels")
check(
	"ui-selection-assignment",
	1200,
	"native selection assignment accepts hidden and unselectable targets",
	"Text",
	{ ui = { selection = "native" } }
)
check("ui-list-spacing", 600, "list spacing" .. M, "Spacing")
check("ui-legacy-text", 240, "legacy text" .. M, "Text", nil, { "ui-legacy-text", "ui-text-height-limits" })
check("ui-content-text", 1200, "text content follows plain and rich text mutations without a layout pass")
check("ui-auto-constraints", 240, "automatic size constraints match the same native conformance assertions")
check("ui-aspect-wrapped", 6000, "wrapped aspect" .. M)
check("ui-aspect-layout", 6000, "aspect layout" .. M)
check("ui-aspect-interactions", 6000, "aspect interactions" .. M)
check("ui-aspect-flex", 6000, "aspect flex" .. M)
check("input-focus-events", 240, "focus transfers and releases match native service event ordering")
check("ui-text-flex", 240, "flexed text" .. M)
check(
	"ui-automatic-scaled-padding",
	240,
	"flex items in a padded ScrollingFrame grow over the unpadded width as Studio 0.744 does",
	"ScaledPadding",
	{ input = true },
	{ "ui-scrolling-flex" }
)
check("ui-list-wrap", 6000, "list wrap" .. M)
check("ui-list-flex", 240, "list flex" .. M, "Grid")
check(
	"ui-automatic-parent",
	6000,
	"bounded automatic parent sizing" .. M,
	"Grid",
	{ ui = { measureBounds = false, measureText = false } }
)
check(
	"ui-grid-layout",
	360,
	"grid layout" .. M,
	"Grid",
	nil,
	{ "ui-grid-layout", "ui-grid-constraints", "ui-grid-text" }
)

return nil
