--!strict

export type Point = { x: number, y: number }
export type Rect = { read x: number, read y: number, read width: number, read height: number }
export type Seen = {
	read rect: Rect,
	read shown: Rect?,
	read visible: boolean,
	read enabled: boolean,
	read scroll: Rect?,
}
export type Target = {
	read see: () -> Seen?,
	read reaches: (at: Point) -> boolean,
}

return nil
