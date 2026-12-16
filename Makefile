app := $(HOME)/.cache/macmage/LiveSubtitles

$(app): Audio.swift Captions.swift Scribe.swift main.swift
	mkdir -p "$(@D)"
	swiftc -O $^ -o "$@"

.PHONY: toggle
toggle:
	@pkill -x -u "$$UID" LiveSubtitles || { test $$? = 1 && $(MAKE) -s "$(app)" && exec "$(app)"; }
