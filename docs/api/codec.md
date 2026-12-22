# Codec API

`Codec` decodes base64, image headers and XML on any host.

## Codecs

Portable codecs use no host services.

### `Codec.base64`

Source: [src/codec/base64.luau](../../src/codec/base64.luau).

`encode(bytes: string) -> string`; `decode(text: string) -> string?`

Returns: Padded base64 text, or decoded bytes.

Failures: `decode` returns nil for invalid padded base64.

```luau
assert(Codec.base64.decode(Codec.base64.encode("hello")) == "hello")
```

### `Codec.image`

Source: [src/codec/image.luau](../../src/codec/image.luau).

`mediaType(bytes: string) -> string?`; `pngSize(bytes: string) -> (number?, number?)`

Returns: A recognized image MIME type, or PNG width and height.

Failures: Unrecognized bytes return nil. This module does not render or fully validate an image.

```luau
assert(Codec.image.mediaType("plain text") == nil)
```

### `Codec.xml`

Source: [src/codec/xml.luau](../../src/codec/xml.luau).

`parse(text: string) -> Element`; `children(element: Element, tag: string) -> { Element }`; `first(element: Element, tag: string) -> Element?`

Returns: A parsed root or matching children. `first` returns nil if no child matches.

Failures: Malformed XML raises.

```luau
local root = Codec.xml.parse("<root><item/></root>")
assert(Codec.xml.first(root, "item") ~= nil)
```
