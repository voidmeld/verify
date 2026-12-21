--!strict

local CameraAim = require "@self/camera-aim"
local Contact = require "@self/contact"
local FrameSamples = require "@self/frame-samples"
local FrameTiming = require "@self/frame-timing"
local GuiActivation = require "@self/gui-activation"
local Input = require "@self/input"
local Metrics = require "@self/metrics"
local Player = require "@self/player"
local Readback = require "@self/readback"
local WalkArrival = require "@self/walk-arrival"
local WalkTraversal = require "@self/walk-traversal"

export type Device = Player.Device
export type Clock = Player.Clock
export type ReadbackNames = Readback.Names
export type ReadbackSink<N> = Readback.Sink<N>
export type FrameChannel = FrameSamples.Channel
export type FrameSummary = FrameTiming.Summary
export type FrameReport = FrameTiming.Report
export type MetricSummary = Metrics.Summary
export type MetricBar = Metrics.Bar
export type WalkSample<P, D> = WalkTraversal.Sample<P, D>
export type WalkContext<P, D> = WalkTraversal.Context<P, D>
export type WalkTracker = WalkArrival.Tracker
export type Point3 = WalkArrival.Point3
export type AimContext = CameraAim.Context
export type AimPitchContext = CameraAim.PitchContext
export type AimPanContext = CameraAim.PanContext

return table.freeze {
	player = Player,
	input = Input,
	contact = Contact,
	cameraAim = CameraAim,
	guiActivation = GuiActivation,
	walkArrival = WalkArrival,
	walkTraversal = WalkTraversal,
	frameSamples = FrameSamples,
	frameTiming = FrameTiming,
	metrics = Metrics,
	readback = Readback,
}
