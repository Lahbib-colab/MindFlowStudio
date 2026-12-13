#!/bin/bash
# Assemble src/web/index.html à partir des parties (+ numéro de version)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; V="$(cat "$ROOT/VERSION")"
cat "$ROOT"/src/web/part{1_head,2_body,2b_roadmap_ui,2c_rm_views,2d_github,3_js1,3b_icons,3c_js1b,3d_tasks,4_js2,5_js3,6_js4,6b_cable,7_js5,7b_roadmap,7c_rm_dnd,7d_rm_kanban,7e_rm_timeline,7f_rm_classes,7g_github,7h_update,7i_news,7j_links,8_end}.html | sed "s/__MF_VERSION__/$V/g" > "$ROOT/src/web/index.html"
