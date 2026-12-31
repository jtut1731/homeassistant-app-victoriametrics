ARG BUILD_FROM=ghcr.io/home-assistant/base:latest
FROM $BUILD_FROM

COPY start-victoria-metrics /
COPY prometheus.tpl /
WORKDIR /data
ARG VERSION=v1.159.0

# Commands are separated with ";" because "set -e" does not stop on failures
# inside "&&" chains.
RUN /bin/bash -c 'set -exo pipefail; \
    case "$(uname -m)" in \
    x86_64) RELEASE_ARCH=amd64 ;; \
    aarch64) RELEASE_ARCH=arm64 ;; \
    *) echo "Unsupported architecture $(uname -m)"; exit 1 ;; \
    esac; \
    cd /tmp; \
    for NAME in victoria-metrics vmutils; do \
    FILE="$NAME-linux-$RELEASE_ARCH-$VERSION"; \
    URL="https://github.com/VictoriaMetrics/VictoriaMetrics/releases/download/$VERSION/$FILE"; \
    curl -fsSL --retry 5 -O "$URL.tar.gz" -O "${URL}_checksums.txt"; \
    grep -F " $FILE.tar.gz" "${FILE}_checksums.txt" | sha256sum -c -; \
    done; \
    tar xzf "victoria-metrics-linux-$RELEASE_ARCH-$VERSION.tar.gz" -C /; \
    tar xzf "vmutils-linux-$RELEASE_ARCH-$VERSION.tar.gz" -C / vmbackup-prod vmrestore-prod; \
    rm -f ./*.tar.gz ./*_checksums.txt'

RUN chmod a+x /victoria-metrics-prod
RUN chmod a+x /vmbackup-prod && ln -sf /vmbackup-prod /usr/local/bin/vmbackup
RUN chmod a+x /vmrestore-prod && ln -sf /vmrestore-prod /usr/local/bin/vmrestore
RUN chmod a+x /start-victoria-metrics

# Home Assistant can restart an unhealthy app, so the long start period leaves
# time for a slow restore or migration. HTTPS is for -tls in additionalArguments.
HEALTHCHECK --start-period=1h --start-interval=5s --interval=30s --timeout=10s --retries=5 \
    CMD curl -fsS http://127.0.0.1:8428/health || curl -fsSk https://127.0.0.1:8428/health || exit 1

CMD [ "/start-victoria-metrics"]
