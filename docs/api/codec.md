# Codec API

`Codec` provides portable base64, image header, XML, luminance and audio sample helpers with no host services.

## Codecs

### `Codec.base64`

Source: [src/codec/base64.luau](../../src/codec/base64.luau).
`encode(bytes) -> string`; `decode(text) -> string?` — padded base64 (`decode` returns `nil` on invalid input).

### `Codec.image`

Source: [src/codec/image.luau](../../src/codec/image.luau).
`mediaType(bytes) -> string?`; `pngSize(bytes) -> (number?, number?)`; `jpegSize(bytes) -> (number?, number?)`; `size(bytes) -> (number?, number?)` — detects image MIME type and PNG or JPEG header dimensions (`nil` if unrecognized; does not render or fully validate).

### `Codec.xml`

Source: [src/codec/xml.luau](../../src/codec/xml.luau).
`parse(text) -> Element`; `children(element, tag) -> { Element }`; `first(element, tag) -> Element?` — parses XML (`parse` raises on malformed XML; `first` returns `nil` if absent).

## Frame and audio metrics

Verify decodes no media. The caller supplies decoded pixels or samples, sets every threshold and judges the numbers.

### `Codec.frameLuminance`

Source: [src/codec/frame-luminance.luau](../../src/codec/frame-luminance.luau).
`plane(width, height, luma, stride?) -> LumaPlane`; `parsePgm(bytes) -> LumaPlane?`; `fromFrame(frame) -> LumaPlane`; `linear(level) -> number`; `at(plane, x, y) -> number`; `patch(plane, center, size) -> { level, luminance }?`; `histogram(plane) -> { number }`; `quantile(counts, share) -> number`; `step(before, after) -> number`

Holds one 8-bit grey level per pixel in a buffer. `fromFrame` accepts a [`PixelFrame`](scenario.md#scenariopixels).
- `patch` averages encoded levels and linear light separately. It returns `nil` when the square leaves the plane.
- `at` clamps to the nearest edge pixel. `step` is the mean absolute level change between two equal buffers.
- `parsePgm` reads binary `P5` with a maximum of 255 and returns `nil` for other or truncated bytes. Bad sizes raise.

### `Codec.pixelMetrics`

Source: [src/codec/pixel-metrics.luau](../../src/codec/pixel-metrics.luau).
`valueBand(plane, halfWidth?) -> ValueBand`; `signature(plane, bins?) -> { number }`; `signatureDistance(first, second) -> number`; `patchContrast(plane, first, second, size) -> number?`; `textContrast(plane, box, ink, { ring?, inkShare? }?) -> number?`; `litShadowRatio(plane, lit, shadow, size) -> number?`; `litShadow(plane, pairs, size) -> { [surface]: LitReading }`; `silhouette(plane, options?) -> Silhouette?`; `flashes(levels, framesPerSecond, { step?, dark? }?) -> number`

| Metric | Reads |
| --- | --- |
| `valueBand` | The largest share of pixels within `halfWidth` levels (default 25) of one centre. A flat frame has a share near 1. |
| `signature` | The share of pixels in each tonal bin. `signatureDistance` is the earth mover's distance in levels. |
| `patchContrast`, `textContrast` | WCAG contrast of two patches, or of drawn text against the ring around its box. `ink` is the authored text level. |
| `litShadowRatio`, `litShadow` | Linear light of a lit patch over a shadowed patch, alone or as a median and lowest value per surface. |
| `silhouette` | A mask with dark garment, bright body and grey background: `{ area, detached, gap, enclosed, openings }`. |
| `flashes` | The most pairs of opposing luminance swings within one second. Levels are relative luminance. |

- Points outside the plane return `nil`, or are left out of `litShadow`. A surface without a readable pair is absent.
- `silhouette` returns `nil` when the mask is empty or touches the edge of its region. `gap` is the widest distance in pixels to a detached part, and `enclosed` is the largest body patch that no background touches.

### `Codec.audioAlignment`

Source: [src/codec/audio-alignment.luau](../../src/codec/audio-alignment.luau).
`pcm(bytes, rate) -> Audio`; `level(audio, from, to) -> number?`; `margin(audio, span) -> number?`; `fingerprint(audio, span) -> AudioFingerprint?`; `separation(first, second) -> number`; `align(audio, onsets, { reach, step?, before?, after? }) -> AudioAlignment?`

Reads mono signed 16-bit little-endian samples. Times are seconds and levels are decibels relative to full scale.
- `margin` is the level of a cue over the sound just before it. `separation` compares spectrum and envelope, so volume alone does not separate two sounds.
- `align` finds the shift within `reach` that gives the onsets the largest mean rise. It returns `{ shift, rise, heard }`, or `nil` when fewer than half of the onsets fall inside the recording.
- Windows with fewer than nine samples return `nil`. An odd byte count raises.
