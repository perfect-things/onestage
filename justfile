# Run `just` to list recipes.

[private]
default:
    @just --list

# Build and sign OneWindow.app
build:
    scripts/build.sh

# Run unit tests
test *args:
    swift test {{args}}

# Build, quit any running OneWindow, and launch the fresh bundle
run: build
    -pkill -x OneWindow
    open OneWindow.app

# Create the self-signed "OneWindow Development" identity (once)
signing-identity:
    scripts/make-signing-identity.sh

# Remove build products
clean:
    rm -rf .build OneWindow.app
