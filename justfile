set shell := ["bash", "-euo", "pipefail", "-c"]

# List the recipes
default:
    @just --list

# Install what a fresh clone needs
setup:
    cd raycast && npm ci

# Build the app, install it for this user and open it
dev:
    ./scripts/install.sh

# Run the Raycast extension in development mode
raycast-dev:
    cd raycast && npm run dev

# Run every check: the Swift tests, then the extension's tests, types, lint and build
check:
    swift test
    cd raycast && node --test tests/ && npm run typecheck && npm run lint && npm run build

# Push the committed raycast/ folder to the Raycast store fork: just publish-raycast "<commit message>" [branch]
[positional-arguments]
publish-raycast *args:
    ./scripts/publish-raycast.sh "$@"
