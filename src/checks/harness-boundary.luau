--!strict

local syntax = require "@std/syntax"
local Visitor = require "@std/syntax/visitor"

export type Edge = { target: string, harness: boolean, eager: boolean }
export type Scan = { edges: { Edge }, gated: boolean }
export type Config = {
	read modules: { string },
	read entries: { string },
	read read: (path: string) -> string,
	read resolve: (from: string, request: string) -> string?,
	read isHarness: (name: string) -> boolean,
	read external: ((path: string) -> boolean)?,
}
type Value = { expression: syntax.CstExpr?, harness: boolean }
type Uses = { live: number, harness: number }
type Logic = {
	truthy: { [syntax.CstLocal]: boolean },
	falsy: { [syntax.CstLocal]: boolean },
	implies: (syntax.CstExpr) -> boolean,
	denies: (syntax.CstExpr) -> boolean,
}

local PASSES = 12

local function stringOf(node: syntax.CstExpr?): string?
	return if node ~= nil and node.tag == "string" then node.value.text else nil
end

local function firstArgument(node: syntax.CstExprCall): syntax.CstExpr?
	for _, argument in node.arguments do
		return argument
	end
	return nil
end

local function callsGlobal(node: syntax.CstExpr, name: string): boolean
	return node.tag == "call" and node.func.tag == "global" and node.func.name.text == name
end

local function requested(node: syntax.CstExpr): string?
	if node.tag == "indexname" or node.tag == "group" then
		return requested(node.expression)
	elseif node.tag == "call" and callsGlobal(node, "require") then
		return stringOf(firstArgument(node))
	end
	return nil
end

local function exits(block: syntax.CstStatBlock): boolean
	local last = block.statements[#block.statements]
	return last ~= nil
		and (
			last.tag == "return"
			or last.tag == "break"
			or last.tag == "continue"
			or (last.tag == "expression" and callsGlobal(last.expression, "error"))
		)
end

local function compared(node: syntax.CstExprBinary): (syntax.CstExpr?, syntax.CstExpr?)
	for _, pair in { { node.lhsOperand, node.rhsOperand }, { node.rhsOperand, node.lhsOperand } } do
		local tag = pair[2].tag
		if tag == "nil" or tag == "boolean" or tag == "string" or tag == "number" then
			return pair[1], pair[2]
		end
	end
	return nil, nil
end

local function absent(node: syntax.CstExpr): boolean
	return node.tag == "nil" or (node.tag == "boolean" and node.value == false)
end

local function logic(isHarness: (name: string) -> boolean): Logic
	local truthy: { [syntax.CstLocal]: boolean }, falsy: { [syntax.CstLocal]: boolean } = {}, {}
	local implies: (syntax.CstExpr) -> boolean
	local denies: (syntax.CstExpr) -> boolean

	local function names(node: syntax.CstExpr?): boolean
		local text = stringOf(node)
		return text ~= nil and isHarness(text)
	end

	function implies(node: syntax.CstExpr): boolean
		if absent(node) then
			return true
		elseif node.tag == "group" then
			return implies(node.expression)
		elseif node.tag == "cast" then
			return implies(node.operand)
		elseif node.tag == "local" then
			return truthy[node["local"]] == true
		elseif node.tag == "global" then
			return isHarness(node.name.text)
		elseif node.tag == "indexname" then
			return isHarness(node.index.text) or implies(node.expression)
		elseif node.tag == "index" then
			return names(node.index) or implies(node.expression)
		elseif node.tag == "call" then
			for _, argument in node.arguments do
				if names(argument) then
					return true
				end
			end
			return node.func.tag == "indexname" and node.func.accessor.text == ":" and implies(node.func.expression)
		elseif node.tag == "unary" then
			return node.operator.text == "not" and denies(node.operand)
		elseif node.tag == "binary" then
			local operator = node.operator.text
			if operator == "and" then
				return implies(node.lhsOperand) or implies(node.rhsOperand)
			elseif operator == "or" then
				return implies(node.lhsOperand) and implies(node.rhsOperand)
			end
			local value, constant = compared(node)
			if value == nil or constant == nil then
				return false
			elseif operator == "==" then
				return if absent(constant) then denies(value) else names(constant) or implies(value)
			end
			return operator == "~=" and constant.tag == "nil" and implies(value)
		elseif node.tag == "conditional" then
			local holds = implies(node.condition) or implies(node.thenExpr)
			local reached = denies(node.condition)
			for _, arm in node.elseifs do
				holds = holds and (reached or implies(arm.condition) or implies(arm.thenExpr))
				reached = reached or denies(arm.condition)
			end
			return holds and (reached or implies(node.elseExpr))
		end
		return false
	end

	function denies(node: syntax.CstExpr): boolean
		if node.tag == "boolean" then
			return node.value
		elseif node.tag == "string" or node.tag == "number" or node.tag == "table" or node.tag == "function" then
			return true
		elseif node.tag == "group" then
			return denies(node.expression)
		elseif node.tag == "cast" then
			return denies(node.operand)
		elseif node.tag == "local" then
			return falsy[node["local"]] == true
		elseif node.tag == "unary" then
			return node.operator.text == "not" and implies(node.operand)
		elseif node.tag == "binary" then
			local operator = node.operator.text
			if operator == "and" then
				return denies(node.lhsOperand) and denies(node.rhsOperand)
			elseif operator == "or" then
				return denies(node.lhsOperand) or denies(node.rhsOperand)
			end
			local value, constant = compared(node)
			if value == nil or constant == nil then
				return false
			elseif operator == "==" then
				return absent(constant) and implies(value)
			end
			return operator == "~=" and (names(constant) or (constant.tag == "nil" and denies(value)))
		end
		return false
	end

	return { truthy = truthy, falsy = falsy, implies = implies, denies = denies }
end

local function scan(source: string, resolve: (request: string) -> string?, isHarness: (name: string) -> boolean): Scan
	local root = syntax.parseBlock(source)
	local flow = logic(isHarness)
	local implies, denies = flow.implies, flow.denies
	local edges: { Edge }, gated = {}, false
	local bound: { [syntax.CstLocal]: Edge } = {}
	local uses: { [syntax.CstLocal]: Uses } = {}
	local values: { [syntax.CstLocal]: { Value } } = {}

	local function pass()
		edges, bound, uses, values, gated = {}, {}, {}, {}, false
		local depth, deferred = 0, 0
		local visitor = Visitor.create()
		local function expression(node: syntax.CstExpr, harness: boolean)
			depth += if harness then 1 else 0
			Visitor.visitExpression(node, visitor)
			depth -= if harness then 1 else 0
		end
		local function block(node: syntax.CstStatBlock, harness: boolean)
			depth += if harness then 1 else 0
			deferred += 1
			Visitor.visitBlock(node, visitor)
			deferred -= 1
			depth -= if harness then 1 else 0
		end
		local function record(variable: syntax.CstLocal, node: syntax.CstExpr?)
			local known = values[variable] or {}
			values[variable] = known
			table.insert(known, { expression = node, harness = depth > 0 })
		end
		visitor.visitStatBlock = function(node: syntax.CstStatBlock): boolean
			local before = depth
			for _, statement in node.statements do
				Visitor.visitStatement(statement, visitor)
				local stops = false
				if statement.tag == "conditional" then
					stops = #statement.elseifs == 0
						and statement.elseBlock == nil
						and exits(statement.thenBlock)
						and denies(statement.condition)
				elseif statement.tag == "expression" and statement.expression.tag == "call" then
					local argument = firstArgument(statement.expression)
					stops = callsGlobal(statement.expression, "assert") and argument ~= nil and implies(argument)
				end
				if stops and depth == before then
					depth += 1
					gated = gated or node == root
				end
			end
			depth = before
			return false
		end
		visitor.visitStatIf = function(node: syntax.CstStatIf): boolean
			expression(node.condition, false)
			if node.conditionLocal ~= nil then
				record(node.conditionLocal, node.condition)
			end
			block(node.thenBlock, implies(node.condition))
			local reached = denies(node.condition)
			for _, arm in node.elseifs do
				expression(arm.condition, reached)
				if arm.conditionLocal ~= nil then
					record(arm.conditionLocal, arm.condition)
				end
				block(arm.thenBlock, reached or implies(arm.condition))
				reached = reached or denies(arm.condition)
			end
			if node.elseBlock ~= nil then
				block(node.elseBlock, reached)
			end
			return false
		end
		visitor.visitExprIfElse = function(node: syntax.CstExprIfElse): boolean
			expression(node.condition, false)
			deferred += 1
			expression(node.thenExpr, implies(node.condition))
			local reached = denies(node.condition)
			for _, arm in node.elseifs do
				expression(arm.condition, reached)
				expression(arm.thenExpr, reached or implies(arm.condition))
				reached = reached or denies(arm.condition)
			end
			expression(node.elseExpr, reached)
			deferred -= 1
			return false
		end
		visitor.visitExprBinary = function(node: syntax.CstExprBinary): boolean
			local operator = node.operator.text
			local lazy = operator == "and" or operator == "or"
			expression(node.lhsOperand, false)
			deferred += if lazy then 1 else 0
			expression(
				node.rhsOperand,
				(operator == "and" and implies(node.lhsOperand)) or (operator == "or" and denies(node.lhsOperand))
			)
			deferred -= if lazy then 1 else 0
			return false
		end
		visitor.visitExprFunction = function(): boolean
			deferred += 1
			return true
		end
		visitor.visitExprFunctionEnd = function()
			deferred -= 1
		end
		visitor.visitStatWhile = function(node: syntax.CstStatWhile): boolean
			expression(node.condition, false)
			block(node.body, implies(node.condition))
			return false
		end
		visitor.visitTypeTypeof = function(): boolean
			return false
		end
		visitor.visitExprLocal = function(node: syntax.CstExprLocal): boolean
			local seen = uses[node["local"]] or { live = 0, harness = 0 }
			uses[node["local"]] = seen
			if depth > 0 then
				seen.harness += 1
			else
				seen.live += 1
			end
			return true
		end
		visitor.visitExprCall = function(node: syntax.CstExprCall): boolean
			local request = requested(node)
			local target = if request ~= nil then resolve(request) else nil
			if type(target) == "string" then
				edges[#edges + 1] = { target = target, harness = depth > 0, eager = depth + deferred == 0 }
			end
			return true
		end
		local function declared(node: syntax.CstStatLocal | syntax.CstStatConst): boolean
			local expressions: { syntax.CstExpr } = {}
			for _, value in node.values do
				local before = #edges
				Visitor.visitExpression(value, visitor)
				expressions[#expressions + 1] = value
				if requested(value) ~= nil and #edges == before + 1 then
					bound[node.variables[#expressions]] = edges[#edges]
				end
			end
			local index = 0
			for _, variable in node.variables do
				index += 1
				record(variable, expressions[index] or expressions[#expressions])
			end
			return false
		end
		visitor.visitStatLocalDeclaration = declared
		visitor.visitStatConstDeclaration = declared
		visitor.visitStatAssign = function(node: syntax.CstStatAssign): boolean
			local expressions: { syntax.CstExpr } = {}
			for _, value in node.values do
				expressions[#expressions + 1] = value
			end
			local index = 0
			for _, variable in node.variables do
				index += 1
				if variable.tag == "local" then
					record(variable["local"], expressions[math.min(index, #expressions)])
				end
			end
			return true
		end
		Visitor.visitBlock(root, visitor)
	end

	for _ = 1, PASSES do
		pass()
		local changed = false
		for variable, sources in values do
			local whenTruthy, whenFalsy, given = true, true, false
			for _, held in sources do
				local node = held.expression
				if node == nil then
					whenFalsy = whenFalsy and held.harness
					continue
				end
				given = given or node.tag ~= "nil"
				whenTruthy = whenTruthy and (held.harness or implies(node))
				whenFalsy = whenFalsy and (held.harness or denies(node))
			end
			if given and whenTruthy and not flow.truthy[variable] then
				flow.truthy[variable], changed = true, true
			end
			if given and whenFalsy and not flow.falsy[variable] then
				flow.falsy[variable], changed = true, true
			end
		end
		if not changed then
			break
		end
	end
	for variable, edge in bound do
		local seen = uses[variable]
		if seen ~= nil and seen.live == 0 and seen.harness > 0 then
			edge.harness = true
		end
	end
	return { edges = edges, gated = gated }
end

local function check(config: Config): { string }
	assert(#config.entries > 0, "the harness boundary needs at least one entry script")
	local shipped: { [string]: boolean }, scans: { [string]: Scan } = {}, {}
	for _, path in config.modules do
		shipped[path] = true
	end
	local function scanOf(path: string): Scan
		local held = scans[path]
		if held == nil then
			held = scan(config.read(path), function(request: string): string?
				local target = config.resolve(path, request)
				if target == nil or (config.external ~= nil and config.external(target)) then
					return nil
				end
				return target
			end, config.isHarness)
			scans[path] = held
		end
		return held
	end
	local live: { [string]: boolean }, reasons: { [string]: string } = {}, {}
	local findings: { string }, pending: { string } = {}, {}
	for _, entry in config.entries do
		shipped[entry] = true
		if scanOf(entry).gated then
			reasons[entry] = "it stops unless the harness is present"
		else
			live[entry] = true
			pending[#pending + 1] = entry
		end
	end
	while #pending > 0 do
		local path = assert(table.remove(pending))
		for _, edge in scanOf(path).edges do
			if edge.harness then
				reasons[edge.target] = reasons[edge.target] or "only harness code in " .. path .. " uses it"
			elseif not shipped[edge.target] then
				if edge.eager then
					findings[#findings + 1] = ("%s: it cannot load without %s, which is not shipped"):format(
						path,
						edge.target
					)
				end
			elseif not live[edge.target] then
				live[edge.target] = true
				pending[#pending + 1] = edge.target
			end
		end
	end
	local unreached: { string } = {}
	for path in shipped do
		if not live[path] then
			unreached[#unreached + 1] = path
		end
	end
	table.sort(unreached)
	for _, path in unreached do
		for _, edge in scanOf(path).edges do
			reasons[edge.target] = reasons[edge.target] or "only " .. path .. " requires it"
		end
	end
	for _, path in unreached do
		findings[#findings + 1] = ("%s: %s"):format(path, reasons[path] or "no live entry or module requires it")
	end
	table.sort(findings)
	return findings
end

return table.freeze { scan = scan, check = check }
