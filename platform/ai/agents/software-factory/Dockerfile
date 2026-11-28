# Matches the golang-adk digest kagent 1.0.1 pins
# (kagent/files/builtin-harness-images.json), which is also what the homelab's
# shared Harness uses (platform/ai/kubernetes/harness/kagent.yaml).
FROM ghcr.io/kagent-dev/kagent/golang-adk@sha256:d3b1151d39c529a6f921a58a995ff699963012001d2e5075f69bf613abebc24d

USER root

# Upstream runtime is alpine + bash/ca-certificates/git only. node, npm and
# python are not upstream and Dockerfile.full was deleted after 0.10.6.
RUN apk add --no-cache \
    nodejs \
    npm \
    python3 \
    make \
    g++ \
    openssh-client \
    && npm install --global pnpm@10.19.0 \
    && mkdir -p /data \
    && chown -R 65532:65532 /data

USER 65532:65532
WORKDIR /data
ENTRYPOINT ["/app"]
