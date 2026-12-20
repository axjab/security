# Disposable Debian 13 test box for this repo. Run via `make shell`.
#
# The user `tester` gets normal password sudo (password: tester), NOT
# NOPASSWD: a NOPASSWD rule would skip PAM, and FIDO, entirely.
# No USB keys are visible inside; it tests everything except the key itself.
FROM debian:trixie-slim

# What is needed to run make and the tests, the FIDO runtime dependencies
# (libpam-u2f, pamtester, fido2-tools) and Go (golang-go) for `make build`,
# preinstalled so tests start fast. Plus Helix (`hx`) as an editor.
# Since the dependencies are already present, `make install` here does not
# exercise its install-missing-packages step; to try that, remove one with
# `sudo apt-get remove` first.
# Package lists are kept so `make install` can install packages without
# `apt-get update`.
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        sudo make python3 hx \
        libpam-u2f pamtester fido2-tools golang-go \
    && useradd --create-home --shell /bin/bash --groups sudo tester \
    && echo 'tester:tester' | chpasswd

USER tester
WORKDIR /src
# /src is the repo, mounted read-only: build fido-auth somewhere writable.
# make and doctor both read BUILD_DIR from the environment.
ENV BUILD_DIR=/tmp/build
CMD ["bash"]
