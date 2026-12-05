# AmneziaWG server: amneziawg-go (userspace) driven by awg-quick.
# Both versions come only from vpn.env through build args; there are no defaults.

FROM golang:1.25-trixie AS go
ARG AMNEZIAWG_GO_VERSION
RUN test -n "${AMNEZIAWG_GO_VERSION}" || { echo "AMNEZIAWG_GO_VERSION must be set (vpn.env)" >&2; exit 1; }
WORKDIR /src
RUN git clone --depth 1 --branch "${AMNEZIAWG_GO_VERSION}" https://github.com/amnezia-vpn/amneziawg-go . \
    && make \
    && mkdir -p /out \
    && install -m 0755 amneziawg-go /out/amneziawg-go

FROM debian:13-slim AS tools
ENV DEBIAN_FRONTEND=noninteractive
ARG AMNEZIAWG_TOOLS_VERSION
RUN test -n "${AMNEZIAWG_TOOLS_VERSION}" || { echo "AMNEZIAWG_TOOLS_VERSION must be set (vpn.env)" >&2; exit 1; }
RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential ca-certificates git \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
RUN git clone --depth 1 --branch "${AMNEZIAWG_TOOLS_VERSION}" https://github.com/amnezia-vpn/amneziawg-tools . \
    && make -C src \
    && make -C src install WITH_WGQUICK=yes WITH_BASHCOMPLETION=no WITH_SYSTEMDUNITS=no DESTDIR=/out

FROM debian:13-slim
ENV DEBIAN_FRONTEND=noninteractive
ARG AMNEZIAWG_GO_VERSION
ARG AMNEZIAWG_TOOLS_VERSION
ENV AMNEZIAWG_GO_VERSION=${AMNEZIAWG_GO_VERSION} AMNEZIAWG_TOOLS_VERSION=${AMNEZIAWG_TOOLS_VERSION}

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
      bash ca-certificates iproute2 iptables procps qrencode tini \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /etc/amneziawg \
    && chmod 700 /etc/amneziawg

COPY --from=go /out/amneziawg-go /usr/bin/amneziawg-go
COPY --from=tools /out/usr/bin/awg /out/usr/bin/awg-quick /usr/bin/
COPY container/*.sh /usr/local/bin/
RUN chmod 755 /usr/local/bin/entrypoint.sh /usr/local/bin/healthcheck.sh

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/usr/local/bin/entrypoint.sh"]

HEALTHCHECK --interval=15s --timeout=5s --retries=5 --start-period=10s \
  CMD ["/usr/local/bin/healthcheck.sh"]
