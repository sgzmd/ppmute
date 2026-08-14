# ppmute Makefile
# Builds ppmute as a proper macOS app bundle

SHELL := /bin/bash

# Variables
APP_NAME = ppmute
SRC = ppmute.swift
BUNDLE_ID = com.ppmute
VERSION = 1.0.0
MACOS_DEPLOYMENT_TARGET = 11.0

# Paths
BUILD_DIR = build
APP_DIR = $(BUILD_DIR)/$(APP_NAME).app
MACOS_DIR = $(APP_DIR)/Contents/MacOS
RESOURCES_DIR = $(APP_DIR)/Contents/Resources
BUILT_BIN = $(MACOS_DIR)/$(APP_NAME)

# Colors for output
BLUE = \033[1;34m
GREEN = \033[0;32m
YELLOW = \033[1;33m
NC = \033[0m

# Default target
.PHONY: all
all: info app

# Print info
.PHONY: info
info:
	@echo "$(BLUE)ppmute $(VERSION)$(NC)"
	@echo "Bundle ID: $(BUNDLE_ID)"
	@echo "Deployment Target: macOS $(MACOS_DEPLOYMENT_TARGET)+"

# Create app bundle directory structure
.PHONY: dirs
dirs: $(APP_DIR) $(MACOS_DIR) $(RESOURCES_DIR)

$(APP_DIR):
	mkdir -p $(APP_DIR)/Contents/MacOS
	mkdir -p $(APP_DIR)/Contents/Resources
	@echo "$(GREEN)Created app bundle structure$(NC)"

$(MACOS_DIR):
	mkdir -p $(MACOS_DIR)

$(RESOURCES_DIR):
	mkdir -p $(RESOURCES_DIR)

# Compile Swift source to binary
$(BUILT_BIN): $(SRC) | $(MACOS_DIR)
	@echo "$(YELLOW)Compiling $(SRC)...$(NC)"
	swiftc -O -framework MediaPlayer \
		-DNDEBUG \
		$(SRC) -o $(BUILT_BIN)
	chmod +x $(BUILT_BIN)
	@echo "$(GREEN)Binary ready: $(BUILT_BIN)$(NC)"

# Copy Info.plist
.PHONY: plist
plist: $(RESOURCES_DIR)/Info.plist

$(RESOURCES_DIR)/Info.plist: Info.plist | $(RESOURCES_DIR)
	cp Info.plist $(RESOURCES_DIR)
	@echo "$(GREEN)Copied Info.plist$(NC)"

# Create Info.plist if it doesn't exist
Info.plist:
	@echo "Creating default Info.plist..."
	@printf '%s\n' \
'<?xml version="1.0" encoding="UTF-8"?>' \
'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
'<plist version="1.0">' \
'<dict>' \
'	<key>CFBundleDevelopmentRegion</key>' \
'	<string>en</string>' \
'	<key>CFBundleExecutable</key>' \
'	<string>ppmute</string>' \
'	<key>CFBundleIconFile</key>' \
'	<string>AppIcon</string>' \
'	<key>CFBundleIdentifier</key>' \
'	<string>com.ppmute</string>' \
'	<key>CFBundleInfoDictionaryVersion</key>' \
'	<string>6.0</string>' \
'	<key>CFBundleName</key>' \
'	<string>ppmute</string>' \
'	<key>CFBundlePackageType</key>' \
'	<string>APPL</string>' \
'	<key>CFBundleShortVersionString</key>' \
'	<string>1.0.0</string>' \
'	<key>CFBundleSignature</key>' \
'	<string>????</string>' \
'	<key>CFBundleVersion</key>' \
'	<string>1</string>' \
'	<key>LSApplicationCategoryType</key>' \
'	<string>public.app-category.utilities</string>' \
'	<key>LSMinimumSystemVersion</key>' \
'	<string>$(MACOS_DEPLOYMENT_TARGET)</string>' \
'	<key>LSUIElement</key>' \
'	<false/>' \
'	<key>NSSecureCoding</key>' \
'	<true/>' \
'	<key>NSPrincipalClass</key>' \
'	<string>NSApplication</string>' \
'</dict>' \
'</plist>' > Info.plist
	@echo "$(GREEN)Created Info.plist$(NC)"

# Clean build artifacts
.PHONY: clean
clean:
	@echo "$(YELLOW)Cleaning build artifacts...$(NC)"
	rm -rf $(BUILD_DIR)
	rm -f *.swiftmodule *.swiftdoc
	@echo "$(GREEN)Clean complete$(NC)"

# Clean deep
.PHONY: distclean
distclean: clean
	rm -rf *.xcodeproj
	@echo "$(GREEN)Distclean complete$(NC)"

# Sign the app (ad-hoc for development)
.PHONY: sign
sign: $(RESOURCES_DIR)/Info.plist
	@echo "$(YELLOW)Signing app (ad-hoc)...$(NC)"
	codesign --entitlements entitlements.plist --options runtime -s - $(APP_DIR) --deep --force 2>/dev/null || \
	codesign -s - $(APP_DIR) --deep --force 2>/dev/null || true
	@echo "$(GREEN)App signed$(NC)"

# Build the full app bundle
.PHONY: app
app: dirs $(BUILT_BIN) plist sign info
	@echo ""
	@echo "$(GREEN)=== Build Complete! ===$(NC)"
	@echo ""
	@echo "App location: $(APP_DIR)"
	@echo "Version: $(VERSION)"
	@echo ""
	@echo "To run the app:"
	@echo "  open \"$(APP_DIR)\""
	@echo ""
	@echo "Or install to Applications:"
	@echo "  cp -r $(APP_DIR) /Applications/"
	@echo ""
	@echo "To view logs:"
	@echo "  log stream --style compact --predicate 'subsystem == \"$(BUNDLE_ID)\"'"
	@echo ""

# Install to /Applications
.PHONY: install
install: app
	@echo "$(YELLOW)Installing to /Applications...$(NC)"
	cp -r $(APP_DIR) /Applications/
	@echo "$(GREEN)Installed to /Applications/$(APP_NAME).app$(NC)"

# Uninstall from /Applications
.PHONY: uninstall
uninstall:
	@echo "$(YELLOW)Uninstalling from /Applications...$(NC)"
	rm -rf /Applications/$(APP_NAME).app
	@echo "$(GREEN)Uninstalled$(NC)"

# Run the app directly
.PHONY: run
run: app
	open "$(APP_DIR)"

# Create a distributable archive
.PHONY: archive
archive: app
	@echo "$(YELLOW)Creating distributable archive...$(NC)"
	mkdir -p archive
	ditto -c -k --keepParent "$(APP_DIR)" "archive/$(APP_NAME)-$(VERSION).zip"
	@echo "$(GREEN)Archive created: archive/$(APP_NAME)-$(VERSION).zip$(NC)"

# Check system requirements
.PHONY: check
check:
	@echo "$(YELLOW)Checking system requirements...$(NC)"
	@which swiftc > /dev/null 2>&1 && echo "$(GREEN)OK: swiftc found$(NC)" || (echo "$(RED)ERROR: swiftc not found$(NC)" && exit 1)
	@osascript -e 'do shell script "sw_vers -productVersion"' > /dev/null 2>&1 && echo "$(GREEN)OK: macOS detected$(NC)" || (echo "$(RED)ERROR: Not running on macOS$(NC)" && exit 1)
	@echo "$(GREEN)System check passed$(NC)"

# Debug info
.PHONY: debug
debug:
	@echo "APP_NAME=$(APP_NAME)"
	@echo "SRC=$(SRC)"
	@echo "BUNDLE_ID=$(BUNDLE_ID)"
	@echo "VERSION=$(VERSION)"
	@echo "BUILD_DIR=$(BUILD_DIR)"
	@echo "APP_DIR=$(APP_DIR)"
	@echo "BUILT_BIN=$(BUILT_BIN)"
	@echo "MACOS_DEPLOYMENT_TARGET=$(MACOS_DEPLOYMENT_TARGET)"

# Help
.PHONY: help
help: info
	@echo ""
	@echo "$(BLUE)Available targets:$(NC)"
	@echo "  all        Build everything (default)"
	@echo "  app        Build the app bundle"
	@echo "  sign       Sign the app (ad-hoc)"
	@echo "  clean      Remove build artifacts"
	@echo "  distclean  Remove all build artifacts and generated files"
	@echo "  install    Build and install to /Applications"
	@echo "  uninstall  Remove from /Applications"
	@echo "  run        Build and run the app"
	@echo "  archive    Create a distributable zip archive"
	@echo "  check      Check system requirements"
	@echo "  debug      Print build configuration"
	@echo "  help       Show this help message"
	@echo ""
	@echo "$(BLUE)Examples:$(NC)"
	@echo "  make            - Build the app"
	@echo "  make install    - Build and install to /Applications"
	@echo "  make run        - Build and run"
	@echo "  make clean      - Remove build artifacts"
	@echo ""
