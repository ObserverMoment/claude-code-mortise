.ONESHELL:
SHELL := bash
.SHELLFLAGS := -euo pipefail -c

DERIVED_DATA := .build/DerivedData

.PHONY: generate build run

generate: # Generate the Xcode project
	mise exec -- tuist install
	mise exec -- tuist generate --no-open

build: generate # Build the app
	xcodebuild -workspace Tally.xcworkspace -scheme Tally -configuration Debug -derivedDataPath $(DERIVED_DATA) build

run: build # Build and open the app
	open "$(DERIVED_DATA)/Build/Products/Debug/Tally.app"
