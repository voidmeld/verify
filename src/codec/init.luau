--!strict

local AudioAlignment = require "@self/audio-alignment"
local FrameLuminance = require "@self/frame-luminance"
local PixelMetrics = require "@self/pixel-metrics"

export type LumaPlane = FrameLuminance.Plane
export type LumaPoint = FrameLuminance.Point
export type ValueBand = PixelMetrics.Band
export type LitPair = PixelMetrics.LitPair
export type LitReading = PixelMetrics.LitReading
export type Silhouette = PixelMetrics.Silhouette
export type SilhouetteOptions = PixelMetrics.SilhouetteOptions
export type Audio = AudioAlignment.Audio
export type AudioSpan = AudioAlignment.Span
export type AudioFingerprint = AudioAlignment.Fingerprint
export type AudioAlignment = AudioAlignment.Alignment

return {
	base64 = require "@self/base64",
	image = require "@self/image",
	xml = require "@self/xml",
	frameLuminance = FrameLuminance,
	pixelMetrics = PixelMetrics,
	audioAlignment = AudioAlignment,
}
