# Disposable Debian 13 test box for this repo. Run via `make container`.
#
# The user `tester` gets normal password sudo (password: tester), NOT
# NOPASSWD: a NOPASSWD rule would skip PAM, and FIDO, entirely.
# No USB keys are visible inside; it tests everything except the key itself.
FROM debian:trixie-slim

# Only what is needed to run make and the tests, plus Helix (`hx`) as an
# editor. FIDO dependencies are left out on purpose so `make doctor` and
# `make install` can be tried for real.
# Package lists are kept so `make install` can install them without
# `apt-get update`.
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        sudo make python3 hx \
    && useradd --create-home --shell /bin/bash --groups sudo tester \
    && echo 'tester:tester' | chpasswd

USER tester
WORKDIR /src
CMD ["bash"]
