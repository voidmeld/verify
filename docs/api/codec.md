# Codec API

`Codec` provides portable base64, image header, and XML helpers with no host services.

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
