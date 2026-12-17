FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    bash coreutils findutils python3 libimage-exiftool-perl tzdata \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY media_rename.sh config.json ./

ENTRYPOINT ["/bin/bash", "/app/media_rename.sh"]