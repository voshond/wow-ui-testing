return {
	specs = "spec/fixtures/lint/",
	lint = {
		include = "spec/fixtures/lint/LintAddon",
		exclude = "*/Libs/*",
		globals = { "SLASH_LINTADDON*" },
		allow = { "LibStub" },
	},
}
