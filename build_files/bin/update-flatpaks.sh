#!/usr/bin/env bash
# Aggiornamento quotidiano dei Flatpak installati (indipendente dalla build).
set -uo pipefail
flatpak update --noninteractive -y || true
