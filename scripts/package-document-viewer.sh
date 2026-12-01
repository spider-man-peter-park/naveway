#!/bin/bash
set -euo pipefail
target="$1"
mkdir -p "$target"
install -m 644 Packaging/RichMarkdown/{index.html,render.js,style.css} Vendor/Markdown/*-LICENSE.txt "$target/"
for notice in Vendor/Markdown/*-notices-*.txt; do
    if [[ -f "$notice" ]]; then install -m 644 "$notice" "$target/"; fi
done
for renderer in markdown-it katex mermaid highlight; do
    gzip -dc "Vendor/Markdown/$renderer.js.gz" > "$target/$renderer.js"
done
