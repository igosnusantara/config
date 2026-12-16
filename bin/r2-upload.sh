#!/usr/bin/env bash
set -euo pipefail

LOCAL_DIR="/var/www/html"
BASE_R2="r2:repo"
LOG_FILE="$HOME/r2-upload.log"
STAGE_DIR=$(mktemp -d /tmp/r2_index_XXXXXX)

trap 'rm -rf "$STAGE_DIR"' EXIT

INDEX_ONLY=false
SINGLE_DIR=false
FROM_R2=false
ROOT_ONLY=false
TARGETS=()

log_msg() {
    echo "$1" | tee -a "$LOG_FILE"
}

show_help() {
    cat << 'HELP'
Penggunaan: r2-upload.sh [OPSI] [TARGET...]

Opsi:
  --local-dir <path>      Direktori repositori lokal sumber (default: /var/www/html)
  --bucket <remote:nama>  Target remote dan bucket R2 (default: r2:repo)
  --index-only            Lewati rclone sync file, hanya buat ulang & unggah index.html
  --single-dir            Hanya buat ulang index.html untuk direktori target tanpa rekursi ke sub-folder
  --from-r2               Baca struktur file & folder langsung dari bucket R2 (bukan lokal)
  --root-only             Hanya perbarui index.html di direktori akar (/)
  -h, --help              Tampilkan pesan bantuan ini

Contoh:
  r2-upload.sh iso android
  r2-upload.sh 26/epel/repodata
  r2-upload.sh --index-only --from-r2 26/bayu 26/elrepo
  r2-upload.sh --index-only --single-dir --from-r2 26
  r2-upload.sh --local-dir /srv/repo --bucket r2:staging-repo 26/bayu
HELP
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --local-dir)
            if [[ $# -lt 2 ]]; then
                echo "Error: --local-dir membutuhkan argumen path." >&2
                exit 1
            fi
            LOCAL_DIR="${2%/}"
            shift 2
            ;;
        --local-dir=*)
            LOCAL_DIR="${1#*=}"
            LOCAL_DIR="${LOCAL_DIR%/}"
            shift
            ;;
        --bucket)
            if [[ $# -lt 2 ]]; then
                echo "Error: --bucket membutuhkan argumen remote:bucket." >&2
                exit 1
            fi
            BASE_R2="${2%/}"
            shift 2
            ;;
        --bucket=*)
            BASE_R2="${1#*=}"
            BASE_R2="${BASE_R2%/}"
            shift
            ;;
        --index-only)
            INDEX_ONLY=true
            shift
            ;;
        --single-dir)
            SINGLE_DIR=true
            shift
            ;;
        --from-r2)
            FROM_R2=true
            shift
            ;;
        --root-only)
            ROOT_ONLY=true
            shift
            ;;
        -h|--help)
            show_help
            exit 0
            ;;
        *)
            TARGETS+=("${1%/}")
            shift
            ;;
    esac
done

if [[ -z "$LOCAL_DIR" || -z "$BASE_R2" ]]; then
    echo "Error: --local-dir dan --bucket tidak boleh kosong." >&2
    exit 1
fi

if [[ "$ROOT_ONLY" == "false" && ${#TARGETS[@]} -eq 0 ]]; then
    show_help
    exit 1
fi

if [[ ${#TARGETS[@]} -eq 1 && "${TARGETS[0]}" == "all" ]]; then
    TARGETS=("android" "cloud" "iso" "flatpak" "26")
fi

sync_repodata_atomic() {
    local src_dir="$1"
    local dst_dir="$2"
    log_msg "   * [Atomic Repodata] 1/3 Unggah berkas metadata (.zst/.xml) kecuali repomd.xml..."
    rclone copy "$src_dir/" "$dst_dir/" --exclude "repomd.xml" --exclude "index.html" --transfers 32 --checkers 32
    if [[ -f "$src_dir/repomd.xml" ]]; then
        log_msg "   * [Atomic Repodata] 2/3 Unggah repomd.xml paling akhir..."
        rclone copyto "$src_dir/repomd.xml" "$dst_dir/repomd.xml" --header-upload "Cache-Control: no-cache, must-revalidate"
    fi
    log_msg "   * [Atomic Repodata] 3/3 Bersihkan hash repodata lama di R2..."
    rclone sync "$src_dir/" "$dst_dir/" --exclude "index.html" --delete-after --transfers 32 --checkers 32
}

generate_single_dir_r2() {
    local rel_dir="$1"
    local r2_path="$BASE_R2/$rel_dir"
    local out_path="$STAGE_DIR/$rel_dir"
    local url_path="/$rel_dir/"
    [[ -z "$rel_dir" ]] && r2_path="$BASE_R2" && out_path="$STAGE_DIR" && url_path="/"

    local tmp_files="$STAGE_DIR/_single_files.json"
    local tmp_dirs="$STAGE_DIR/_single_dirs.json"

    if ! rclone lsjson --max-depth 1 --files-only --no-mimetype "$r2_path/" > "$tmp_files" 2>/dev/null; then
        echo "[]" > "$tmp_files"
    fi
    if ! rclone lsjson --max-depth 1 --dirs-only --no-mimetype "$r2_path/" > "$tmp_dirs" 2>/dev/null; then
        echo "[]" > "$tmp_dirs"
    fi

    local lsf_dirs
    lsf_dirs=$( (rclone lsf --dirs-only "$r2_path/" 2>/dev/null || true) | sed 's:/$::' )

    python3 - "$tmp_files" "$tmp_dirs" "$lsf_dirs" "$out_path" "$url_path" << 'PY_SINGLE'
import os, sys, json, html
from datetime import datetime, timezone, timedelta

TZ_WIB = timezone(timedelta(hours=7))
f_json, d_json, raw_lsf, out_dir, url_path = sys.argv[1:6]

with open(f_json, "r", encoding="utf-8") as ff:
    file_items = json.loads(ff.read().strip() or "[]")
with open(d_json, "r", encoding="utf-8") as df:
    dir_items = json.loads(df.read().strip() or "[]")

dirs_map = {}
for d in dir_items:
    name = d.get("Name", "").strip("/")
    if name:
        dirs_map[name] = d.get("ModTime", "")

for line in raw_lsf.splitlines():
    name = line.strip().strip("/")
    if name and name not in dirs_map:
        dirs_map[name] = ""

files = []
for item in file_items:
    fname = item.get("Name", "").strip("/")
    if fname and fname != "index.html":
        files.append({
            "Name": fname,
            "Size": item.get("Size", 0),
            "ModTime": item.get("ModTime", "")
        })

dirs = sorted(dirs_map.keys())
files = sorted(files, key=lambda x: x["Name"])

def compact_size(size):
    for unit in ['B', 'K', 'M', 'G']:
        if size < 1024.0:
            return f"{size:.1f}{unit}" if unit != 'B' else f"{int(size)}B"
        size /= 1024.0
    return f"{size:.1f}T"

def fmt_time(iso_str):
    if not iso_str:
        return "-"
    try:
        dt = datetime.fromisoformat(iso_str.replace("Z", "+00:00")).astimezone(TZ_WIB)
        return dt.strftime("%m/%d/%Y, %H:%M GMT+7")
    except Exception:
        return iso_str

def build_breadcrumb(path_str):
    parts = [p for p in path_str.strip("/").split("/") if p]
    links = ['<a href="/">repo</a>']
    acc = ""
    for p in parts:
        acc += f"/{p}"
        links.append(f'<a href="{html.escape(acc)}/">{html.escape(p)}</a>')
    return " / ".join(links)

rows = []
if url_path != "/":
    rows.append('<tr class="parent-row"><td><a href="../">../</a></td><td></td><td></td></tr>')
for d in dirs:
    d_esc = html.escape(d)
    d_mtime = fmt_time(dirs_map.get(d, ""))
    rows.append(f'<tr class="item-row" data-name="{d_esc.lower()}/"><td><a href="{d_esc}/">{d_esc}/</a></td><td>-</td><td>{d_mtime}</td></tr>')
for f in files:
    f_esc = html.escape(f['Name'])
    mtime = fmt_time(f.get('ModTime', ''))
    size_str = compact_size(f.get('Size', 0))
    rows.append(f'<tr class="item-row" data-name="{f_esc.lower()}"><td><a href="{f_esc}">{f_esc}</a></td><td>{size_str}</td><td>{mtime}</td></tr>')

breadcrumb_html = build_breadcrumb(url_path)

page = f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Index of {html.escape(url_path)}</title>
<style>
  body {{ font-family: monospace; margin: 2rem; color: #222; }}
  h2.breadcrumb {{ font-size: 1.25rem; margin-bottom: 1rem; }}
  .filter-bar {{ margin-bottom: 1rem; }}
  .filter-bar input {{ font-family: monospace; padding: 4px 8px; width: 280px; border: 1px solid #999; border-radius: 3px; }}
  table {{ border-collapse: collapse; width: 100%; max-width: 1040px; }}
  th, td {{ text-align: left; padding: 6px 12px; border-bottom: 1px solid #e2e2e2; }}
  th {{ border-bottom: 2px solid #ccc; }}
  a {{ text-decoration: none; color: #0366d6; }}
  a:hover {{ text-decoration: underline; }}
</style>
</head>
<body>
<h2 class="breadcrumb">{breadcrumb_html}</h2>
<div class="filter-bar">
  <label for="filterInput">Filter: </label>
  <input type="text" id="filterInput" placeholder="Filter..." autocomplete="off">
</div>
<table>
<thead><tr><th>Name</th><th>Size</th><th>Modified</th></tr></thead>
<tbody id="listingBody">
{''.join(rows)}
</tbody>
</table>
<script>
  const filterInput = document.getElementById('filterInput');
  const rows = document.querySelectorAll('#listingBody tr.item-row');
  filterInput.addEventListener('input', function() {{
    const q = this.value.trim().toLowerCase();
    for (let i = 0; i < rows.length; i++) {{
      const name = rows[i].getAttribute('data-name');
      rows[i].style.display = name.includes(q) ? '' : 'none';
    }}
  }});
</script>
</body>
</html>
"""
os.makedirs(out_dir, exist_ok=True)
with open(os.path.join(out_dir, "index.html"), "w", encoding="utf-8") as out:
    out.write(page)
PY_SINGLE
    rm -f "$tmp_files" "$tmp_dirs"
}

scan_and_render_subtree_r2() {
    local full_sub="$1"
    local label_prefix="$2"
    local tmp_json="$STAGE_DIR/_r2_tree_cur.json"

    log_msg "${label_prefix}Memindai & merender: $full_sub/ ($(date '+%H:%M:%S'))"
    if ! rclone lsjson -R --fast-list --files-only --checkers 64 --s3-list-chunk 1000 --no-mimetype --stats 2s --stats-one-line "$BASE_R2/$full_sub/" > "$tmp_json"; then
        echo "[]" > "$tmp_json"
    fi

    python3 - "$tmp_json" "$STAGE_DIR" "$full_sub" "$label_prefix" << 'PY_TREE'
import os, sys, json, html
from datetime import datetime, timezone, timedelta

TZ_WIB = timezone(timedelta(hours=7))
json_file, stage_dir, target_sub, prefix = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]

with open(json_file, "r", encoding="utf-8") as jf:
    raw = jf.read().strip()

items = json.loads(raw) if raw else []

all_dirs = {target_sub}
dir_children = {target_sub: set()}
dir_files = {target_sub: []}
file_count = 0

for item in items:
    rel_p = item.get("Path", "").strip("/")
    if not rel_p:
        continue
    full_rel = f"{target_sub}/{rel_p}"
    parts = full_rel.split("/")

    for i in range(1, len(parts) - 1):
        parent = "/".join(parts[:i])
        child = parts[i]
        all_dirs.add(parent)
        dir_children.setdefault(parent, set()).add(child)
        dir_files.setdefault(parent, [])

    fname = parts[-1]
    parent = "/".join(parts[:-1])
    all_dirs.add(parent)
    dir_children.setdefault(parent, set())
    dir_files.setdefault(parent, [])

    if fname != "index.html":
        file_count += 1
        dir_files[parent].append({
            "Name": fname,
            "Size": item.get("Size", 0),
            "ModTime": item.get("ModTime", "")
        })

def compact_size(size):
    for unit in ['B', 'K', 'M', 'G']:
        if size < 1024.0:
            return f"{size:.1f}{unit}" if unit != 'B' else f"{int(size)}B"
        size /= 1024.0
    return f"{size:.1f}T"

def fmt_time(iso_str):
    if not iso_str:
        return "-"
    try:
        dt = datetime.fromisoformat(iso_str.replace("Z", "+00:00")).astimezone(TZ_WIB)
        return dt.strftime("%m/%d/%Y, %H:%M GMT+7")
    except Exception:
        return iso_str

def build_breadcrumb(path_str):
    parts = [p for p in path_str.strip("/").split("/") if p]
    links = ['<a href="/">repo</a>']
    acc = ""
    for p in parts:
        acc += f"/{p}"
        links.append(f'<a href="{html.escape(acc)}/">{html.escape(p)}</a>')
    return " / ".join(links)

for d_path in sorted(all_dirs):
    out_dir = os.path.join(stage_dir, d_path)
    url_path = f"/{d_path}/"
    subdirs = sorted(dir_children.get(d_path, set()))
    files = sorted(dir_files.get(d_path, []), key=lambda x: x["Name"])

    rows = ['<tr class="parent-row"><td><a href="../">../</a></td><td></td><td></td></tr>']
    for d in subdirs:
        d_esc = html.escape(d)
        rows.append(f'<tr class="item-row" data-name="{d_esc.lower()}/"><td><a href="{d_esc}/">{d_esc}/</a></td><td>-</td><td>-</td></tr>')
    for f in files:
        f_esc = html.escape(f["Name"])
        mtime = fmt_time(f["ModTime"])
        size_str = compact_size(f["Size"])
        rows.append(f'<tr class="item-row" data-name="{f_esc.lower()}"><td><a href="{f_esc}">{f_esc}</a></td><td>{size_str}</td><td>{mtime}</td></tr>')

    breadcrumb_html = build_breadcrumb(url_path)
    page = f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Index of {html.escape(url_path)}</title>
<style>
  body {{ font-family: monospace; margin: 2rem; color: #222; }}
  h2.breadcrumb {{ font-size: 1.25rem; margin-bottom: 1rem; }}
  .filter-bar {{ margin-bottom: 1rem; }}
  .filter-bar input {{ font-family: monospace; padding: 4px 8px; width: 280px; border: 1px solid #999; border-radius: 3px; }}
  table {{ border-collapse: collapse; width: 100%; max-width: 1040px; }}
  th, td {{ text-align: left; padding: 6px 12px; border-bottom: 1px solid #e2e2e2; }}
  th {{ border-bottom: 2px solid #ccc; }}
  a {{ text-decoration: none; color: #0366d6; }}
  a:hover {{ text-decoration: underline; }}
</style>
</head>
<body>
<h2 class="breadcrumb">{breadcrumb_html}</h2>
<div class="filter-bar">
  <label for="filterInput">Filter: </label>
  <input type="text" id="filterInput" placeholder="Filter..." autocomplete="off">
</div>
<table>
<thead><tr><th>Name</th><th>Size</th><th>Modified</th></tr></thead>
<tbody id="listingBody">
{''.join(rows)}
</tbody>
</table>
<script>
  const filterInput = document.getElementById('filterInput');
  const rows = document.querySelectorAll('#listingBody tr.item-row');
  filterInput.addEventListener('input', function() {{
    const q = this.value.trim().toLowerCase();
    for (let i = 0; i < rows.length; i++) {{
      const name = rows[i].getAttribute('data-name');
      rows[i].style.display = name.includes(q) ? '' : 'none';
    }}
  }});
</script>
</body>
</html>
"""
    os.makedirs(out_dir, exist_ok=True)
    with open(os.path.join(out_dir, "index.html"), "w", encoding="utf-8") as out:
        out.write(page)

print(f"{prefix}  -> Selesai: {len(all_dirs)} index.html ({file_count} file) di {target_sub}/")
PY_TREE
    rm -f "$tmp_json"
}

flush_stage_sub_to_r2() {
    local rel_sub="$1"
    if [[ -d "$STAGE_DIR/$rel_sub" ]]; then
        log_msg "     -> Mengunggah index.html $rel_sub/ ke R2..."
        rclone copy "$STAGE_DIR/$rel_sub/" "$BASE_R2/$rel_sub/" \
          --header-upload "Cache-Control: no-cache, must-revalidate" \
          --no-traverse \
          --no-check-dest \
          --transfers 64 \
          --checkers 64 \
          --stats 2s \
          --stats-one-line \
          --log-file="$LOG_FILE" \
          --log-level INFO
        rm -rf "$STAGE_DIR/$rel_sub"
    fi
}

generate_recursive_r2() {
    local target_sub="$1"
    local r2_path="$BASE_R2/$target_sub"

    if [[ "$SINGLE_DIR" == "true" ]]; then
        log_msg "   * [--single-dir] Merender index.html tunggal R2: $target_sub/"
        generate_single_dir_r2 "$target_sub"
        return
    fi

    if [[ "$target_sub" == */* ]]; then
        scan_and_render_subtree_r2 "$target_sub" "   * "
        return
    fi

    log_msg "   * Memproses direktori induk R2: $target_sub/"
    generate_single_dir_r2 "$target_sub"
    if [[ "$target_sub" == "26" ]]; then
        rclone copyto "$STAGE_DIR/26/index.html" "$BASE_R2/26/index.html" \
          --header-upload "Cache-Control: no-cache, must-revalidate" \
          --no-check-dest \
          --log-file="$LOG_FILE" \
          --log-level INFO
        rm -f "$STAGE_DIR/26/index.html"
    fi

    local subdirs=()
    while IFS= read -r sd; do
        if [[ -n "$sd" ]]; then subdirs+=("$sd"); fi
    done < <( (rclone lsf -R --fast-list --files-only "$r2_path/" 2>/dev/null || true) | grep "/" | cut -d/ -f1 | sort -u )

    local total_sd=${#subdirs[@]}
    local idx_sd=0

    for sd in "${subdirs[@]}"; do
        idx_sd=$((idx_sd + 1))
        local full_sub="$target_sub/$sd"
        log_msg "   * [$idx_sd/$total_sd] Sub-folder R2: $full_sub/"

        local sub2=()
        while IFS= read -r sd2; do
            if [[ -n "$sd2" ]]; then sub2+=("$sd2"); fi
        done < <( (rclone lsf -R --fast-list --files-only "$BASE_R2/$full_sub/" 2>/dev/null || true) | grep "/" | cut -d/ -f1 | sort -u )

        if [[ ${#sub2[@]} -gt 0 && ( "$target_sub" == "26" || "$target_sub" == "flatpak" ) ]]; then
            generate_single_dir_r2 "$full_sub"
            local t2=${#sub2[@]}
            local i2=0
            for sd2 in "${sub2[@]}"; do
                i2=$((i2 + 1))
                local sub2_path="$full_sub/$sd2"
                case "$sub2_path" in
                    flatpak/repo/objects|flatpak/repo/deltas|flatpak/repo/delta-indexes|flatpak/repo/state|flatpak/repo/tmp)
                        log_msg "       [$i2/$t2] Dilewati (folder internal OSTree): $sub2_path/"
                        continue
                        ;;
                esac
                scan_and_render_subtree_r2 "$sub2_path" "       [$i2/$t2] "
            done
            if [[ "$target_sub" == "26" ]]; then
                flush_stage_sub_to_r2 "$full_sub"
            fi
        else
            scan_and_render_subtree_r2 "$full_sub" "     -> "
            if [[ "$target_sub" == "26" ]]; then
                flush_stage_sub_to_r2 "$full_sub"
            fi
        fi
    done
}

generate_local_tree() {
    local target_sub="$1"
    local scan_root="$LOCAL_DIR"
    [[ -n "$target_sub" ]] && scan_root="$LOCAL_DIR/$target_sub"

    python3 - "$LOCAL_DIR" "$STAGE_DIR" "$target_sub" "$SINGLE_DIR" << 'PY_LOCAL'
import os, sys, html
from datetime import datetime, timezone, timedelta

TZ_WIB = timezone(timedelta(hours=7))
local_root, stage_dir, target_sub, single_dir_str = sys.argv[1:5]
single_dir = (single_dir_str == "true")

start_dir = os.path.join(local_root, target_sub) if target_sub else local_root
if not os.path.isdir(start_dir):
    print(f"Direktori lokal tidak ditemukan: {start_dir}")
    sys.exit(1)

def compact_size(size):
    for unit in ['B', 'K', 'M', 'G']:
        if size < 1024.0:
            return f"{size:.1f}{unit}" if unit != 'B' else f"{int(size)}B"
        size /= 1024.0
    return f"{size:.1f}T"

def fmt_ts(ts):
    dt = datetime.fromtimestamp(ts, tz=timezone.utc).astimezone(TZ_WIB)
    return dt.strftime("%m/%d/%Y, %H:%M GMT+7")

def build_breadcrumb(path_str):
    parts = [p for p in path_str.strip("/").split("/") if p]
    links = ['<a href="/">repo</a>']
    acc = ""
    for p in parts:
        acc += f"/{p}"
        links.append(f'<a href="{html.escape(acc)}/">{html.escape(p)}</a>')
    return " / ".join(links)

count = 0
for cur_root, dirs, files in os.walk(start_dir):
    rel_path = os.path.relpath(cur_root, local_root)
    rel_path = "" if rel_path == "." else rel_path.replace("\\", "/")

    if rel_path.startswith("flatpak/repo/") and any(
        rel_path == f"flatpak/repo/{x}" or rel_path.startswith(f"flatpak/repo/{x}/")
        for x in ("objects", "deltas", "delta-indexes", "state", "tmp")
    ):
        dirs[:] = []
        continue

    dirs_sorted = sorted(dirs)
    files_sorted = sorted(f for f in files if f != "index.html")
    url_path = f"/{rel_path}/" if rel_path else "/"

    rows = []
    if url_path != "/":
        rows.append('<tr class="parent-row"><td><a href="../">../</a></td><td></td><td></td></tr>')
    for d in dirs_sorted:
        d_esc = html.escape(d)
        try:
            dm = fmt_ts(os.path.getmtime(os.path.join(cur_root, d)))
        except OSError:
            dm = "-"
        rows.append(f'<tr class="item-row" data-name="{d_esc.lower()}/"><td><a href="{d_esc}/">{d_esc}/</a></td><td>-</td><td>{dm}</td></tr>')
    for f in files_sorted:
        f_esc = html.escape(f)
        fpath = os.path.join(cur_root, f)
        try:
            st = os.stat(fpath)
            sz = compact_size(st.st_size)
            fm = fmt_ts(st.st_mtime)
        except OSError:
            sz, fm = "-", "-"
        rows.append(f'<tr class="item-row" data-name="{f_esc.lower()}"><td><a href="{f_esc}">{f_esc}</a></td><td>{sz}</td><td>{fm}</td></tr>')

    breadcrumb_html = build_breadcrumb(url_path)
    page = f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Index of {html.escape(url_path)}</title>
<style>
  body {{ font-family: monospace; margin: 2rem; color: #222; }}
  h2.breadcrumb {{ font-size: 1.25rem; margin-bottom: 1rem; }}
  .filter-bar {{ margin-bottom: 1rem; }}
  .filter-bar input {{ font-family: monospace; padding: 4px 8px; width: 280px; border: 1px solid #999; border-radius: 3px; }}
  table {{ border-collapse: collapse; width: 100%; max-width: 1040px; }}
  th, td {{ text-align: left; padding: 6px 12px; border-bottom: 1px solid #e2e2e2; }}
  th {{ border-bottom: 2px solid #ccc; }}
  a {{ text-decoration: none; color: #0366d6; }}
  a:hover {{ text-decoration: underline; }}
</style>
</head>
<body>
<h2 class="breadcrumb">{breadcrumb_html}</h2>
<div class="filter-bar">
  <label for="filterInput">Filter: </label>
  <input type="text" id="filterInput" placeholder="Filter..." autocomplete="off">
</div>
<table>
<thead><tr><th>Name</th><th>Size</th><th>Modified</th></tr></thead>
<tbody id="listingBody">
{''.join(rows)}
</tbody>
</table>
<script>
  const filterInput = document.getElementById('filterInput');
  const rows = document.querySelectorAll('#listingBody tr.item-row');
  filterInput.addEventListener('input', function() {{
    const q = this.value.trim().toLowerCase();
    for (let i = 0; i < rows.length; i++) {{
      const name = rows[i].getAttribute('data-name');
      rows[i].style.display = name.includes(q) ? '' : 'none';
    }}
  }});
</script>
</body>
</html>
"""
    out_dir = os.path.join(stage_dir, rel_path) if rel_path else stage_dir
    os.makedirs(out_dir, exist_ok=True)
    with open(os.path.join(out_dir, "index.html"), "w", encoding="utf-8") as out:
        out.write(page)
    count += 1
    if single_dir:
        dirs[:] = []

print(f"   * Selesai merender {count} index.html dari lokal: {url_path}")
PY_LOCAL
}

log_msg "############################################################"
log_msg "MULAI EKSEKUSI : $(date '+%Y-%m-%d %H:%M:%S WIB')"
log_msg "MODE           : $([[ "$INDEX_ONLY" == "true" ]] && echo "INDEX-ONLY" || echo "SYNC + INDEX")"
log_msg "SUMBER INDEX   : $([[ "$FROM_R2" == "true" ]] && echo "R2 ($BASE_R2)" || echo "LOKAL ($LOCAL_DIR)")"
log_msg "BUCKET TARGET  : $BASE_R2"
log_msg "TARGET         : $([[ "$ROOT_ONLY" == "true" ]] && echo "ROOT (/)" || echo "${TARGETS[*]}")"
log_msg "############################################################"

if [[ "$ROOT_ONLY" == "true" ]]; then
    if [[ "$FROM_R2" == "true" ]]; then
        generate_single_dir_r2 ""
    else
        SINGLE_DIR=true generate_local_tree ""
    fi
    rclone copyto "$STAGE_DIR/index.html" "$BASE_R2/index.html" \
      --header-upload "Cache-Control: no-cache, must-revalidate" \
      --no-check-dest
    log_msg "Selesai memperbarui index.html akar."
    exit 0
fi

if [[ "$FROM_R2" == "true" ]]; then
    generate_single_dir_r2 ""
else
    SINGLE_DIR=true generate_local_tree ""
fi
rclone copyto "$STAGE_DIR/index.html" "$BASE_R2/index.html" \
  --header-upload "Cache-Control: no-cache, must-revalidate" \
  --no-check-dest
rm -f "$STAGE_DIR/index.html"

total_targets=${#TARGETS[@]}
idx_t=0

for target in "${TARGETS[@]}"; do
    idx_t=$((idx_t + 1))
    log_msg "============================================================"
    log_msg "[$idx_t/$total_targets] Memproses target: $target ($(date '+%H:%M:%S'))"
    log_msg "============================================================"

    if [[ "$INDEX_ONLY" == "true" ]]; then
        log_msg "-> [1/3] Dilewati (--index-only aktif): tidak melakukan rclone sync file."
    else
        log_msg "-> [1/3] Sinkronisasi file lokal ($LOCAL_DIR/$target) ke R2 ($BASE_R2/$target)..."
        if [[ "$LOCAL_DIR/$target" == */repodata ]]; then
            sync_repodata_atomic "$LOCAL_DIR/$target" "$BASE_R2/$target"
        else
            rclone sync "$LOCAL_DIR/$target/" "$BASE_R2/$target/" \
              --exclude "index.html" --exclude "**/repodata/**" --exclude "repodata/**" \
              --transfers 32 --checkers 32
            while IFS= read -r rdir; do
                if [[ -n "$rdir" ]]; then
                    rel_rdir="${rdir#$LOCAL_DIR/$target/}"
                    sync_repodata_atomic "$rdir" "$BASE_R2/$target/$rel_rdir"
                fi
            done < <(find "$LOCAL_DIR/$target" -type d -name "repodata" 2>/dev/null | sort)
        fi
    fi

    log_msg "-> [2/3] Generate ulang index.html ($target)..."
    if [[ "$FROM_R2" == "true" ]]; then
        generate_recursive_r2 "$target"
    else
        generate_local_tree "$target"
    fi

    if [[ "$SINGLE_DIR" != "true" && "$target" == */* ]]; then
        parent_dir="${target%/*}"
        log_msg "   * Memperbarui indeks direktori induk: $parent_dir/index.html"
        if [[ "$FROM_R2" == "true" ]]; then
            generate_single_dir_r2 "$parent_dir"
        else
            SINGLE_DIR=true generate_local_tree "$parent_dir"
        fi
    fi

    log_msg "-> [3/3] Unggah index.html baru ke R2..."
    if [[ -d "$STAGE_DIR" ]] && [[ -n "$(ls -A "$STAGE_DIR" 2>/dev/null)" ]]; then
        rclone copy "$STAGE_DIR/" "$BASE_R2/" \
          --header-upload "Cache-Control: no-cache, must-revalidate" \
          --no-traverse \
          --no-check-dest \
          --transfers 64 \
          --checkers 64 \
          --stats 2s \
          --stats-one-line
        rm -rf "${STAGE_DIR:?}"/*
    fi
done

log_msg "SELESAI EKSEKUSI : $(date '+%Y-%m-%d %H:%M:%S WIB')"
