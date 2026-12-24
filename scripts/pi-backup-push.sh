#!/bin/bash
# Encrypts the latest backup with age and pushes it to a private GitHub repo.
# Only ciphertext is uploaded: the age private key is NOT on the Pi (only the public one).
# Settings in /etc/pi-backup.env:
#   BACKUP_REPO=git@github.com:user/backup-repo.git
#   BACKUP_KEY=/root/.ssh/backup_deploy        # deploy key with write access
#   BACKUP_KEEP_REMOTE=14
# age public key in /etc/pi-backup.age.pub.
# Message language: PI_LANG=es|en in /etc/pi-lang.env (default es).
set -u
if [ -z "${PI_LANG:-}" ] && [ -f /etc/pi-lang.env ]; then . /etc/pi-lang.env; fi
tx() { if [ "${PI_LANG:-es}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }   # tx "español" "english"

ENV=/etc/pi-backup.env
# shellcheck disable=SC1090
[ -f "$ENV" ] && . "$ENV"
[ -n "${BACKUP_REPO:-}" ] || { echo "pi-backup-push: $(tx "falta BACKUP_REPO en $ENV" "BACKUP_REPO is missing in $ENV")" >&2; exit 2; }
RECIPIENT_FILE=/etc/pi-backup.age.pub
[ -s "$RECIPIENT_FILE" ] || { echo "pi-backup-push: $(tx "falta $RECIPIENT_FILE" "$RECIPIENT_FILE is missing")" >&2; exit 2; }

KEY="${BACKUP_KEY:-/root/.ssh/backup_deploy}"
KEEP="${BACKUP_KEEP_REMOTE:-14}"
SRC_ROOT="${BACKUP_DIR:-/mnt/ssd/backups}"
WORK="$SRC_ROOT/.repo"
LOG="$SRC_ROOT/backup.log"
log() { echo "$(date '+%F %T') push: $*" >> "$LOG"; }

LATEST=$(find "$SRC_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20??????-??????' | sort | tail -1)
[ -n "$LATEST" ] || { log "ERROR: $(tx "no hay respaldo local que subir" "there is no local backup to upload")"; exit 1; }
NAME=$(basename "$LATEST")

export GIT_SSH_COMMAND="ssh -i $KEY -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
umask 077

if [ ! -d "$WORK/.git" ]; then
    rm -rf "$WORK"
    git clone -q "$BACKUP_REPO" "$WORK" 2>>"$LOG" || { log "ERROR: $(tx "no se pudo clonar el repo" "could not clone the repo")"; exit 1; }
fi
cd "$WORK" || exit 1
git config user.name "pi-backup"
git config user.email "pi-backup@users.noreply.github.com"
git fetch -q origin 2>/dev/null && git reset -q --hard origin/main 2>/dev/null || true

# Encrypt: tar of the backup directory -> age (public recipient only)
if ! tar -C "$SRC_ROOT" -cf - "$NAME" | age -R "$RECIPIENT_FILE" -o "$WORK/$NAME.tar.age"; then
    log "ERROR: $(tx "falló el cifrado" "encryption failed")"; exit 1
fi

# Keep only the latest $KEEP encrypted copies
ls -1 "$WORK"/20??????-??????.tar.age 2>/dev/null | sort | head -n -"$KEEP" | xargs -r rm -f

if [ "${PI_LANG:-es}" = en ]; then
    cat > "$WORK/README.md" <<'EOF'
# Encrypted Pi backups

`YYYYMMDD-HHMMSS.tar.age` files: encrypted with [age](https://age-encryption.org). They cannot be read without the private key.

Restore (with the private key matching the recipient, either an age key or an SSH ed25519 key):

    age -d -i PRIVATE_KEY -o backup.tar YYYYMMDD-HHMMSS.tar.age
    tar -xf backup.tar

The private key is NOT on the Pi nor in this repo. Keep it in a password manager.
EOF
else
    cat > "$WORK/README.md" <<'EOF'
# Respaldos cifrados del Pi

Archivos `AAAAMMDD-HHMMSS.tar.age`: cifrados con [age](https://age-encryption.org). Sin la clave privada no se pueden leer.

Restaurar (con la clave privada correspondiente al destinatario, sea clave de age o clave SSH ed25519):

    age -d -i CLAVE_PRIVADA -o respaldo.tar AAAAMMDD-HHMMSS.tar.age
    tar -xf respaldo.tar

La clave privada NO está en el Pi ni en este repo. Guárdala en un gestor de contraseñas.
EOF
fi

git add -A
if git diff --cached --quiet; then log "$(tx "sin cambios que subir" "nothing new to upload")"; exit 0; fi

# Single-commit history: it does not grow or pile up old versions
git checkout -q --orphan tmp-squash
git commit -q -m "$(tx "Respaldo" "Backup") $NAME"
git branch -M main
if git push -q --force origin main 2>>"$LOG"; then
    log "OK $NAME $(tx "subido" "uploaded") ($(du -h "$WORK/$NAME.tar.age" | cut -f1))"
    exit 0
fi
log "ERROR: $(tx "falló el push a GitHub" "push to GitHub failed")"
exit 1
