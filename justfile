# Run `just` to list recipes.

[private]
default:
    @just --list

# Build and sign OneStage.app
build:
    scripts/build.sh

# Run unit tests
test *args:
    swift test {{args}}

# Build, quit any running OneStage, and launch the fresh bundle
run: build
    -pkill -x OneStage
    open OneStage.app

# Create the self-signed "OneStage Development" identity (once)
signing-identity:
    scripts/make-signing-identity.sh

# Remove build products
clean:
    rm -rf .build OneStage.app
