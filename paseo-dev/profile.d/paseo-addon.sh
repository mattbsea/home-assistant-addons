# shellcheck shell=bash
# Paseo Dev add-on: persistent, user-installable tool locations (see run.sh). Sourced by login shells.
export NPM_CONFIG_PREFIX="${HOME}/.npm-global"
# The Paseo CLI of the daemon build that runs (build-fork.sh keeps /data/paseo-dev/current on it).
for _paseo_dir in "${PASEO_APP_ROOT:-/data/paseo-dev/current}/packages/cli/bin" "${NPM_CONFIG_PREFIX}/bin" \
    "${HOME}/.bun/bin" "${HOME}/.cargo/bin" "${HOME}/.grok/bin" "${HOME}/.local/bin"; do
    case ":${PATH}:" in
        *":${_paseo_dir}:"*) ;;
        *) PATH="${_paseo_dir}:${PATH}" ;;
    esac
done
unset _paseo_dir
export PATH
