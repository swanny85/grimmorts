ARG NODE_IMAGE=node:24-bookworm-slim
ARG ELIXIR_IMAGE=elixir:1.20.1-otp-28-slim

FROM ${NODE_IMAGE} AS node

FROM ${ELIXIR_IMAGE}

ARG USERNAME=vscode
ARG USER_UID=1000
ARG USER_GID=${USER_UID}

ENV LANG=C.UTF-8 \
    MIX_HOME=/home/${USERNAME}/.mix \
    HEX_HOME=/home/${USERNAME}/.hex \
    PLAYWRIGHT_BROWSERS_PATH=/ms-playwright \
    PATH=/home/${USERNAME}/.mix/escripts:/usr/local/bin:${PATH}

COPY --from=node /usr/local/ /usr/local/
COPY assets/package.json assets/package-lock.json /tmp/grimmorts-assets/

RUN apt-get update \
    && apt-get install --yes --no-install-recommends \
      build-essential \
      ca-certificates \
      curl \
      git \
      inotify-tools \
      postgresql-client \
      procps \
      sudo \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid "${USER_GID}" "${USERNAME}" \
    && useradd --uid "${USER_UID}" --gid "${USER_GID}" --create-home --shell /bin/bash "${USERNAME}" \
    && echo "${USERNAME} ALL=(root) NOPASSWD:ALL" > "/etc/sudoers.d/${USERNAME}" \
    && chmod 0440 "/etc/sudoers.d/${USERNAME}" \
    && mkdir -p /workspace/grimmorts "/home/${USERNAME}/.mix" "/home/${USERNAME}/.hex" \
    && chown -R "${USERNAME}:${USERNAME}" /workspace "/home/${USERNAME}"

RUN cd /tmp/grimmorts-assets \
    && npm ci \
    && npx playwright install --with-deps chromium \
    && chmod -R a+rX /ms-playwright \
    && rm -rf /tmp/grimmorts-assets

USER ${USERNAME}
WORKDIR /workspace/grimmorts

RUN mix local.hex --force && mix local.rebar --force

CMD ["sleep", "infinity"]
