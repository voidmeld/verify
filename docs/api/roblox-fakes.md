# Roblox reflection and fakes API

These `Roblox` exports bind reflection, UI, input, devices and other engine behavior to the simulated environment.

## Reflection and explicit UI fakes

### Reflection

`Roblox.reflection.create { database, typeName, enumType?, classes?, referenceClass?, validateProperty? }` builds an environment from a reflection database. Pass `Roblox.reflectionSnapshot.database(snapshot)` and `Roblox.typeName`.

- `enumType(value)` returns the enum family name, with or without the `Enum.` prefix.
- The adapter inherits class defaults, rejects unknown and read-only writes, and validates native datatypes.
- `referenceClass(className, property)` narrows reference properties. The `Ref` metadata of the database does not include the target class.
- `classes` overlays explicit events and methods.
- `validateProperty` adds fixture restrictions.

### Fixture bridge

`Roblox.fixtureBridge { database, typeName, enumType?, library?, classes?, referenceClass?, validateProperty?, defaultProperty?, handlerErrors?, computed?, undeclaredWrites?, functionDoubles?, ui?, layout? }` composes reflection, the event metadata of the simulator, UI fakes and the engine seam over one environment.

- UI fake classes that the database lacks appear in `unavailable`. The bridge does not invent them.
- `ui = false` omits the UI fakes. Entries in `classes` replace the defaults.
- `ui.validate(className, property)` keeps UI property validation for the pairs that it accepts. It relaxes the rest while every fake stays installed.
- `ui = { validate = false }` installs no UI validator.
- UI validation acts only on `SelectedObject`. Every other write makes no extra call.
- `ui.selection` is `"raise"` (default), `"ignore"` or `"native"`. See [rejected selection](#rejected-selection).
- `ui.requirePlayerGui = true` requires the target to descend from a `PlayerGui`.
- `GuiService.GetGuiInset` requires an explicit `ui.methods["GuiService.GetGuiInset"]` handler that returns both current inset vectors. There is no inferred inset or relationship to `TopbarInset`. A provider provides representative host state; it does not establish native inset or safe-area coverage.

The options `defaultProperty`, `computed`, `handlerErrors`, `undeclaredWrites`, `functionDoubles` and `scheduler` pass to the environment. `Lute.fixture.bridge` accepts the same options.

The bridge returns `{ environment, engine, ui, layout, unavailable, faults, hasClass, observe, track, record, instanceHost, accounting, close }`.

`layout = { roots, viewport, origin?, screenArea?, projection?, read?, component?, vector?, measureBounds? }` enables simulated layout. `roots()` returns mounted roots. `viewport()` returns `{ X, Y }`. `screenArea(screenGui)` returns `{ x, y, width, height }` for each ScreenGui. Give `runtime.screenArea` to use the current device inset area. Computed geometry reads flush pending layout, including inside render callbacks. Reads within the same mounted root reuse the flush while its inputs stay unchanged. `bridge.layout.step()` explicitly publishes a layout pass without advancing time or connecting frame handlers. Call `bridge.layout.flush(object)` to flush only mounted roots containing that object. Computed geometry reads use this path; other roots retain pending changes until their own read or a full step. Unchanged subtrees reuse validation and measurements, and style steps refresh only dirty observations and active transitions. `environment.propertyOf` inspects stored geometry without flushing it.

BillboardGuis below a mounted root establish independent canvas spaces. Their native `AbsolutePosition` is `(0, 0)`. Their `Size` scale components specify studs; offsets specify pixels. Layout projects the stud components at the offset camera depth and rounds the canvas dimensions to pixels. Screen ancestry contributes no origin, rotation or scale. Descendants use the existing layout and text measurement rules within that canvas. `SizeOffset`, `AlwaysOnTop` and `LightInfluence` do not change local canvas geometry. This models no lighting, occlusion or screen hit testing.

`layout.ignoreDecorativeWorldGui = true` explicitly excludes noninteractive world layers from layout and hit testing without changing their instances. Hidden controls do not make a layer interactive. Visible buttons, active or selectable GUI objects, and enabled drag detectors still require supported projection and input behavior. The default continues to refuse unsupported enabled world layers. An excluded decoration establishes no native geometry or rendering evidence.

`Roblox.UiProjectionHost` is `{ revision, camera, adornee }`. `revision()` returns a number that changes whenever host projection inputs change. `camera()` returns `{ basis, viewport = { X, Y }, fieldOfView }` or nil. `adornee(instance)` returns `{ basis, size }` or nil. A basis contains `position`, `right`, `up` and `back`, each a numeric `{ X, Y, Z }`; its axes describe an orthonormal frame. Adornee sizes are full dimensions in studs. The field of view is vertical, in degrees. The fixture bridge supplies this contract from Workspace.CurrentCamera and BasePart CFrame and Size. An explicit Adornee takes precedence over the parent part. Custom hosts can provide other adornee geometry. Missing camera, target, bounds or required properties raise `unsupported_ui_layout` before geometry publication.

StudsOffset and ExtentsOffset use the camera axes; extents use half the camera-aligned adornee bounds. World-space variants use the world axes and bounds. Positive depth offsets bring the canvas toward the camera. On the reference host, MaxDistance culls at the offset camera depth; zero and infinity remove the limit. Out-of-range and behind-camera canvases become zero-sized, while descendant pixel offsets remain authored. Disabled BillboardGuis retain their last published geometry and are excluded from hit testing. Enabled world GUI input remains unsupported. The shared native fixture checks text and descendants at two camera distances, transformed screen ancestry, offsets, lighting flags, parent-part movement, camera rotation, disabled retention and culling boundaries. Nondefault deprecated DistanceLowerLimit and DistanceUpperLimit remain unsupported. Projected input and arbitrary text rendering remain outside this geometry claim.

Layout clamps `ScrollingFrame.CanvasPosition` when it owns the measured bounds. Poked `AbsoluteSize`, `AbsoluteWindowSize` or `AbsoluteCanvasSize` that differ from its last publication make those bounds stale. Before the first pass, nonzero bounds count as supplied geometry. If stale bounds would cause a clamp, layout raises `unsupported_ui_layout` before publishing geometry. The error names the instance and shows supplied and computed bounds. This includes poked bounds with an unmeasured zero canvas. Author `Size` and `CanvasSize`, or keep the poked frame outside layout roots.

`CanvasPosition` uses screen pixels, including under `UIScale`. Setting `GuiService.SelectedObject` scrolls its measured, enabled `ScrollingFrame` ancestors immediately. Selection scrolling can move both axes regardless of `ScrollingDirection`. A control that fits the window moves only far enough to fit. An oversized control that lies outside the window advances by its own extent; a partial overlap stays in place. Nested ancestors use the geometry from before the selection change. The shared native fixture checks scaling, disabled scrolling, oversized controls and nested frames. The layout controller's `close()` disconnects its selection observers; closing a fixture bridge calls it automatically.

`layout.objectsAtPosition(root, x, y)` queries published rectangles in GUI coordinates. It returns visible objects from front to back, including objects that cannot receive input. It supports Global and Sibling ordering, ancestor clipping and enabled ScreenGuis. Rotation turns descendant positions and hit regions. Clipping is ignored when the clipping object or any ancestor is rotated, as observed on the reference host; rotation of the clipped child alone does not disable clipping. Right and bottom edges are inclusive, as in the native fixture. Coordinates must be finite integers. Equal DisplayOrder values put later-registered ScreenGuis in front. This includes ScreenGuis inside folders. Moving a screen within the same root preserves its registration order; removing it from the root and adding it again changes the order. Unsupported geometry raises errors. The input backend separately checks input eligibility and routes presses and releases. The geometry query dispatches no events.

Layout supports UDim2 dimensions, anchors, scale, fixed padding, size constraints, single-line lists and wrapped lists. Lists support parent Fill, individual UIFlexItem modes, weighted growth and shrink, size limits, cross-axis flex and line alignment. Shrink weights include each item basis. Items at a size limit release remaining space to other flexible items. The same 58 flex configurations run in the simulator and Studio. Main-axis SpaceBetween, SpaceAround and SpaceEvenly distribute free space independently of ordinary alignment. Fitting spacing replaces list padding, while AbsoluteContentSize still includes the authored padding. Overflow retains authored gaps: SpaceBetween starts at the leading edge; SpaceAround and SpaceEvenly center the group. Shared fixtures check both axes and all three ordinary alignments. Fixed ScrollingFrame axes reserve their UIPadding during flex distribution. Automatically sized scroller axes retain unpadded flex growth. Intrinsic AutomaticSize supports fixed child bounds, simple lists and grids, including growth and shrink.

A layout pass writes every size and position before the first signal fires. When a handler changes the layout, another pass follows in the same step, up to 64 passes. The rest waits for the next frame.

UIGridLayout supports both fill directions, start corners, sorting, alignment, cell padding and maximum cells per row or column. It publishes AbsoluteCellSize, AbsoluteCellCount and AbsoluteContentSize. A layout aspect constraint controls cell size with both aspect types and dominant axes. Cell dimensions use native float precision before the fit calculation. Both hosts run the same 37 configurations observed on native Studio. Individual size constraints can reserve multiple cells. The visible cell is centered within its reserved cells. Maximum sizes, child scales and child aspect constraints change the visible rectangle. Nine additional native configurations check these rules. Nonpositive sizes, negative padding and cells that depend on an automatic parent axis also fail before changes.

Wrapped lists form lines in either fill direction. Each line distributes its flexible items separately. Cross-axis flex distributes or stretches lines. Scaled padding uses the corresponding parent axis. Fixed-child lists support automatic sizing on either axis. They handle resize, visibility, sorting, removal and wrapping changes. Individual GUI aspect constraints support both aspect types, dominant axes, scaling, size limits and list flex. Both hosts run the same 1,164 wrapping and aspect configurations observed on native Studio. They also run reflow mutations.

Relative children under automatic parents support bounded measurement. Lists require the authored minimum to contain the children under both ancestor and final bounds. Free layouts measure natural child bounds first, then relative dimensions, then final padded bounds. Unpadded relative positions and anchors are supported when the final children fit. The same 444 configurations and a resize, minimum-size, visibility, insertion, removal and padding mutation sequence run under Studio and the double.

Unresolved relative growth and padded relative positions remain unsupported. Relative children under constrained automatic parents also remain unsupported. The same applies to relative intrinsic child sizes with their own automatic axis or aspect constraint. Unwrapped lists reject non-leading or overflowing distributed spacing. Table layouts, page layouts and LayerCollectors other than ScreenGui and BillboardGui also fail. Aspect constraints on automatic-size GUI objects fail. These cases raise `unsupported_ui_layout`. A refused class or constraint stops the step before geometry publication. A size that cannot be computed, for example in a grid, raises only when it is read. A `StyleLink` requires an effective-property `read(instance, property)` provider; the bridge provides its UI style reader by default. Supplied reader errors propagate. `vector(x, y)` selects the output datatype constructor. These mechanisms are simulated and do not establish native rendering or input coverage.

#### Text layout

`Lute.fixture.bridge` installs captured text measurements by default. `GetTextBoundsAsync`, `GetTextSize` and GUI layout answer from the font advances, kerning and line heights that Studio reported at sizes 1 to 100. [The face list](../../tools/lib/text-faces.luau) names the 28 faces recorded from engine 0.751, all in Normal style. SourceSansPro, BuilderSans, Fondamento and Michroma have a Heavy weight. A face covers every combination of its recorded characters. A size counts as its whole part, and `GetTextBoundsAsync` takes a size outside 1 to 100 as the nearest end. `GetTextSize` limits height to whole lines within `frameSize.Y`, with at least one line, and its width includes all lines.

Plain text wraps between words and before a Japanese character, and breaks a word that is wider than the line. A line that wraps drops the spaces at its end. The last line of a paragraph keeps them while they fit, and also when they do not fit if a newline follows. `AtEnd` keeps whole words when they fill at least half of the width with the ellipsis, and otherwise cuts inside the word. `SplitWord` cuts after any character, and shows the spaces instead of an ellipsis when the cut falls before one. TextScaled takes the largest size at which no word breaks and all lines fit. Plain text takes size 1 where the largest would be 2, unless a constraint allows nothing else. With AutomaticSize, the room on that axis is what the parent has left at the position and anchor of the label.

The native gate compares [each recorded label](../../tests/fixtures/text-label-cases.luau) with Studio. Where the shown size is not known, a read raises, so a check of such a label cannot pass. The message names the label. On a label of a fixed size, only `TextBounds` and `TextFits` raise. When a position or size follows from the unknown text, that property raises too, up to the smallest container that contains the effect. The rest of the screen keeps its layout. A hit test raises only where an unknown box can decide the answer.

| Text | Error |
| --- | --- |
| A face or character that is not recorded, a text above 10,922 characters, invalid UTF-8 or a size that is not a number | `unsupported_text_metrics` |
| Rich text with TextWrapped and TextTruncate that does not fit, or that wraps and has doubled spaces | `unsupported_text_metrics` |
| Cut-off rich text above an empty line that is out of view | `unsupported_text_metrics` |
| `AtEnd` where the last whole word ends near the middle of the line, or on a line that starts with several spaces where no whole word fits | `unsupported_text_metrics` |
| Cut-off wrapped text that already broke a line without a space, or has a character wider than the label before a space | `unsupported_text_metrics` |
| A cut-off line that starts with a ligature wider than its room, or with a space where neither it nor the ellipsis fits | `unsupported_text_metrics` |
| `ß` among capital letters in Nunito SemiBold or Bold | `unsupported_text_metrics` |
| TextScaled with TextTruncate where the smallest size does not fit | `unsupported_ui_layout` |
| TextScaled with RichText and AutomaticSize, or with RichText that still fits at size 100 | `unsupported_ui_layout` |
| TextScaled with AutomaticSize in a parent that is automatic on the same axis or has less room than the label, or in a size that the layout changed | `unsupported_ui_layout` |
| TextScaled at a height between two text sizes of its font | `unsupported_ui_layout` |
| `SplitWord` in a TextBox whose text does not fit, or with a LineHeight other than 1 on a word wider than the label | `unsupported_ui_layout` |
| RichText with TextWrapped in a width that is not a whole number of pixels, where the next whole width gives another size | `unsupported_ui_layout` |

A label that uses RichText, TextWrapped and TextTruncate together is refused whenever its text does not fit. Test it in two parts. In the simulated host, use the longest text that the design must show in full and assert `TextFits`. For the cut-off text, assert `TextFits == false` in Studio or inspect a [checkpoint frame](../execution.md). When only the position of other objects matters, a `ui.truncateBounds` adapter can return a width of your choice.

Rich text supports underline, strikethrough, stroke, mark, comments, entities, line breaks, uppercase, font color and font transparency. Bold and weight tags select the captured face of that weight, also for a part of the text. Italic, small capitals and tags that change the face or the size remain unsupported. The recorded characters do not cover all Unicode text.

With UI behavior enabled, `TextLabel`, `TextButton` and `TextBox` compute `ContentText` from their current `Text` and `RichText` values. Plain text stays unchanged. Rich text removes tags and comments, decodes the five named XML entities and converts line-break tags to newlines. Content preserves letter case inside uppercase tags. Reads update immediately, including before parenting and after cloning. The shared native case checks these reads; it does not establish property-change signal or automatic localization behavior.

A given `ui.measureBounds` or `ui.measureText` replaces the default for that method. Set the field to false to leave the method unsupported. Portable Roblox.fixtureBridge and Roblox.reflectionSnapshot.bridge still need explicit measurement providers.

Layout passes an optional second argument, `unwrappedWidth`, to `measureBounds` for an unwrapped GUI observation. The default provider uses this width to test the final space gap. Plain text can omit that gap from its bounds when this makes the line fit. It preserves the original glyph spacing and does not join the words for kerning. Rich text keeps the gap. Service measurements receive no second argument and keep their original wrapping rules. Plain unwrapped text without automatic sizing tests horizontal fit; rich text, wrapped text and automatic sizing also test the available height.

The flexed text fixture allows 0.00001 pixels of error in relative child positions. Native float rounding can change these positions when the screen origin changes, including a small nonzero position for the first child. The fixture still compares text bounds, sizes and fit results exactly.

The optional `measureLineHeight(parameters, lines, spacing)` provider returns a block height for GUI layout. The default provider adds each line as a float32 value, as Studio does for a fractional `LineHeight`. A custom bounds provider without this callback uses its returned line height in GUI coordinates. The bridge forwards the UI callback unless layout supplies one.

`GetTextSize` compares complete block heights with the supplied height limit. It includes a block that fits exactly.

Wrapped rich text with `TextTruncate.None` reports the full text height, including lines outside the control. `TextFits` still checks the available height.

Layout uses measureBounds to publish TextBounds and TextFits and measure automatic text size. The bridge forwards its UI provider unless layout has its own. Line height and UI scale use line metrics observed on native Studio. These include Legacy Arial strut sizes. Fractional rendered font sizes are floored and must remain in the range 1-100. Text supports automatic axes and size constraints. Lists measure wrapped automatic height at the assigned flex width. Plain wrapped bounds limit visible height to complete lines and keep full wrapped width. TextFits is false when lines do not fit. Unwrapped text reports all its lines, also below the label. Both hosts run 36 constraint, 180 clipping, 36 flex and 36 Legacy Arial configurations, plus shared line-height, rich-text and truncation cases. Legacy Arial geometry allows 0.001 pixel error for native float rounding. Service bounds compare exactly. A native pass covers only the recorded faces and characters.

- `track()` lists created instances and cloned `{ source, copy }` pairs until `stop()`.
- `faults` wraps `failNext`. `assertConsumed` refuses an injection that never fired.
- `observe` and `record` report each create, property, attribute, parent and destroy operation. They mark injected failures. Each event also carries the `object` and, for property, attribute and parent operations, the new `value`.
- `accounting` and `close` return the live objects, the live connections and the pending faults.
- `instanceHost(actor)` reuses the same environment.

Application-specific UI expectations stay with the consumer.

This is simulated behavior that is validated against engine metadata. It is not engine parity. Instances are Luau tables. Defaults and property types come from the database. Events, methods, layout, rendering, input and physics exist only where you declare or inject them.

### Defaults that the database does not store

`defaultProperty(className, property)` is a bridge option. The bridge calls it for a declared property that has no stored default and no overlay value. The order is the database default, then an overlay value, then the hook, then `nil`. Return `nil` for no default. A declaration is never a default. Without a hook such a property reads `nil`. `ResetPropertyToDefault(property)` restores the same value and fires the changed signals when the value differs. It does not validate, because the value comes from the environment. It raises for an undeclared property. It also works on `Roblox.testEnvironment`, where the default is the declared value.

### Reflection snapshots

Under Lute, a serialized reflection snapshot provides the reflection database at test time. A snapshot is a JSON file with schema version 2. A loader refuses every other version.

| Field | Content |
| --- | --- |
| `classes` | For each class: `superclass`, `tags`, `properties` with `datatype`, `scriptability` and `tags`, tagged `defaults`, and the `events` that the class declares. An instance has the events of its class and of each superclass. |
| `enums` | For each family: the items in engine order, each `{ name, value }`. |
| `brickColors` | `colors`, each `{ number, name, color }`, and the 128 `palette` numbers. |
| `fonts` | For each `Enum.Font` item that `Font.fromEnum` accepts: `{ family, weight, style }`. |
| `engineVersion` | The Studio version that wrote the file. |

#### Use a snapshot

- `Lute.fixture.load(path?)` reads a snapshot file. Without a path, it loads the bundled Studio 0.744.0.7441077 capture. This capture contains 933 classes and 652 enums from ReflectionService, with instance defaults and no place-specific service values.
- `Roblox.reflectionSnapshot.library(snapshot)` returns the [datatype library](roblox-environment.md#datatypes) bound to the enums, brick colors and fonts of the snapshot. It returns the same library for the same snapshot table.
- `Roblox.reflectionSnapshot.database(snapshot)` returns `{ GetClassNames, GetClass }`, the database shape that `Roblox.fixtureBridge` and `Roblox.reflection.create` take. Its defaults are values of the bound library.
- `Roblox.reflectionSnapshot.engineLibrary(library)` returns the `library` option of `Roblox.fixtureBridge`, so the engine seam constructs values of that library.
- `Roblox.reflectionSnapshot.bridge(snapshot, options?)` and `Lute.fixture.bridge(path | snapshot | nil, options?)` compose these parts. `Lute.fixture.bridge()` uses the bundled capture. Its resource path is relative to the installed Verify package, independent of the working directory.

Captured methods declare members without implementations. Calls without simulation or an explicit fake fail as unsupported. Class metadata uses all capabilities to keep the hierarchy. Creation and member access use the current or Plugin scope. Events require a Listen permit. Methods require a Call permit.

```luau
local snapshot = Lute.fixture.load()
local types = Roblox.reflectionSnapshot.library(snapshot)
local bridge = Lute.fixture.bridge(snapshot)
local label = bridge.environment.createInstance "TextLabel"
label.Size = types.UDim2.fromOffset(10, 20) + types.UDim2.fromScale(0.5, 0)
label.TextXAlignment = types.Enum.TextXAlignment.Left
```

`tests/reflection-snapshot.lute.verify.luau` builds bridges from both committed fixture files. Their recorded engine versions bound the captured metadata.

#### Run code under test with the library

`Lute.chunk.load(source, { name?, environment?, injectGlobals? })` compiles `source` and returns the chunk function. A global read looks in `environment` first and then in the Lute globals. `injectGlobals = false` uses `environment` alone. A global write stays in the chunk. `environment` does not change. `Lute.chunk.check(source, name?)` returns `true`, or `false` and the syntax error, and runs nothing. Put the library members and `typeof = types.typeof` in `environment`, so the code under test sees datatype globals with engine names.

#### Load a module tree under the library

`Lute.loader.new(options?)` returns `{ require(path) }`. It loads Roblox-targeted modules under Lute. `require(path)` takes a path relative to the working directory, with or without `.luau`. A directory path loads its `init.luau`.

Each module runs in its own environment:

- `typeof` is the datatype `typeof`, so a datatype value reports its engine name.
- `warn(...)` prints the arguments with the prefix `[warn]`.
- `getfenv(0)` returns the environment of the module. `getfenv(f)` returns the environment of a function that a module returned.
- `require` resolves `./` and `../` paths, `@self/` children and the aliases in `options.aliases`. `@std/` and `@lute/` load from the runtime.
- Alias names can contain path segments. The longest matching alias wins at a path boundary. An exact alias loads its root module. Aliases and relative paths to the same file share one module instance.
- Each name in `options.globals` is a global, for example `game`, `Instance` or `Enum` from an engine fixture. A name in `options.globals` replaces `typeof` and `warn`.
- `options.transform(path, source)` returns the source to load for a file. Use it to change one module in a test.
- `options.files = { exists(path), readFile(path) }` provides the module files. Without this option, the loader uses the host filesystem. Use an in-memory file table when module loads must complete without filesystem waits. Both functions receive normalized paths relative to the working directory.
- `require` also takes a reference from `loader.reference(path)`. A reference gives a child reference for each indexed name, so `require(game.ReplicatedStorage.shared.rules)` loads `<path>/rules` when `game.ReplicatedStorage.shared` is `loader.reference("<path>")`. The loader reads `options.globals` on each access, so a global can hold references that the loader makes.

The loader loads each file once and keeps the resolved paths. A require cycle, a missing module and an unknown alias raise with the module named. A file under a prefix in `options.hostPaths` loads with `options.requireHost(module)` instead, as an ordinary host module. `module` is the path without `.luau` or `/init.luau`.

```luau
local loader = Lute.loader.new { aliases = { verify = "src" } }
local Package = loader.require "src/core"
```

### UI fakes

`Roblox.uiFakes.classes` declares optional UI methods. Give it as a class overlay. Pass `uiFakes.validateProperty` as the property validator to reject the selection of hidden or unselectable controls. `Instance:GetStyled(property)` resolves the nearest linked StyleSheet. It supports class, tag, name and compound selectors, child (`>`) and descendant (`>>`) combinators. It also supports comma-separated alternatives, rule priorities and attribute tokens. For example, `.Container > Frame#Card.Hot` requires the parent tag, child class, child name and child tag. Relevant branches must use supported syntax. A nondefault raw property overrides the style. Writing the default or resetting it exposes the style again. Empty links do not replace an ancestor scope.

`ScrollingFrame:GetScrollVelocity()` returns `Vector2.zero`. Canvas writes and virtual time create no momentum. `ResetScrollVelocity()` keeps the canvas position. The double does not simulate inertial scrolling, release velocity or deceleration.

`Instance:GetStyled(property, "::ClassName")` reads a phantom `UIPadding`, `UICorner`, `UIStroke` or `UIGradient`. Missing phantoms raise. These components do not appear in the physical hierarchy, change resource counts or fire child events. A physical component has its own styled properties and takes precedence for layout. The shared fixtures check this distinction with physical and phantom padding, raw overrides, default values, token changes and removal.

`Instance:GetStyledPropertyChangedSignal(property)` observes the underlying style value and linked scope. Raw writes do not fire this signal. Style changes can fire it while a raw override masks the returned value. Call `controller.step()` to refresh observations; fixture layout does this before layout. `controller.styled(object, property)` exposes the effective read. `controller.component(object, className, property)` reads a physical component first, then a supported phantom, or returns nil when neither exists. Supply this as `layout.component` beside `layout.read` for phantom padding geometry. The fixture bridge provides both readers when it provides styled reads. Closing the controller disconnects its observations.

`Instance.StyledPropertiesChanged` fires on a GuiObject at `controller.step()` when a rule value it read through `GetStyled` changes and the GuiObject has a listener. It compares the rule value, so a transition fires the event once, not on each interpolation frame. Non-GuiObject instances such as UIPadding do not fire it yet.

Style transitions accept `TweenInfo` values or attribute tokens through `SetPropertyTransition`, `SetPropertyTransitions` and `SetDefaultPropertyTransition`. The `"*"` entry is the default. An explicit property entry overrides the default in its rule. Transition settings cascade separately from property targets, as in [StyleRule](https://create.roblox.com/docs/reference/engine/classes/StyleRule).

The first styled read sets the initial value. Later target changes interpolate on `environment.now`. `GetStyled`, `controller.styled` and phantom reads return the current value. Raw property reads keep their default or explicit value. Retargeting starts from the current value. `DelayTime` holds the value before interpolation. `RepeatCount` and `Reverses` are ignored, as `StyleRule` specifies. `controller.step()` publishes intermediate values; fixture layout calls it before layout.

The double interpolates numbers, `Color3`, `UDim`, `UDim2`, `Vector2`, `Vector2int16`, `Vector3`, `Rect` and `CFrame`. Booleans and enum items switch at eased progress 0.5. Other types snap. All easing styles and directions are supported. Removing a rule, tag or sheet uses the transition left in the cascade, or snaps when none is left. Invalid transitions and unresolved tokens raise `unsupported_ui_style`. Retargeting, discrete switching and removal timing are model choices until native conformance covers them.

Relevant nested rules, state selectors and query selectors raise `unsupported_ui_style`. Implicit space combinators, named or nested phantoms and derived sheets also raise this error. The same applies to multiple links at one scope, equal-priority conflicts and other selector arguments. Unsupported selectors do not block properties that their rules cannot affect. This is bounded model coverage. Shared Studio Client and double assertions check hierarchy selectors, name/tag/parent mutations, compound selectors and phantom modifiers. Native conformance does not prove rendering.

#### Rejected selection

`ui = { selection = "native" }` accepts explicit `GuiService.SelectedObject` writes to hidden, inactive and unselectable controls, including controls under a disabled `ScreenGui`. It raises if the target is outside a `PlayerGui`. Shared Studio and double cases check immediate and settled selection. This contract concerns explicit assignment; input navigation chooses eligible controls separately.

The default `ui.selection = "raise"` is a test convenience that rejects hidden and unselectable targets. `ui.selection = "ignore"` drops those writes with no error, no signal and no change. `controller.rejectedSelections()` lists each ignored `{ target, reason }` in order. A hidden ancestor, a disabled `ScreenGui` and `Selectable == false` reject in these two modes. Neither mode represents native explicit assignment. A value that is not a `GuiObject` raises in all modes.

`ui.requirePlayerGui = true` also requires `PlayerGui` ancestry in the `"raise"` and `"ignore"` modes. Native mode always requires this ancestry.

A `validateProperty` function that returns `false` vetoes the write or `poke` silently, with no change and no signal. Any other return value accepts it. This applies to `Parent` too.

`uiFakes.attach(environment, { measureText?, measureBounds?, methods? })` installs fakes for these behaviors:

- Focus.
- Style maps.
- Video state.
- Path-point storage.
- Instant page navigation.

TextBox focus changes emit the corresponding UserInputService events after the TextBox events. Capturing an already focused box has no effect. During a direct transfer, the old box remains focused while its FocusLost handlers run; the new box then gains focus without a TextBoxFocusReleased event. Releasing or destroying the focused box clears focus before FocusLost and TextBoxFocusReleased. A shared Studio case verifies event order and the focus state visible to handlers.

Measurement providers are required for measurement claims. Keep the controller and call `close()` to release focus resources. The simulator does not simulate curve evaluation, rendered text, animated navigation, playback quality or style rendering. A declared method that is unsupported needs an explicit injected implementation. `attach` registers `environment.onClone`. `Clone()` then copies style, transition, derive and path state, and remaps in-tree derive references. Focus is never copied. `environment.observe` and `pendingFailures` expose operation observation and unfired fault injection. `environment.observe(listener, filter)` takes an optional filter with `operations` and `members` lists. A filtered observer receives only events whose operation is in `operations` and whose member is in `members`. An event without a member does not match a `members` filter. When no observer matches, the environment builds no event.

### Engine seam

`Roblox.environmentEngine(environment, library?)` exposes the environment as a structural scene engine. The engine has creation, heartbeat, clock, datatype constructors, destruction and property observation. Objects and signals keep their identity. The type also names the optional `readProperty`, `writeProperty` and `phase` of a scene engine, which this adapter leaves out. The default uses Verify datatypes. Give the typed factory library when you use native datatypes. This adapter adds no renderer and no native engine claim.

### `Roblox.environmentEngine`

Source: [src/roblox/environment-engine.luau](../../src/roblox/environment-engine.luau).

`environmentEngine(environment: Environment, library: Library?) -> Engine`

Returns: A structural engine over the same instances, signals, virtual clock and datatype library.

Failures: Unsupported environment operations still raise. It supplies no renderer.

```luau
local engine = Roblox.environmentEngine(environment)
```

### `Roblox.reflection`

Source: [src/roblox/reflection.luau](../../src/roblox/reflection.luau).

`create(options: Options) -> Environment`

Returns: A simulated environment with reflection defaults, member restrictions and datatype validation.

Failures: Invalid metadata or unsupported member use raises. Reflection supplies no method implementation.

```luau
local environment = Roblox.reflection.create { database = database, typeName = Roblox.typeName }
```

### `Roblox.reflectionSnapshot`

Source: [src/roblox/reflection-snapshot.luau](../../src/roblox/reflection-snapshot.luau).

`decode(value: unknown) -> Snapshot`; `library(snapshot) -> Library`; `database(snapshot) -> Database`; `engineLibrary(library) -> Library`; `bridge(snapshot, options?) -> Bridge`; `SCHEMA_VERSION: number`

Returns: Validated snapshot data, bound constructors, reflection metadata or a fixture bridge.

Failures: Invalid snapshots, tagged defaults and unknown enum values raise.

```luau
local snapshot = Lute.fixture.load()
local types = Roblox.reflectionSnapshot.library(snapshot)
local database = Roblox.reflectionSnapshot.database(snapshot)
```

### `Roblox.fixtureBridge`

Source: [src/roblox/fixture-bridge.luau](../../src/roblox/fixture-bridge.luau).

`fixtureBridge(options: Options) -> FixtureBridge`

Returns: One environment with reflection, UI and layout controllers, engine binding and accounting.

Failures: Invalid options and unsupported metadata or geometry raise. Call `close()` to release controllers.

```luau
local bridge = Roblox.fixtureBridge { database = database, typeName = Roblox.typeName }
bridge.close()
```

### `Roblox.uiFakes`

Source: [src/roblox/ui-fakes.luau](../../src/roblox/ui-fakes.luau).

`attach(environment, options?, selection?) -> Controller`; `selection(options?) -> Selection`; `validateProperty(className, property, value, operation) -> ()`; `classes: { [string]: ClassSpec }`

Returns: A UI controller or selection policy. `classes` supplies optional class overlays.

Failures: Unsupported style, focus or measurement operations raise. Selection behavior follows the selected policy.

```luau
local controller = Roblox.uiFakes.attach(environment)
controller.close()
```

### `Roblox.teleportFakes`

Source: [src/roblox/init.luau](../../src/roblox/init.luau).

`setJoinData(environment, player, dictionary) -> ()`; `setLocalPlayerTeleportData(environment, teleportService, value) -> ()`

Returns: Each setter returns nothing and installs independent arrival facts. Nil clears local arrival data.

Failures: Invalid players, services and nonportable payloads raise before state changes.

```luau
Roblox.teleportFakes.setJoinData(environment, player, { TeleportData = { stage = "ready" } })
```

TeleportOptions SetTeleportData/GetTeleportData, Player GetJoinData and TeleportService GetLocalPlayerTeleportData are registered automatically in the engine double. Options start with nil data; players start with an empty join dictionary and client arrival data starts nil. Options store independent copies, return copies, and retain data on Clone. False is data; nil clears it. Payloads accept finite primitives, value datatypes supported by the double and nested arrays or dictionaries. Cycles, mixed keys, sparse arrays and engine-state references raise before state changes. No teleport operation, transport, credential or source-authentication guarantee is simulated.

`setJoinData(environment, player, dictionary)` supplies independent server arrival facts for a live Player. `setLocalPlayerTeleportData(environment, teleportService, value)` supplies client arrival data separately; nil clears it. Both copy their inputs, and reads return fresh copies. These fixtures do not enforce server/client execution context or derive arrivals from TeleportOptions. Consumers choose which facts each actor receives.

### `Roblox.deviceFakes`

Source: [src/roblox/device-fakes.luau](../../src/roblox/device-fakes.luau).

`configure(engine: Engine, options: Options) -> ()`

Returns: `configure` returns nothing. It applies validated capabilities, preferred input and inset facts.

Failures: Invalid capabilities, enum families or geometry raise before publication.

```luau
Roblox.deviceFakes.configure(placeEngine, deviceOptions)
```

`configure(engine, { preferredInput, touch, keyboard, mouse, gamepad, topLeft, bottomRight, topbar })` applies a device preset to the place engine's UserInputService and GuiService instances. PreferredInput is an Enum.PreferredInput item; capability flags are booleans. Its preferred input must have an enabled capability. Insets are finite nonnegative Vector2 values; topbar is a finite Rect. Validation precedes publication. Property changes publish ordinary changed signals, including PreferredBinding updates on InputActions. GetGuiInset returns the supplied corners, so camera screen projection uses the same inset. TopbarInset publishes the supplied Rect. Mutating the options table afterward does not change installed state.

The preset installs an all-buttons-up baseline for GetKeysPressed, GetMouseButtonsPressed, IsKeyDown, IsMouseButtonPressed and IsGamepadButtonDown. Input-host operations can override it with live simulated state. Every InputObject answers `IsModifierKeyDown`, including one a test builds itself. While a simulated input host is open, the answer comes from the keys held when it is asked. Shift, Ctrl and Alt count their left and right keys. Meta counts the left and right Meta and Super keys. Without an open host the answer is false. This helper invents no device dimensions and does not advance physical input. For captured Studio device profiles, viewport changes and ScreenGui layout areas, use the simulated `StudioDeviceSimulatorService` of a [place runtime](roblox-place.md#robloxcreateplaceruntime). `Roblox.deviceProfiles.fakes(name, datatypes)` builds these options from a named profile.

### `Roblox.deviceProfiles`

Source: [src/roblox/device-profiles.luau](../../src/roblox/device-profiles.luau).

`get(name: string) -> DeviceProfile`; `apply(engine: PlaceRuntimeEngine, name: string) -> DeviceProfile`; `fakes(name: string, datatypes: DatatypeLibrary) -> Options`; `NAMES: { string }`

Returns: `get` gives a frozen `{ name, device, orientation?, width, height, requestWidth?, requestHeight?, displaySize, preferredInput, touch, keyboard, mouse, gamepad, tenFoot }`. `apply` sets that device on the simulated `StudioDeviceSimulatorService` of a place runtime and returns the profile. `fakes` gives the options for [`Roblox.deviceFakes.configure`](#robloxdevicefakes).

Failures: An unknown name raises with the list of names.

A profile is a stable name for one Studio simulator device and orientation. `width` and `height` are the camera size of that device on both hosts. `requestWidth` and `requestHeight` are the resolution that the Studio viewport requests, and are absent for the phone and tablet profiles.

| Name | Device | Orientation | Camera size | Studio request |
| --- | --- | --- | --- | --- |
| `phone_portrait` | `iphone_14` | `Portrait` | 390 by 763 | none |
| `phone_landscape` | `iphone_14` | `LandscapeLeft` | 750 by 390 | none |
| `tablet_portrait` | `ipad_10th_generation` | `Portrait` | 820 by 1180 | none |
| `tablet_landscape` | `ipad_10th_generation` | `LandscapeLeft` | 1180 by 820 | none |
| `desktop` | `hd_1080` | | 1920 by 1080 | 1920 by 1080 |
| `console` | `xbox` | | 1920 by 1080 | 1920 by 1080 |

One name selects the same device, orientation and size on both hosts. `apply` and `fakes` configure the simulated engine. [`Lute.scenario.viewport.profile(name)`](lute.md#lutescenario) gives the Studio viewport.
A phone or tablet viewport sets the device and orientation only. The camera size of a phone leaves out its notch and status bar.
Every profile uses the scaling mode `ActualResolution`. The other modes fit the device into the Studio window and round its size, so a camera can be one or two pixels smaller than the device.
The Studio viewport fails its readback when Studio reports another size, so a profile never passes on a size that it did not observe.
The sizes come from [recorded Studio facts](../running.md#record-native-facts). Use an explicit [checkpoint viewport](../execution.md#checkpoint-viewport) for a device without a profile name.
A profile describes the Studio device simulator. It proves nothing about a physical device.

```luau
local profile = Roblox.deviceProfiles.apply(placeEngine, "phone_portrait")
assert(profile.width == 390 and profile.height == 763)
```

### `Roblox.instanceHost`

Source: [src/roblox/instance-host.luau](../../src/roblox/instance-host.luau).

`simulated(actor, environment?) -> Simulated`; `native(actor, borrowed?, codec?) -> Host`; `registry(options) -> Registry`; `property(decode) -> Operation`; `attribute(decode) -> Operation`

Returns: Instance operations and host bindings. `create`, `parent`, `destroy`, `setProperty`, `setAttribute` and `inspect` are typed operations.

Failures: Unknown handles, invalid values and unavailable members raise. Native access requires a Roblox engine.

```luau
local instanceHost = Roblox.instanceHost.simulated("client", environment)
instanceHost.host.close()
```

### `Roblox.controllerHost`

Source: [src/roblox/controller-host.luau](../../src/roblox/controller-host.luau).

`Roblox.controllerHost.simulated(engine)` opts a place engine into kinematic controller motion.
It integrates `ControllerManager.MovingDirection`, `BaseMoveSpeed` and the active controller's `MoveSpeedFactor`.
Ground sensors use the configured `Workspace.Raycast` host and `GroundOffset`. Manual sensors remain caller-owned.
Disconnect the returned connection to stop motion and release the instance observer.
This host proves controller wiring and game logic. It simulates no wall collision, gravity, native physics or rendering.

Place runtimes simulate `Player.LoadCharacterAsync` for connected players, including replacement events,
`StarterCharacter` cloning and selected spawn placement. Place boot retains a character loaded during admission.
Character-added and appearance-ready events precede workspace parenting. R15 part replacement retains placement
and retargets existing joints. Avatar scaling and mesh deformation remain native-only.
`RunService.BindToSimulation` requires fixed simulation and supports the declared frequencies, priorities and disconnect.
It supplies fixed deltas to callbacks. It does not model rollback or native property synchronization restrictions.
`Stats.FrameTime` reports the supplied virtual frame duration, never native performance.

### `Roblox.pathfindingHost`

`Roblox.pathfindingHost.install(engine, compute)` opts into configured `CreatePath`, `ComputeAsync` and `GetWaypoints` behavior. `compute(origin, destination, parameters)` receives finite Vector3 endpoints and a copy of the path parameters. Return a list of finite positions including both endpoints, or nil for `NoPath`. Successful results expose copied Walk waypoints; a later miss clears them. The consumer supplies routing topology. This host does not build a native navmesh or simulate collision avoidance or jumps.

### `Roblox.promptHost`

`Roblox.promptHost.simulated(engine, { player, visible })` opts into distance-gated prompt events and holds. `visible(prompt, origin, target)` supplies visibility and selection policy; this host does not infer native camera visibility, line of sight or exclusivity. Prompts must be enabled under Workspace, within `MaxActivationDistance` of the player's HumanoidRootPart, and parented to a BasePart, Attachment or Model with a PrimaryPart. The service must be enabled. Heartbeats emit prompt and service shown/hidden events. Public keyboard events and `InputHoldBegin`/`InputHoldEnd` share cancellable holds; a completed hold emits Triggered once. Removal, range loss, disabling and disconnect cancel pending holds. The returned connection disconnects the host. No rendering or native input acceptance is proved. Fixture services start with ProximityPromptService.Enabled true. Prompt defaults include Enabled and RequiresLineOfSight true, HoldDuration zero, MaxActivationDistance ten, keyboard E and gamepad ButtonX.

### `Roblox.inputHost`

Source: [src/roblox/input-host.luau](../../src/roblox/input-host.luau).

`simulated(environment, options: SimulatedOptions) -> Simulated`; `native(options: { controller: boolean? }?) -> InputDriver?`; `device(driver: InputDriver) -> InputDevice`; `registry(backend) -> Registry`; `screenCenter(target: GuiTarget) -> { x, y }`

Returns: An input binding, native driver when available, scenario device, operation registry or screen point. `key`, `pointer`, `text`, `move`, `wheel`, `touch`, `gamepad`, `stick` and `trigger` are typed operations. `registry` binds an operation only when the backend has its function.

Failures: Unsupported native input returns nil. Invalid input or unsupported simulated geometry raises.
Virtual mouse-button input uses its explicit coordinates without requiring a preceding pointer move.
`screenCenter` needs native `GuiService:GetGuiInset()` and a positive rendered target area.

```luau
local point = Roblox.inputHost.screenCenter(guiTarget)
```

When `TouchEnabled` is true and `MouseEnabled` is false, virtual mouse input creates touch contacts. Each press creates one InputObject that persists through movement and release. The host emits GUI contact events, the general input events, and TouchStarted, TouchMoved and TouchEnded. It uses the device's `GetInsetArea(None)` origin for touch coordinates. Shared native cases check entry, movement, exit, release, button activation and UIDragDetector capture with TranslatePlane and CustomOffset. Long press begins after 0.5 virtual seconds; movement of five pixels or more before recognition cancels it. Recognized movement emits Change and release emits End. GUI long-press positions include the GUI inset; service positions match the InputObject. Other gestures and native touch scrolling remain unmodeled. [Input drivers](#input-drivers) describes several simultaneous touches.

Pointer focus passes through Frames and TextLabels, stops at buttons, and can focus a read-only TextBox. ClearTextOnFocus clears before caret placement. Trailing caret placement supports alignment and physical padding; an existing edit also supports a leading click. Interior, wrapped and rotated placement remains unsupported. Cursor positions use byte offsets. Text input replaces the selection in either direction; Backspace removes the selection or one complete UTF-8 codepoint. IsMouseButtonPressed reports the modeled left button state.

Input queries such as `IsKeyDown` and `IsGamepadButtonDown` take an enum item, its name or its value, for any code and kind. False means not held. Another argument raises `Unable to cast UserInputType to KeyCode` or `Argument 1 missing or nil`. `Enum.KeyCode.Unknown` is `None`. A place without an input host answers `IsKeyDown`, `IsMouseButtonPressed`, `GetKeysPressed` and `IsNavigationGamepad` too.

Directional selection prioritizes overlapping perpendicular rectangle spans. The shared geometry fixture checks wide controls, span boundaries and group escape/stop. Selection between overlapping targets along the travel axis remains uncalibrated. Destroying an InputAction or its context retains its last PreferredBinding without a replacement notification; live binding unparenting and reparenting still notify.

`simulated` accepts `virtualController = true` to route keyboard keys through the default Studio controller mappings. Button, trigger and stick events update the same objects returned by `GetGamepadState`. Trigger changes precede button transitions. Opposing stick keys cancel an axis. Unmapped keys produce no keyboard events in this mode. The default keeps keyboard input.

With a selected GuiObject, D-pad input moves selection and repeats while held. Button A activates the selected button on release. These inputs report `gameProcessedEvent = true`; activation precedes the release event. Button B leaves selection unchanged and reports an unprocessed event. The left thumbstick moves selection once per cardinal direction until released. The right thumbstick leaves selection unchanged and reports an unprocessed event. Diagonal thumbstick selection remains unsupported. The shared `tests/fixtures/input-controller-selection.luau` case checks these events in the double and in Studio with Controller Emulator enabled.

Controller emulation sets `GamepadEnabled` and `PreferredInput` to gamepad. It preserves the viewport and keyboard and mouse availability. Closing the input host restores the previous gamepad and preferred-input values.

`connectGamepad()` starts controller emulation on an open host, as when a player connects a pad. It sets `GamepadEnabled`, fires `GamepadConnected` with `Gamepad1` and answers `GetConnectedGamepads` and `GetGamepadConnected`. It does not change `PreferredInput`. `disconnectGamepad()` stops emulation, restores the values from before the connection and fires `GamepadDisconnected`. Keys then reach the keyboard again. A second connection or a disconnection without a pad is unsupported. In either mode, gamepad input sets `PreferredInput` to gamepad. Keyboard and mouse input do not change `PreferredInput` back.

Repeated thumbstick key presses accumulate axis values, including values outside -1 to 1. Each release subtracts one press. The system menu remains unsupported. The mode supports raw input and boolean action bindings. It does not model the character controller or its processed-input flags.

#### Input drivers

`simulated` and `native` return the same driver, so one input script runs on both hosts. `device(driver)` turns a driver into the device that `Scenario.player` and `Scenario.inputLog` use.

| Driver call | Device call | Effect |
| --- | --- | --- |
| `key { code, down }` | `key(code, down)` | A keyboard key. |
| `pointer { x, y, button, down }` | `mouse(button, x, y, down)` | A left, right or middle button at a screen position. |
| `move { x, y }` | `move(x, y)` | A mouse move. A move between a press and a release is a drag. |
| `wheel { x, y, delta }` | `wheel(x, y, delta)` | Wheel notches. A positive delta scrolls up. |
| `touch { id, x, y, phase }` | `finger(id, x, y, phase)` | One of several touches. `phase` is `begin`, `move` or `end`. |
| | `touch(x, y, down)` | The single touch of older scripts, sent as finger 0. |
| `gamepad { button, down }` | `gamepad(button, down)` | A controller button by key code name. |
| `stick { stick, x, y }` | `stick(name, x, y)` | `Thumbstick1` or `Thumbstick2`, each axis from -1 to 1. |
| `trigger { trigger, value }` | `trigger(name, value)` | `ButtonL2` or `ButtonR2`, from 0 to 1. |
| `text(value)` | | Text for the focused TextBox. |

Mouse calls need a device with a mouse and touch calls need a touch device. Controller calls need a connected controller, from `connectGamepad()` or a device profile that has one.

In the simulated engine:

- A `VirtualInput` button or mouse move reaches the place after the Heartbeat handlers of the frame. Buttons keep their order. The moves of one frame become one move, which arrives last.
- A press at a new position changes `GetMouseLocation` and fires no `MouseEnter` before the pointer moves.
- A move of the mouse or a finger fires `MouseMoved` first. Then follow `InputChanged` where it stays, `MouseLeave` and `InputEnded` where it left, and `MouseEnter` and `InputBegan` where it entered.
- Each touch has its own InputObject and its own GUI press, so two fingers can hold two buttons. The first finger drives the touch input actions.
- A trigger begins when it leaves zero and ends when it returns to zero. A stick reports `InputChanged` until it returns to zero, then `InputEnded`.
- A Bool action on a trigger presses above `PressedThreshold` and releases below `ReleasedThreshold`. The raw value is compared. This rule comes from the engine documentation, not from a measurement.
- `Scale` and `Vector2Scale` multiply a full stick or trigger value.

Stacked GuiObjects receive input as Studio 0.751 showed:

- A mouse press reaches every object under the pointer in one ScreenGui, from the front to the first button. An Active object in front of a button does not block the button.
- A touch enters every object, but `InputBegan`, `InputChanged` and `InputEnded` stop at the first Active object. The first button gets `MouseButton1Down` and `MouseButton1Up` also below an Active cover. It gets `Activated` and `MouseButton1Click` only if the touch reached it at the start and at the end.
- An Active object keeps hover, presses and text focus from every ScreenGui behind its own, for mouse and touch.

These raise `unsupported_simulated_input`, because their engine behaviour was not measured:

- A stick or trigger held part way on a bound direction action, where `Deadzone` shapes the value.
- A stick held part way while a GuiObject is selected.
- A middle press on a GuiObject, and two mouse buttons at once.
- Two fingers in one ScrollingFrame, and a second finger while the service has a pan, pinch, rotate, swipe or tap gesture listener.
- Touch actions with three fingers, or after the first finger lifted.

In Studio, `native` uses `VirtualInput`. It raises `unsupported_native_input` where that has no equivalent:

- Without `VirtualInput:SendTouch`, only one touch can be down.
- `VirtualInput` has no controller call. Turn on the Controller Emulator and pass `controller = true`. The emulator holds only -1, 0 or 1 on a stick axis and 0 or 1 on a trigger, and maps no key to `DPadUp`.

`close()` releases every input that the driver still holds.

[src/roblox/native-input.luau](../../src/roblox/native-input.luau) holds only `native`, `device` and `screenCenter`, without the simulated engine. Load it in a game script, in headless Lute or in one client of a multiplayer place. A Studio tool command that refuses `getfenv` can load it too.

```luau
local driver = assert(Roblox.inputHost.native())
local device = Roblox.inputHost.device(driver)
device.finger(1, 200, 300, "begin")
device.finger(2, 600, 300, "begin")
driver.close()
```

#### Input actions from device input

The host feeds enabled automatic InputBindings as Studio 0.749 delivered them. The [measured cases](../../tests/input-measured-actions.lute.verify.luau) cover each rule. One rule governs presses and releases: only presses are consumed. An action whose press reached it always gets its release, whoever consumes the key-up. A consumed press never reaches an action in any form, including Direction2D composites and modifiers.

Measured in Studio 0.749:

- Every context above the first sinking priority receives an input, and contexts at equal priority all fire. A binding with `PrimaryModifier` fires together with a plain binding of the same key.
- A key or pad button already held when its Bool action or that action's context becomes enabled is ignored until the next press. Disabling while held releases at once.
- Keys pressed while a TextBox is focused never reach actions. A key held before focus stays pressed and releases on its key-up during focus.
- Escape never reaches an action. Tab reaches one only after `StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.PlayerList, false)`; the place runtime's StarterGui keeps that state.
- With a GuiObject selected, native selection consumes these presses: arrows, W, A, S and D (which move selection like the arrows), Return, the D-pad, the left stick, ButtonA and ButtonR2. A key or pad button held before the selection stays pressed and releases on its key-up. ButtonB, X, Y, L1, R1 and L2 still arrive.
- ButtonR2 on a selected button gives the button `InputBegan` with a MouseButton1 InputObject at press. At release it gives `MouseButton1Click`, then `Activated` with that object and click count 0, then `InputEnded`.
- `MousePosition` on a ViewportPosition action follows every mouse move in `GetMouseLocation()` coordinates, including drags that began on a button.
- `MouseLeftButton` fires only for a press that begins outside a GuiButton, a TextBox and any GuiObject with Active true. The release follows the press, wherever it ends. A press that begins on the world and ends over a button does not activate it.
- The right button on a button fires `MouseButton2Down` and `InputBegan`, then `MouseButton2Click`, `MouseButton2Up` and `InputEnded`, with no `Activated`. Service events report it game processed, and `MouseRightButton` actions do not fire. On the world they fire.
- `MouseWheel` reaches only Direction1D actions, over the world and over GuiObjects that are not Active. It does not reach them over a button, over a button inside a ScrollingFrame, or over an Active GuiObject. Over an Active GuiObject the service `InputChanged` reports game processed; over the world or a non-Active GuiObject it does not. The value is the wheel delta divided by the frame time in the frame of the wheel event, then 0 the next frame.
- In touch mode, `TouchPosition` reports full-device pixels: the InputObject position minus `GuiService:GetInsetArea(Enum.ScreenInsets.None).Min`. It reports (-1, -1) on lift and while a second finger is down. Its Bool action presses on contact, releases for a second finger and presses again when that finger lifts. `TouchDelta` and `TouchPinch` are rates: pixels divided by frame time. `TouchDelta` returns to 0 the frame after. Mouse bindings never fire for touches.
- A touch that begins on an Active GuiObject, a button, a TextBox or anywhere in a ScrollingFrame does not reach actions.

Known divergences from the measurements:

- With two ScreenGuis under one pointer, each kind of event goes through both before the next kind. Measured: the ScreenGui in front gets all its events of that input first. After a mouse press on the front ScreenGui and a release over the one behind, the objects there also get `InputEnded`.
- During a mouse drag with a UIDragDetector, `DragContinue` follows the hover events, and objects behind the dragged one get `InputBegan`. Measured: `DragContinue` comes first, hovered objects get no `InputChanged`, and the press stops at the dragged object.
- Rates (`MouseWheel`, `TouchDelta`, `TouchPinch`) arrive on the next `environment.heartbeat` after the input, divided by that heartbeat's time, then 0 on the following heartbeat. Measured: they arrive in the frame of the input, then 0 the next frame.
- A direction key held before a GuiObject is selected does not move the selection. Measured: the held direction key also moves native selection; how soon and how often was not measured.
- The first wheel notch over a GuiObject arrives as `InputChanged`. Measured: the first notch arrives as `InputBegan` and later notches as `InputChanged`.

Modelling choices, not measured:

- `TouchPinch` returning to 0 the frame after is modelled on `TouchDelta` and the wheel.
- Direction2D composites and modifier checks count every key whose press reached actions, including a key held before the composite's context was enabled: hold W with the context disabled, enable it, press D, and the composite reads (0.707, 0.707). The ignore-while-held rule was measured for Bool actions only.
- The ignore-while-held rule also applies to `MouseLeftButton`, `MouseRightButton` and `TouchPosition` presses.
- A wheel anywhere in a ScrollingFrame delivers nothing. Over a TextBox that is not Active, a bound wheel action raises `unsupported_simulated_input`. Over a button, the service `InputChanged` reports game processed.
- Actions fire after the service input events of the same input.
- W, A, S and D under selection repeat like held arrows.
- ButtonR2 with a selected GuiObject that is not a button is consumed without events. Whether `MouseButton1Down` fires at an R2 press is not measured, and the host does not fire it. If selection moves during an R2 press, the button that got `InputBegan` gets `InputEnded` at release, and neither button gets a click or `Activated`.
- A right press released away from its button, including over a different button, fires no `MouseButton2Click` or `MouseButton2Up` anywhere, as for the left button.
- Disconnecting the virtual gamepad while a pad button is held leaves its action pressed.
- A StarterGui whose `GetCoreGuiEnabled` has no simulation counts as the PlayerList default (on), so Tab does not reach actions. Other errors from that call propagate.
- Closing the host releases no InputActions held by keys, mouse buttons or touches, the same as for keys. It discards pending rates without delivering them.

`secondFinger({ x, y, down })` drives a second touch while the first is down: the first call places it, later calls with `down = true` move it and `down = false` lifts it. It emits service `InputBegan`, `InputChanged`, `InputEnded` and the Touch events with its own InputObject, and no GuiObject events.

These raise `unsupported_simulated_input` because they were not measured:

- A right press on a GuiObject other than a button.
- Lifting the first finger while the second is down, when a touch action is bound or `secondFinger` placed the second.
- A second finger while a `TouchDelta` action is bound.
- A second finger with bound `TouchPosition` or `TouchPinch` actions when the first touch began on a consuming GuiObject or the second lands on a GuiObject.
- A `TouchPosition`, `TouchDelta`, `TouchPinch`, `MousePosition`, `MouseLeftButton` or `MouseRightButton` binding on an action of the wrong Type.
- `MouseDelta`, `MouseX`, `MouseY` and `MouseNoButton` bindings.

### `Roblox.experienceHost`

Source: [src/roblox/experience-host.luau](../../src/roblox/experience-host.luau).

`create(options: Options) -> CaseHost`; `endpoint(decode, body, requires?) -> Endpoint`; `respond(registry, capabilities, now, actor, value) -> Response`; `remoteTransport(context, remote, actors, playerFor?) -> Transport`; `remoteResponder(registry, capabilities, now, actor, authorize) -> handler`; `nativeEngine() -> Engine`

Returns: A case host, endpoint, response or transport over explicit operations.

Failures: Invalid requests, missing capabilities and authorization refusals remain failed responses or raise at the host boundary.

```luau
local host = Roblox.experienceHost.create(experienceOptions)
```

### `Roblox.multiplayer`

Source: [src/roblox/multiplayer.luau](../../src/roblox/multiplayer.luau).

`server(context: Context, options: ServerOptions) -> CaseHost`; `client(options: ClientOptions) -> () -> ()`; `undeliverable(storage: DeliveryStorage, reason: DeliveryReason, detail: string) -> boolean`; `DELIVERY_CHANNEL: string`

Returns: A coordinated server host, a client disconnect function, or whether a delivery report was sent.

Failures: Missing roles, refused requests and expired deadlines fail. The caller supplies role authorization.

`undeliverable` fires `reason` (`request_missing`, `run_id_mismatch` or `remote_missing`) and `detail` through the `VerifyDelivery` channel that the server runner creates for a `players` run. It returns `false` when the channel is absent. The server runner ends the run with the first report. `ClientOptions.undeliverable` is called once when the client receives a message for a different run, with `run_id_mismatch`.

```luau
local disconnect = Roblox.multiplayer.client(multiplayerClientOptions)
disconnect()
if not remote then
	Roblox.multiplayer.undeliverable(game:GetService("ReplicatedStorage"), "remote_missing", "no session remote")
end
```

### `Roblox.reportChannel`

Source: [src/roblox/report-channel.luau](../../src/roblox/report-channel.luau).

`envelope(runId, report) -> Envelope`; `receive(value, runId) -> Report`; `publish(runId, report, encode, emit) -> ()`; `collect(bytes, runId, decode) -> Report`

Returns: Run-bound report envelopes, emitted lines or validated received reports.

Failures: Wrong run identity, invalid reports and incomplete/conflicting chunks raise.

```luau
local envelope = Roblox.reportChannel.envelope("run-1", report)
local received = Roblox.reportChannel.receive(envelope, "run-1")
```

### `Roblox.playerEntry`

Source: [src/roblox/player-entry.luau](../../src/roblox/player-entry.luau).

`launch(raw, decode) -> Launch?`; `run(launch, factory, encode, emit) -> Report`

Returns: The launch the [Player host](../execution.md#published-player-execution) sent, or `nil` for a join without one; then the report of the selected cases, emitted as framed lines.

Use it in the published test place. Read `Player:GetJoinData().LaunchData` and pass it to `launch` with a JSON decoder. When it returns a launch, `run` a factory that takes host `"player"` and the run id and returns `{ cases, options, now }`. It depends only on the core and the report channel, so a place can ship it without the rest of the Roblox module. Emit through the output the log keeps, such as `print`. `Launch` is `{ runId, entry?, caseIds? }`. Authorize the joined player in the place before running; a launch grants nothing.

Failures: `launch` returns `nil` for missing, oversized, malformed or duplicate selections. `run` raises what case selection raises.

```luau
local value = Roblox.playerEntry.launch(player:GetJoinData().LaunchData, function(raw)
	return HttpService:JSONDecode(raw)
end)
if value ~= nil and authorized(player) then
	Roblox.playerEntry.run(value, entry, function(report)
		return HttpService:JSONEncode(report)
	end, print)
end
```

### `Roblox.progressChannel`

Source: [src/roblox/progress-channel.luau](../../src/roblox/progress-channel.luau).

`publisher(runId, token, emit) -> RunProgress`; `collect(rows, token, runId) -> Collected`; `read: string`; `readPage(token, afterSequence) -> string`; `LOGGER: string`

Returns: A publisher, validated log events, or Studio source for a log read.

Failures: Invalid run tokens and log fields fail validation. Collection preserves diagnostics for refused events.

```luau
local source = Roblox.progressChannel.readPage("token", 0)
```

### `Roblox.uiAudit`

Source: [src/roblox/init.luau](../../src/roblox/init.luau).

`collect(options?) -> Dump`; `decode(value: unknown) -> Dump`; `analyze(dump, options?) -> Report`; `contrastRatio(left, right) -> number`; `isAbove(dump, left, right) -> boolean`; `SCHEMA_VERSION: number`; `RULES: { [string]: Severity }`

Returns: UI facts, a validated dump, rule findings, contrast or ordering observations.

CanvasGroup elements record styled `groupTransparency` and cumulative `opacity`. Roots record opacity inherited from the selected root and its ancestors. Decoding derives descendant opacity and rejects contradictory projections. Missing opacity fields default to opaque. Contrast flattens each group's contents before applying its transparency; unknown image paint remains unproved. Fully transparent groups contribute no text findings, but their input targets remain active.

Failures: Invalid dumps and options raise. Collection needs native or explicitly supplied UI facts. Findings do not replace visual review.

```luau
local contrast = Roblox.uiAudit.contrastRatio({ r = 0, g = 0, b = 0 }, { r = 1, g = 1, b = 1 })
assert(contrast == 21)
```
