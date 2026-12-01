#!/usr/bin/env bash
# Runs Flutter widget golden tests with the exact CJK faces the baselines were captured with.
#
# A stand-in CJK face (for example STHeiti *.ttc symlinked as NotoSansCJK-*.ttc under
# /private/tmp/dsh-test-fonts) draws every glyph slightly differently. Layout, line heights and
# hit targets stay identical, so the result reads as a 2-5% pixel diff over text and looks like a
# UI regression although nothing moved. Keep the baseline; fix the font directory instead.
#
#   tooling/ios/test-goldens.sh test/ui/apps/paw_agent_mobile_shell_test.dart
#   FLUTTER=/Users/zhangwei/flutter/bin/flutter tooling/ios/test-goldens.sh <args...>
#
# Font directory order: $DSH_TEST_FONT_DIR, else $HOME/.cache/dsh-go-test-fonts,
# else /usr/share/fonts/noto-cjk. The files are pinned by SHA-256 because the goldens are only
# valid for one Noto Sans CJK release; set ALLOW_FONT_DRIFT=1 after a reviewed font upgrade.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLUTTER="${FLUTTER:-flutter}"

# Noto Sans CJK (notofonts) faces used for every baseline in app/test/**/goldens.

font_dir="${DSH_TEST_FONT_DIR:-}"
if [ -z "$font_dir" ]; then
  if [ -d "$HOME/.cache/dsh-go-test-fonts" ]; then
    font_dir="$HOME/.cache/dsh-go-test-fonts"
  else
    font_dir=/usr/share/fonts/noto-cjk
  fi
fi

if [ ! -d "$font_dir" ]; then
  echo "test-goldens: no Noto Sans CJK directory at $font_dir" >&2
  echo "  put the real Noto Sans CJK Light/Regular/Bold .ttc there, or set DSH_TEST_FONT_DIR." >&2
  exit 2
fi

drift=0
check_face() { # <file name> <sha256>
  local file="$font_dir/$1" actual
  if [ ! -f "$file" ]; then
    echo "test-goldens: $file is missing" >&2
    exit 2
  fi
  actual="$(shasum -a 256 "$file" | cut -d' ' -f1)"
  if [ "$actual" != "$2" ]; then
    echo "test-goldens: $file is not the release the goldens were captured with" >&2
    echo "  expected $2" >&2
    echo "  actual   $actual" >&2
    drift=1
  fi
}

check_face NotoSansCJK-Light.ttc 872def437cf8b9c41bf1736da891e34a8c25b764c0c4a51418d3745570660f42
check_face NotoSansCJK-Regular.ttc b76b0433203017ca80401b2ee0dd69350349871c4b19d504c34dbdd80541690a
check_face NotoSansCJK-Bold.ttc faa5f3656a78b2e2d450d27fe8382c778bc2b6bb5ea29c986664a6a435056ceb

if [ "$drift" -ne 0 ]; then
  if [ "${ALLOW_FONT_DRIFT:-0}" != "1" ]; then
    echo "test-goldens: refusing to compare. A substituted or upgraded face fails every golden." >&2
    echo "  point DSH_TEST_FONT_DIR at the real Noto Sans CJK (e.g. \$HOME/.cache/dsh-go-test-fonts)," >&2
    echo "  or set ALLOW_FONT_DRIFT=1 when the font upgrade is intentional and baselines are reviewed." >&2
    exit 2
  fi
  echo "test-goldens: WARNING font drift allowed; baseline comparison is only indicative" >&2
fi

echo "test-goldens: fonts $font_dir"
if ! command -v "$FLUTTER" >/dev/null 2>&1; then
  echo "test-goldens: flutter not found on PATH; set FLUTTER=/path/to/flutter/bin/flutter" >&2
  exit 2
fi
export DSH_TEST_FONT_DIR="$font_dir"
cd "$ROOT/app"
exec "$FLUTTER" test --no-pub "$@"
