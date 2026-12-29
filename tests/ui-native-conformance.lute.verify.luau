--!strict

local Test = require "./harness"
local Client = require "./client-probe"

local M = " matches the same native conformance assertions"
local function check(title: string, frames: number, source: string, client: string?, options: Client.Options?)
	Test.it(title, Client.matches(client or "Text", title, frames, { source }, options))
end

check("wrap mutations" .. M, 6000, require "./fixtures/ui-wrap-mutations")
check("wrap interactions" .. M, 6000, require "./fixtures/ui-wrap-interactions")
check("wrapped and unwrapped truncation retains native line bounds", 1200, require "./fixtures/ui-truncation-lines")
local space = require "./fixtures/ui-text-space-fit"
check("unwrapped labels fit the final space gap without changing service bounds", 1200, space)
check("scaled multiline text accumulates native raster heights", 1200, require "./fixtures/ui-text-line-height")
check("text clipping" .. M, 1200, require "./fixtures/ui-text-clipping")
check("selection scrolls enabled ancestors in screen pixels", 1200, require "./fixtures/ui-selection-scroll")
check(
	"native selection assignment accepts hidden and unselectable targets",
	1200,
	require "./fixtures/ui-selection-assignment",
	"Text",
	{ ui = { selection = "native" } }
)
check("list spacing" .. M, 600, require "./fixtures/ui-list-spacing", "Spacing")
local legacy = { require "./fixtures/ui-legacy-text", require "./fixtures/ui-text-height-limits" }
Test.it("legacy text" .. M, Client.matches("Text", "ui-legacy-text", 240, legacy))
local content = require "./fixtures/ui-content-text"
check("text content follows plain and rich text mutations without a layout pass", 1200, content)
local constraints = require "./fixtures/ui-auto-constraints"
check("automatic size constraints match the same native conformance assertions", 240, constraints)
check("wrapped aspect" .. M, 6000, require "./fixtures/ui-aspect-wrapped")
check("aspect layout" .. M, 6000, require "./fixtures/ui-aspect-layout")
check("aspect interactions" .. M, 6000, require "./fixtures/ui-aspect-interactions")
check("aspect flex" .. M, 6000, require "./fixtures/ui-aspect-flex")
check("focus transfers and releases match native service event ordering", 240, require "./fixtures/input-focus-events")
check("flexed text" .. M, 240, require "./fixtures/ui-text-flex")
check(
	"flex items in a padded ScrollingFrame grow over the unpadded width as Studio 0.744 does",
	240,
	require "./fixtures/ui-scrolling-flex",
	"ScaledPadding",
	{ input = true }
)
check("list wrap" .. M, 6000, require "./fixtures/ui-list-wrap")
check("list flex" .. M, 240, require "./fixtures/ui-list-flex", "Grid")
check(
	"bounded automatic parent sizing" .. M,
	6000,
	require "./fixtures/ui-automatic-parent",
	"Grid",
	{ ui = { measureBounds = false, measureText = false } }
)
local grid =
	{ require "./fixtures/ui-grid-layout", require "./fixtures/ui-grid-constraints", require "./fixtures/ui-grid-text" }
Test.it("grid layout" .. M, Client.matches("Grid", "ui-grid-layout", 360, grid))
return nil
