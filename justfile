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

# Regenerate the app icon from Resources/OneStage.icon (needs Xcode)
icon:
    scripts/make-icon.sh

# Create the self-signed "OneStage Development" identity (once)
signing-identity:
    scripts/make-signing-identity.sh

# Write release notes (Claude + app-store-changelog skill, then $EDITOR), bump the version,
# test, commit, tag and push; CI builds the release and updates the Homebrew cask
release version:
    #!/usr/bin/env bash
    set -euo pipefail
    notes=".github/release-notes/v{{version}}.md"
    # A notes file left by an aborted run is reused, so it doesn't count as dirty.
    [[ -z "$(git status --porcelain -- . ":!$notes")" ]] || { echo "✗ Working tree not clean" >&2; exit 1; }
    # CI can't run the tests: its macOS is older than the 27.3 they are built for.
    swift test
    if [[ ! -s "$notes" ]]; then
        # No tag before the first release: start from the first commit.
        since="$(git describe --tags --abbrev=0 2>/dev/null || git rev-list --max-parents=0 HEAD)"
        echo "Writing release notes for changes since $since…"
        mkdir -p "$(dirname "$notes")"
        # Through a temporary file: if Claude fails, its error must not be reused as the notes.
        draft="$(mktemp)"
        echo "Use the app-store-changelog skill to write release notes for OneStage {{version}} (a macOS window manager), covering every change since $since. This text goes on the GitHub release page. Reply with only the notes: Markdown, '- ' bullets, optionally under '### New' / '### Improved' / '### Fixed' headings, no title, no preamble, no questions. If nothing is user-facing, reply with one bullet saying so." \
            | claude -p --allowedTools "Skill Read Grep Glob Bash(git log:*) Bash(git diff:*) Bash(git show:*) Bash(.agents/skills/app-store-changelog/scripts/collect_release_changes.sh:*)" \
            > "$draft"
        mv "$draft" "$notes"
    fi
    ${EDITOR:-vi} "$notes"
    grep -q '[^[:space:]]' "$notes" || { echo "✗ $notes is empty; not releasing" >&2; exit 1; }
    build=$(( $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Info.plist) + 1 ))
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString {{version}}" -c "Set :CFBundleVersion $build" Info.plist
    git add "$notes"
    git commit -qam "OneStage {{version}}"
    git tag "v{{version}}"
    git push --atomic origin HEAD "v{{version}}"
    echo "✓ Pushed v{{version}}; follow the build with: gh run watch"

# Remove build products
clean:
    rm -rf .build OneStage.app
