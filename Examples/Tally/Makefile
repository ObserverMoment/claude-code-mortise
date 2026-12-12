.ONESHELL:
SHELL := bash
.SHELLFLAGS := -euo pipefail -c

GHOSTTY_KIT_RELEASE := ghostty-1.4.0-mortise.1
DERIVED_DATA := .build/DerivedData

.PHONY: ghostty-kit generate build run

ghostty-kit: # Copy the prebuilt GhosttyKit from the package's release
	gh release download $(GHOSTTY_KIT_RELEASE) --repo ObserverMoment/claude-code-mortise --pattern GhosttyKit.xcframework.zip --dir .build --clobber
	rm -rf Frameworks/GhosttyKit.xcframework
	unzip -q .build/GhosttyKit.xcframework.zip -d Frameworks

generate: # Generate the Xcode project
	mise exec -- tuist install
	mise exec -- tuist generate --no-open

build: generate # Build the app
	xcodebuild -workspace Tally.xcworkspace -scheme Tally -configuration Debug -derivedDataPath $(DERIVED_DATA) build

run: build # Build and open the app
	open "$(DERIVED_DATA)/Build/Products/Debug/Tally.app"
