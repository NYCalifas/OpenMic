# Common tasks. CI runs the same targets.
.PHONY: bootstrap project build test test-core lint clean archive testflight check-signing diagrams docs-check

SCHEME := OpenMic
DESTINATION ?= platform=iOS Simulator,name=iPhone 18 Pro

bootstrap:            ## Install tools (macOS)
	brew install xcodegen swiftlint

project:              ## Generate OpenMic.xcodeproj from project.yml
	xcodegen generate

build: project        ## Build the app for the simulator
	xcodebuild -project OpenMic.xcodeproj -scheme $(SCHEME) -destination '$(DESTINATION)' build

test: project         ## App + Core tests on the simulator
	xcodebuild -project OpenMic.xcodeproj -scheme $(SCHEME) -destination '$(DESTINATION)' test

test-core:            ## Core tests only (fast; macOS or Linux)
	swift test --package-path Packages/OpenMicCore

# ---- TestFlight -------------------------------------------------------------
# Build number = UTC timestamp, so every upload is unique and increasing.
# Evaluated once (`:=`): a `?=` default re-runs `date` at each use, so the echoed
# number could differ from the archived one when the minute rolls over.
ifndef BUILD_NUMBER
BUILD_NUMBER := $(shell date -u +%Y%m%d%H%M)
endif
ARCHIVE      := build/OpenMic.xcarchive
-include Config/asc.env
ASC_AUTH := $(if $(ASC_KEY_ID),-authenticationKeyPath "$(ASC_KEY_PATH)" -authenticationKeyID $(ASC_KEY_ID) -authenticationKeyIssuerID $(ASC_ISSUER_ID),)

check-signing:        ## Fails early if no team is set
	@grep -Eq '^DEVELOPMENT_TEAM *= *[A-Z0-9]{10}' Config/Local.xcconfig 2>/dev/null || \
	  (echo "Set DEVELOPMENT_TEAM in Config/Local.xcconfig (see Config/Local.xcconfig.example)"; exit 1)

archive: check-signing project   ## Release archive for App Store Connect
	xcodebuild -project OpenMic.xcodeproj -scheme $(SCHEME) -configuration Release \
	  -destination 'generic/platform=iOS' -archivePath $(ARCHIVE) \
	  -allowProvisioningUpdates $(ASC_AUTH) \
	  CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) archive

testflight: archive   ## Archive and upload to TestFlight (internal testing)
	xcodebuild -exportArchive -archivePath $(ARCHIVE) \
	  -exportOptionsPlist Config/ExportOptions-TestFlight.plist -exportPath build/export \
	  -allowProvisioningUpdates $(ASC_AUTH)
	@echo "Uploaded build $(BUILD_NUMBER). It appears in App Store Connect › TestFlight after processing (5–30 min)."
	@# Keep each uploaded build's dSYMs so its crash reports can be symbolicated later.
	@mkdir -p build/dSYMs/$(BUILD_NUMBER) && cp -R $(ARCHIVE)/dSYMs/. build/dSYMs/$(BUILD_NUMBER)/

lint:
	swiftlint lint

# ---- Docs (docs-as-code; see CLAUDE.md "Keep the docs current") -------------
diagrams:             ## Regenerate the timeline and architecture SVGs from their JSON
	python3 scripts/render_timeline.py
	python3 scripts/render_architecture.py

docs-check:           ## Fails if a diagram SVG is out of date with its JSON (CI runs this)
	python3 scripts/render_timeline.py --check
	python3 scripts/render_architecture.py --check

clean:
	rm -rf OpenMic.xcodeproj DerivedData Packages/OpenMicCore/.build
