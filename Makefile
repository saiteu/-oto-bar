APP_NAME := NowPlayingBar
BUILD_DIR := .build/release
APP_DIR := $(BUILD_DIR)/$(APP_NAME).app
INSTALL_DIR := /Applications/$(APP_NAME).app

.PHONY: build run install uninstall clean

build:
	swift build -c release
	rm -rf "$(APP_DIR)"
	mkdir -p "$(APP_DIR)/Contents/MacOS"
	mkdir -p "$(APP_DIR)/Contents/Resources"
	cp Info.plist "$(APP_DIR)/Contents/Info.plist"
	cp "$(BUILD_DIR)/$(APP_NAME)" "$(APP_DIR)/Contents/MacOS/$(APP_NAME)"
	cp Resources/NowPlayingBar.icns "$(APP_DIR)/Contents/Resources/NowPlayingBar.icns"

run: build
	open "$(APP_DIR)"

install: build
	rm -rf "$(INSTALL_DIR)"
	cp -R "$(APP_DIR)" "$(INSTALL_DIR)"
	open "$(INSTALL_DIR)"

uninstall:
	rm -rf "$(INSTALL_DIR)"

clean:
	rm -rf .build
