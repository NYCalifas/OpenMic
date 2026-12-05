# Common tasks. CI runs the same targets.
.PHONY: bootstrap project build test test-core lint format clean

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

lint:
	swiftlint lint

clean:
	rm -rf OpenMic.xcodeproj DerivedData Packages/OpenMicCore/.build
