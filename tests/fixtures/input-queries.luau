--!strict

return [==[
local input=game:GetService("UserInputService")
local Codes,Kinds=Enum.KeyCode,Enum.UserInputType
local function ask(method,...)
 local given=table.pack(...)
 local ok,value=pcall(function() return input[method](input,table.unpack(given,1,given.n)) end)
 if type(value)=="table" then value="#"..#value end
 return if ok then tostring(value) else string.gsub(tostring(value),"^.-:%d+: ","")..""
end
local function expect(wanted,method,...)
 local found=ask(method,...)
 assert(found==wanted,method..": expected "..wanted..", saw "..found)
end
for _,code in {"ButtonA","ButtonL2","Thumbstick1","Up","Return","Unknown","W","MouseLeftButton","World95"} do
 expect("false","IsKeyDown",Codes[code])
 for _,kind in {"Gamepad1","Gamepad2","Keyboard"} do expect("false","IsGamepadButtonDown",Kinds[kind],Codes[code]) end
end
for _,kind in {"MouseButton1","MouseButton2","MouseButton3","MouseMovement","MouseWheel","Keyboard","Touch","Gamepad1"} do
 expect("false","IsMouseButtonPressed",Kinds[kind])
end
for kind,controls in {Gamepad1="#24",Gamepad8="#24",Keyboard="#0",Touch="#0"} do
 expect(controls,"GetGamepadState",Kinds[kind])
 expect("false","GetGamepadConnected",Kinds[kind])
 expect(tostring(controls=="#24"),"IsNavigationGamepad",Kinds[kind])
end
expect("#0","GetKeysPressed")
expect("#0","GetMouseButtonsPressed")
expect("false","IsKeyDown","W")
expect("false","IsKeyDown","Unknown")
expect("false","IsKeyDown",119)
expect("false","IsMouseButtonPressed","MouseButton1")
expect("#24","GetGamepadState","Gamepad1")
expect("Argument 1 missing or nil","IsKeyDown")
expect("Argument 1 missing or nil","IsGamepadButtonDown")
expect("Argument 2 missing or nil","IsGamepadButtonDown",Kinds.Gamepad1)
expect("Unable to cast string to KeyCode","IsKeyDown","Nope")
expect("Unable to cast bool to KeyCode","IsKeyDown",true)
expect("Unable to cast double to KeyCode","IsKeyDown",99999)
expect("Unable to cast Instance to KeyCode","IsKeyDown",workspace)
expect("Unable to cast Vector3 to KeyCode","IsKeyDown",Vector3.zero)
expect("Unable to cast UserInputType to KeyCode","IsKeyDown",Kinds.Keyboard)
expect("Unable to cast KeyCode to UserInputType","IsMouseButtonPressed",Codes.W)
expect("Unable to cast KeyCode to UserInputType","GetGamepadState",Codes.W)
assert(Codes.Unknown==Codes.None and Codes:FromName("Unknown")==Codes.None and Codes.Unknown.Name=="None","Unknown is None")
return true
]==]
