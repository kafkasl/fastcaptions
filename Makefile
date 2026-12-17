app := $(HOME)/.cache/macmage/LiveSubtitles

models := $(dir $(app))campplus-v2
url := https://huggingface.co/FluidInference/campplus-coreml/resolve/f316edbc70d9023a94aaf8965538aba4330dc28e
$(app): Audio.swift Captions.swift Scribe.swift Speakers.swift main.swift | $(models)/ready
	mkdir -p "$(@D)"
	swiftc -O $^ -o "$@"

$(models)/ready: SHELL := /bin/bash
$(models)/ready:
	mkdir -p "$(@D)"
	cd "$(@D)" && curl -fsSL --retry 2 --create-dirs -o '#1/#2' \
	  '$(url)/{CamPlusPreprocessor_v2.mlmodelc,CamPlusPlus_v2.mlmodelc}/{coremldata.bin,model.mil,weights/weight.bin,analytics/coremldata.bin,metadata.json}'
	cd "$(@D)" && cat CamPlus{Preprocessor,Plus}_v2.mlmodelc/{coremldata.bin,model.mil,weights/weight.bin,analytics/coremldata.bin,metadata.json} | \
	  shasum -a 256 | grep -q '^568b2c77e4f8cf50a2b4f936cc70c639d8a8f286528799803ad5453d66cef57d '
	touch "$@"
.PHONY: toggle
toggle:
	@pkill -x -u "$$UID" LiveSubtitles || { test $$? = 1 && $(MAKE) -s "$(app)" && exec "$(app)"; }
