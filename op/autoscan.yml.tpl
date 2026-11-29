# Autoscan config template (op inject). Never put values here.
# Each op:// reference below (in double braces) is filled from 1Password item NasApps/nas-apps-local.
# References inside comments are filled too, so every field below must exist.
# Render it outside the repo (the output holds real values, mode 0600):
#   scripts/with-secrets.sh --inject op/autoscan.yml.tpl --out "${DOCKER_DIR}/autoscan/config.yml"
#   (or: npm run render:autoscan -- "${DOCKER_DIR}/autoscan/config.yml")

# <- processor ->

# override the minimum age to 30 minutes:
minimum-age: 5m

# <- triggers ->

# Protect your webhooks with authentication
# authentication:
#   username: autoscan
#   password: {{ op://NasApps/nas-apps-local/AUTOSCAN_WEBHOOK_PASSWORD }}

# port for Autoscan webhooks to listen on
port: 3030

triggers:
  lidarr:
    - name: lidarr # /triggers/lidarr
      priority: 3
      # rewrite:
      #   - from: ^/music/
      #     to: /data/media/music

  radarr:
    - name: radarr # /triggers/radarr
      priority: 3

  sonarr:
    - name: sonarr # /triggers/sonarr
      priority: 3

  inotify:
    - priority: 5

      # filter with regular expressions
      include:
        - ^/data/media/adult
        - ^/data/media/movies
        - ^/data/media/music
        - ^/data/media/tv
        - ^/data/media/tv-anime
      exclude:
        - '\.(pdf|png|jpg|jpeg|gif|bmp|ico)$'

      # rewrite inotify path to unified filesystem
      # rewrite:
      #       - from: ^/mnt/local/Media/
      #         to: /mnt/unionfs/Media/

      # local filesystem paths to monitor
      paths:
        - path: /data/media/

# <- targets ->

targets:
  plex:
    - url: http://10.25.0.11:32400 # URL of your Plex server
      token: {{ op://NasApps/nas-apps-local/AUTOSCAN_PLEX_TOKEN }}
      # rewrite:
      #   - from: /mnt/unionfs/Media/ # local file system
      #     to: /data/ # path accessible by the Plex docker container (if applicable)
