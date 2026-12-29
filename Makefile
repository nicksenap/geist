.PHONY: build release test install app run stop restart log clean help

BIN      := geist
PREFIX   ?= $(HOME)/.local/bin
RELEASE  := .build/release/$(BIN)
APP      ?= $(HOME)/Applications/Geist.app

build:            ## Debug build
	swift build

release:          ## Optimized build
	swift build -c release

test:             ## Run unit tests
	swift test

install: release  ## Install the CLI to $(PREFIX) (rm first: overwriting in place gets the binary SIGKILLed)
	@mkdir -p $(PREFIX)
	rm -f $(PREFIX)/$(BIN)
	cp $(RELEASE) $(PREFIX)/$(BIN)
	@echo "installed $(PREFIX)/$(BIN)"

app: release      ## Wrap the release binary in Geist.app; grant Accessibility to it once
	@pkill -f "$(APP)/Contents/MacOS/$(BIN)" || true
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS"
	cp Support/Info.plist "$(APP)/Contents/Info.plist"
	cp $(RELEASE) "$(APP)/Contents/MacOS/$(BIN)"
	codesign --force --sign - "$(APP)"
	@echo "built $(APP)"

run:              ## Start Geist.app
	open "$(APP)"

stop:             ## Stop Geist.app
	-pkill -f "$(APP)/Contents/MacOS/$(BIN)"

restart: app run  ## Rebuild Geist.app and relaunch it

log:              ## Tail the log
	tail -f "$(HOME)/Library/Application Support/Geist/geist.log"

clean:
	swift package clean

help:
	@grep -E '^[a-z-]+:.*##' Makefile | sed -E 's/:.*## /\t/'
