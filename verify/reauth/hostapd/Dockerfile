# hostapd 2.12 を RADIUS 認証サーバー（EAP-AKA / EAP-AKA'）として動かすイメージ。
# 端末が仮名と再認証 ID をどう使うかの基準を取るために使う（verify/reauth/hostapd/README.md）。
FROM debian:13.7-slim AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends gcc make libc6-dev libsqlite3-dev git ca-certificates \
 && rm -rf /var/lib/apt/lists/*
ARG HOSTAP_TAG=hostap_2_12
ARG HOSTAP_COMMIT=831364bf02710ad09c2f27d3efa92abeeb5634c0
RUN git -c advice.detachedHead=false clone --depth 1 --branch "$HOSTAP_TAG" https://w1.fi/hostap.git /src \
 && test "$(git -C /src rev-parse HEAD)" = "$HOSTAP_COMMIT"
COPY hostapd.build.config /src/hostapd/.config
RUN make -C /src/hostapd -j"$(nproc)" hostapd hlr_auc_gw

FROM debian:13.7-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends libsqlite3-0 sqlite3 tcpdump \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/hostapd/hostapd /src/hostapd/hlr_auc_gw /usr/local/bin/
