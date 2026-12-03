--!strict

return {
	lute = {
		lint = {
			ignores = {
				"build/**",
			},
			globals = {},
			rulepaths = {
				"tools/module-boundary.luau",
				"tools/specification-policy.luau",
				"src/checks/lint-rules/global_table_usage.luau",
				"src/checks/lint-rules/type_check_inside_call.luau",
				"src/checks/lint-rules/bad_string_escape.luau",
				"src/checks/lint-rules/type_boundaries.luau",
				"src/checks/lint-rules/source_directives.luau",
			},
			ruleconfigs = {
				specification_policy = {
					ignores = {
						"tests/environment.verify.luau",
						"tests/consumer.verify.luau",
						"tests/checks.lute.verify.luau",
					},
				},
				global_table_usage = {
					options = {
						allow = { "src/lute/chunk.luau", "src/lute/loader.luau", "tests/loader.lute.verify.luau" },
					},
				},
				global_function_in_scope = { off = true },
				unused_variable = { off = true },
			},
		},
	},
}
