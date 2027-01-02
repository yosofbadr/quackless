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

# Build release archives in dist/ (set APPLE_SIGN_IDENTITY and APPLE_NOTARY_* to sign and notarize)
[positional-arguments]
dist *args:
    ./scripts/dist.sh "$@"

# Install the Quackless Microphone HAL driver (requires sudo and restarts coreaudiod)
install-driver:
    ./scripts/install-driver.sh

# Remove the Quackless Microphone HAL driver (requires sudo and restarts coreaudiod)
uninstall-driver:
    ./scripts/uninstall-driver.sh

# Run the Raycast extension in development mode
raycast-dev:
    cd raycast && npm run dev

# Run every check: the HAL driver build, Swift tests, then the extension's tests, types, lint and build
check:
    ./scripts/build-driver.sh
    swift test
    cd raycast && node --test tests/ && npm run typecheck && npm run lint && npm run build
