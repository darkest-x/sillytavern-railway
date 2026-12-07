FROM ghcr.io/sillytavern/sillytavern:latest
COPY config-bootstrap.yaml /opt/st-bootstrap.yaml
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
EXPOSE 8000
ENTRYPOINT ["/entrypoint.sh"]
