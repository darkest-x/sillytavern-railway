FROM ghcr.io/sillytavern/sillytavern:latest
COPY config-bootstrap.yaml /opt/st-bootstrap.yaml
COPY s3sync.js /opt/s3sync.js
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh
# Railway container lacks /.dockerenv, so ST's is-docker() is false -> runtime webpack compile OOMs in 512MB.
# Create the marker so ST uses the image's pre-baked dist/_webpack and skips compilation.
RUN touch /.dockerenv
# Bake ST-WebDAV: server plugin into /plugins (needs enableServerPlugins, set by entrypoint)
# + frontend copy into third-party extensions dir. Survives redeploys; user-level copy in
# /data/default-user/extensions/ST-WebDAV (from backup) also stays.
RUN git clone --depth 1 https://github.com/zgy-beep/ST-WebDAV.git /home/node/app/plugins/st-webdav && \
    cd /home/node/app/plugins/st-webdav && npm install --omit=dev --no-audit --no-fund && \
    cp -r /home/node/app/plugins/st-webdav /home/node/app/public/scripts/extensions/third-party/ST-WebDAV

# --- third-party frontend extensions baked into the image (NOT on the 500MB volume) ---
# They live in /opt/st-ext; entrypoint symlinks them into data/default-user/extensions.
# Image layers are free on Railway, the volume is not. Never fail the build on a clone error:
# entrypoint only symlinks dirs that actually carry a manifest.json.
ARG ST_EXT_REV=1
RUN set -eu; mkdir -p /opt/st-ext; \
    get() { name="$1"; repo="$2"; tag="$3"; d="/opt/st-ext/$name"; \
      if [ -n "$tag" ]; then \
        git clone --depth 1 --branch "$tag" "$repo" "$d" || git clone --depth 1 "$repo" "$d" || true; \
      else \
        git clone --depth 1 "$repo" "$d" || true; \
      fi; \
      rm -rf "$d/.git" 2>/dev/null || true; \
      [ -f "$d/manifest.json" ] || echo "EXT MISSING: $name"; }; \
    get LittleWhiteBox       https://github.com/RT15548/LittleWhiteBox.git        v3.3.1; \
    get ST-Prompt-Template   https://github.com/zonde306/ST-Prompt-Template.git   ""; \
    get JS-Slash-Runner      https://github.com/N0VI028/JS-Slash-Runner.git       4.13.0; \
    df -h / ; du -sh /opt/st-ext/* 2>/dev/null || true

EXPOSE 8000
ENTRYPOINT ["/entrypoint.sh"]
