.PHONY: build release test explore race fuzz full install app run stop restart log clean help signing lint format check

BIN      := geist
PREFIX   ?= $(HOME)/.local/bin
RELEASE  := .build/release/$(BIN)
APP      ?= $(HOME)/Applications/Geist.app
# macOS ties the Accessibility grant to the signature. An ad-hoc signature changes with every build, so the grant
# would have to be redone each time; a certificate keeps it. `make signing` creates one, used when it exists.
KEYCHAIN := $(HOME)/Library/Keychains/geist-signing.keychain-db
SIGN     ?= $(if $(wildcard $(KEYCHAIN)),Geist Local Signing,-)
SIGNFLAGS := $(if $(wildcard $(KEYCHAIN)),--keychain "$(KEYCHAIN)",)

FUZZ     ?= 50

build:            ## Debug build
	swift build

release:          ## Optimized build
	swift build -c release

test:             ## Run unit tests
	swift test

explore:          ## Tests with the exhaustive models searched one step deeper (slow)
	GEIST_EXTRA_DEPTH=1 swift test

fuzz:             ## Random tests with FUZZ times the usual input (default 50)
	GEIST_FUZZ=$(FUZZ) swift test --filter 'PropertyTests|longRandomRuns'

full: check race explore fuzz  ## Everything: lint, tests, Thread Sanitizer, deeper models, fuzzing

race:             ## Tests under Thread Sanitizer
	swift test --sanitize=thread

lint:             ## Formatting and SwiftLint (complexity, length, no comments); warnings fail
	swift format lint --strict -r Sources Tests Package.swift
	swiftlint lint --strict --quiet

format:           ## Reformat in place and apply SwiftLint's automatic fixes
	swift format format -i -r Sources Tests Package.swift
	swiftlint --fix --quiet

check: lint test  ## Everything CI would run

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
	codesign --force --sign "$(SIGN)" $(SIGNFLAGS) "$(APP)"
	@echo "built $(APP)"

signing:          ## One-time: a self-signed code-signing certificate in its own keychain, so rebuilds keep the Accessibility grant
	@test ! -f "$(KEYCHAIN)" || { echo "already set up: $(KEYCHAIN)"; exit 1; }
	@D=$$(mktemp -d) && cd $$D && \
	openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 3650 -subj "/CN=Geist Local Signing" \
	  -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" -addext "basicConstraints=critical,CA:false" 2>/dev/null && \
	openssl pkcs12 -export -inkey key.pem -in cert.pem -out id.p12 -passout pass:geist -name "Geist Local Signing" && \
	security create-keychain -p "" "$(KEYCHAIN)" && security set-keychain-settings "$(KEYCHAIN)" && security unlock-keychain -p "" "$(KEYCHAIN)" && \
	security import id.p12 -k "$(KEYCHAIN)" -P geist -T /usr/bin/codesign && \
	security set-key-partition-list -S apple-tool:,apple: -s -k "" "$(KEYCHAIN)" >/dev/null && \
	security list-keychains -d user -s $$(security list-keychains -d user | tr -d '"') "$(KEYCHAIN)"; rm -rf $$D
	@echo "created $(KEYCHAIN); run: make app"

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
