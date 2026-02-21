# BarSignal build recipes

set shell := ["bash", "-cu"]

app_name := "BarSignal"
bundle_id := "com.rselbach.barsignal"
build_dir := ".build/release"
app_bundle := "BarSignal.app"

# default recipe
default: build

# build debug
build:
    swift build

# build release
release:
    swift build -c release

# clean build artifacts
clean:
    swift package clean
    rm -rf "{{app_bundle}}"

# package as .app bundle
package: release
    #!/usr/bin/env bash
    set -euo pipefail

    rm -rf "{{app_bundle}}"
    mkdir -p "{{app_bundle}}/Contents/MacOS"
    mkdir -p "{{app_bundle}}/Contents/Resources"
    mkdir -p "{{app_bundle}}/Contents/Frameworks"

    # copy executable
    cp "{{build_dir}}/{{app_name}}" "{{app_bundle}}/Contents/MacOS/"

    # copy Info.plist
    cp Sources/Info.plist "{{app_bundle}}/Contents/"

    # copy Sparkle.framework
    framework_path=$(find .build -name "Sparkle.framework" -type d | head -1)
    if [[ -n "$framework_path" ]]; then
        cp -R "$framework_path" "{{app_bundle}}/Contents/Frameworks/"
    fi

    # fix rpath for Sparkle
    if ! install_name_tool -add_rpath @executable_path/../Frameworks "{{app_bundle}}/Contents/MacOS/{{app_name}}"; then
        echo "Warning: unable to add Sparkle rpath. Validate executable linkage later."
    fi

    # copy app icon from asset catalog
    icon_src="Sources/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png"
    if [[ -f "$icon_src" ]]; then
        mkdir -p "{{app_bundle}}/Contents/Resources/AppIcon.iconset"
        for f in Sources/Assets.xcassets/AppIcon.appiconset/icon_*.png; do
            name=$(basename "$f" | sed 's/icon_/icon_/')
            cp "$f" "{{app_bundle}}/Contents/Resources/AppIcon.iconset/$name"
        done
        if ! iconutil -c icns "{{app_bundle}}/Contents/Resources/AppIcon.iconset" -o "{{app_bundle}}/Contents/Resources/AppIcon.icns"; then
            echo "Warning: iconutil failed; continuing without regenerated AppIcon.icns."
        fi
        rm -rf "{{app_bundle}}/Contents/Resources/AppIcon.iconset"
    fi

    echo "Created {{app_bundle}}"

# build and run
run: build
    swift run

# sign the app (ad-hoc)
sign: package
    codesign --force --sign - "{{app_bundle}}/Contents/Frameworks/Sparkle.framework" --deep
    codesign --force --sign - "{{app_bundle}}/Contents/MacOS/{{app_name}}"
    codesign --force --sign - "{{app_bundle}}"
    @echo "Signed {{app_bundle}} (ad-hoc)"

# sign with Developer ID
sign-release identity: package
    codesign --force --sign "{{identity}}" "{{app_bundle}}/Contents/Frameworks/Sparkle.framework" --deep
    codesign --force --sign "{{identity}}" "{{app_bundle}}/Contents/MacOS/{{app_name}}"
    codesign --force --sign "{{identity}}" "{{app_bundle}}"
    @echo "Signed {{app_bundle}} with Developer ID"

# run release build
run-release: sign
    open "{{app_bundle}}"
