ARG GSM_PANEL_BASE=debian:trixie-slim
ARG GSM_STEAM_BASE=xiaozhu674/game_container:steam-games-latest
ARG GSM_JDK21_BASE=eclipse-temurin:21-jdk-noble
ARG GSM_JDK25_BASE=eclipse-temurin:25-jdk-noble

FROM ${GSM_JDK21_BASE} AS jdk21
FROM ${GSM_JDK25_BASE} AS jdk25

FROM ${GSM_PANEL_BASE} AS panel
ARG GSM_IMAGE_REVISION
LABEL org.opencontainers.image.source="https://github.com/GSManagerXZ/GSManager4" \
      org.opencontainers.image.revision="${GSM_IMAGE_REVISION}" \
      org.opencontainers.image.title="GSManager 4 Panel"
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl mount \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 18600 gsm-panel \
    && useradd --uid 18600 --gid 18600 --no-create-home --home-dir /var/lib/gsm-panel --shell /usr/sbin/nologin gsm-panel \
    && install -d -m 0700 -o 18600 -g 18600 /var/lib/gsm-panel
COPY --chmod=0755 gsm-panel gsm-container /usr/local/bin/
COPY --chmod=0644 LICENSE-GSM-panel.txt /usr/share/doc/gsm-panel/copyright
ENV GSM_PANEL_LISTEN=0.0.0.0:2080
WORKDIR /
USER 18600:18600
EXPOSE 2080/tcp
VOLUME ["/var/lib/gsm-panel"]
ENTRYPOINT ["/usr/local/bin/gsm-container"]
CMD ["serve"]
HEALTHCHECK --interval=10s --timeout=8s --start-period=90s CMD ["/usr/local/bin/gsm-container", "health"]

FROM ${GSM_STEAM_BASE} AS all-in-one
ARG GSM_IMAGE_REVISION
ARG GSM_IMAGE_BUILD_ID
LABEL org.opencontainers.image.source="https://github.com/GSManagerXZ/GSManager4" \
      org.opencontainers.image.revision="${GSM_IMAGE_REVISION}" \
      org.opencontainers.image.title="GSManager 4 Panel + Agent" \
      io.gsmanager.image.build-id="${GSM_IMAGE_BUILD_ID}"
USER 0:0
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl jq tini \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 18600 gsm-panel && groupadd --gid 18610 gsm-data \
    && useradd --uid 18600 --gid 18600 --no-create-home --home-dir /var/lib/gsm-panel --shell /usr/sbin/nologin gsm-panel \
    && useradd --uid 18601 --gid 18610 --no-create-home --home-dir /var/lib/gsm-node/state --shell /usr/sbin/nologin gsm-agent \
    && useradd --uid 18602 --gid 18610 --no-create-home --home-dir /data --shell /usr/sbin/nologin gsm-runtime \
    && useradd --uid 18603 --gid 18610 --no-create-home --home-dir /data --shell /usr/sbin/nologin gsm-executor \
    && install -d -m 0700 -o 18600 -g 18600 /var/lib/gsm-panel \
    && install -d -m 0755 /var/lib/gsm-node /opt/gsm/jdk \
    && install -d -m 2770 -g 18610 /data
COPY --chmod=0755 gsm-panel gsm-container /usr/local/bin/
COPY --chmod=0755 gsm-agent gsm-file-executor /opt/gsm/
COPY --chmod=0644 suite.tar.gz file-bundle-digests image-id /opt/gsm/
COPY --chmod=0644 LICENSE-GSM-agent.txt LICENSE-GSM-panel.txt SOURCE.txt /usr/share/doc/gsmanager4/
COPY --from=jdk21 /opt/java/openjdk/ /opt/gsm/jdk/b8fe94e6-3993-47d2-8eae-292529abc027/
COPY --from=jdk25 /opt/java/openjdk/ /opt/gsm/jdk/4557f06b-0ba4-4577-a20f-9c4321dd75ef/
COPY --chmod=0755 register-jdk /tmp/register-jdk
RUN /tmp/register-jdk /opt/gsm/jdk/b8fe94e6-3993-47d2-8eae-292529abc027 21 \
    && /tmp/register-jdk /opt/gsm/jdk/4557f06b-0ba4-4577-a20f-9c4321dd75ef 25 \
    && rm /tmp/register-jdk \
    && test -x /opt/steamcmd/steamcmd.sh && test -x /opt/steamcmd/linux32/steamcmd \
    && test -r /opt/steamcmd/linux32/steamclient.so
ENV GSM_PANEL_LISTEN=0.0.0.0:2080 \
    GSM_CONTAINER_JDK_ROOT=/opt/gsm/jdk \
    GSM_CONTAINER_STEAMCMD_DIRECTORY=/opt/steamcmd
WORKDIR /
EXPOSE 2080/tcp
VOLUME ["/var/lib/gsm-panel", "/var/lib/gsm-node", "/data"]
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/gsm-container"]
CMD ["serve"]
HEALTHCHECK --interval=10s --timeout=8s --start-period=90s CMD ["/usr/local/bin/gsm-container", "health"]
