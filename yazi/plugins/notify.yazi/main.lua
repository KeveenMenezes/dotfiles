-- notify: a yazi notification for scripts run by keys (yazi/scripts/tools.py):
-- `ya emit plugin notify copied: src/a.txt` (words joined by a space; --level=warn or --level=error before them)
return {
	entry = function(_, job)
		local words = {}
		for i = 1, #job.args do
			words[#words + 1] = tostring(job.args[i])
		end
		ya.notify({
			title = "yazi",
			content = table.concat(words, " "),
			timeout = 4,
			level = job.args.level or "info",
		})
	end,
}
