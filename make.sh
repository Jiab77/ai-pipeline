#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2336
# ==============================================================================
# make.sh — Create single binary file 'aide.run'
# ==============================================================================
# Simple 'makeself' wrapper.
#
# Author: Jiab77
# Collaborators: Jarvis / Claude
# Version: 0.0.3
# ==============================================================================

# Clean existing artifacts
echo -e "\n[+] Cleaning existing build artifacts...\n"
rm -rf build dist

# Create build folder
echo -e "\n[+] Creating build folder...\n"
mkdir -pv build dist

# Copy required files and folders
echo -e "\n[+] Copying required files and folders...\n"
cp -rv {config,llm,engines,lib,plugins,skills,tools} build/
cp -v AGENTS.md cli.sh core.sh tools.sh build/

# Remove useless files
echo -e "\n[+] Removing useless files...\n"
rm -fv build/config/providers.biollm.json
rm -fv build/config/providers.old.json
rm -fv build/config/state.json
rm -fv build/config/*.conf
rm -fv build/skills/trading.md
rm -rf build/plugins/trading

# Run 'makeself' to create the 'aide.run' file
# - Target: persistent XDG data dir (expanded at run time), not a cache dir:
#   'data/' (memory, keys, history) lives next to the code and must survive cache cleaners.
#   Every run re-extracts the archive there; 'data/' and 'config/state.json' are not in it.
# - SHA-256 embedded in the archive: users check it with './aide.run --check'
echo -e "\n[+] Creating 'aide.run' binary with 'makeself'...\n"
makeself --notemp --sha256 --target '${XDG_DATA_HOME:-$HOME/.local/share}/aide' --gzip --complevel 9 build dist/aide.run "A.I.D.E. Bash Pipeline" ./cli.sh || exit 1

# Detached checksum, published with the release
echo -e "\n[+] Writing 'dist/SHA256SUMS'...\n"
(cd dist && sha256sum aide.run > SHA256SUMS && cat SHA256SUMS)
