#!/usr/bin/env bash
# Repository health check for techtrip-claude-plugins. Read-only; exits non-zero on any failure.
#
# Usage: bash scripts/check.sh
set -eu
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT"
fails=0
ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }
warn() { printf 'warn  %s\n' "$1"; }

# 1. manifests parse
for f in .claude-plugin/marketplace.json plugins/*/.claude-plugin/plugin.json; do
    if python3 -m json.tool "$f" >/dev/null 2>&1; then ok "json $f"; else fail "json $f"; fi
done

# 2. each plugin: manifest name equals directory; version matches the dev-marketplace entry
for p in plugins/*/; do
    name="$(basename "$p")"; m="$p.claude-plugin/plugin.json"
    [ -f "$m" ] || { fail "$name: no .claude-plugin/plugin.json"; continue; }
    m_name="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["name"])' "$m")"
    [ "$m_name" = "$name" ] && ok "$name: manifest name matches directory" || fail "$name: manifest name '$m_name' != directory"
    m_ver="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' "$m")"
    e_ver="$(python3 -c 'import json,sys; d=json.load(open(".claude-plugin/marketplace.json")); print(next((e.get("version","") for e in d["plugins"] if e["name"]==sys.argv[1]), "<no entry>"))' "$name")"
    [ "$m_ver" = "$e_ver" ] && ok "$name: version $m_ver agrees with marketplace entry" || fail "$name: plugin.json $m_ver vs marketplace entry $e_ver"
    [ -f "$p/README.md" ] && ok "$name: README" || fail "$name: no README.md"
    [ -f "$p/CHANGELOG.md" ] && ok "$name: CHANGELOG" || fail "$name: no CHANGELOG.md"
    grep -q "^## \[\?$m_ver" "$p/CHANGELOG.md" 2>/dev/null && ok "$name: CHANGELOG has $m_ver" || warn "$name: CHANGELOG has no heading for $m_ver"
    # skills: frontmatter name equals directory; exactly one tour skill, not named brain-dump
    # (each TechTrip plugin names its own tour; the catalog's docs/packaging.md)
    [ -d "$p/skills/brain-dump" ] && fail "$name: a skill is named brain-dump; the tour takes a name of its own" || ok "$name: no skill named brain-dump"
    tours=0
    for s in "$p"skills/*/; do
        d="$(awk 'NR>1 && /^---/{exit} /^description:/{print}' "$s/SKILL.md" 2>/dev/null)"
        case "$d" in *"Teaching guide"*) ;; *) continue ;; esac
        tours=$((tours + 1)); tname="$(basename "$s")"
        case "$d" in *tour*) ok "$name/$tname: tour description carries \"tour\"" ;; *) fail "$name/$tname: tour description lacks \"tour\"" ;; esac
        case "$d" in *"how do I use"*) ok "$name/$tname: tour description carries \"how do I use\"" ;; *) fail "$name/$tname: tour description lacks \"how do I use\"" ;; esac
    done
    [ "$tours" -eq 1 ] && ok "$name: one tour skill" || fail "$name: $tours tour skills (a description starting \"Teaching guide\"); expected 1"
    for s in "$p"skills/*/; do
        sname="$(basename "$s")"; md="$s/SKILL.md"
        [ -f "$md" ] || { fail "$name/$sname: no SKILL.md"; continue; }
        fm="$(awk 'NR>1 && /^---/{exit} /^name:/{sub(/^name:[ \t]*/,""); print}' "$md")"
        [ "$fm" = "$sname" ] && ok "$name/$sname: frontmatter name matches" || fail "$name/$sname: frontmatter name '$fm' != directory"
        # Agent Skills limits, which Copilot CLI and other tools enforce: name 1-64
        # characters, description 1-1024 (the catalog's docs/packaging.md, section 5).
        dlen="$(awk 'NR>1 && /^---/{exit} /^description:/{sub(/^description:[ \t]*/,""); printf "%s", $0}' "$md" | wc -m | tr -d ' ')"
        [ "${#sname}" -le 64 ] || fail "$name/$sname: skill name is ${#sname} characters; the limit is 64"
        if [ "$dlen" -ge 1 ] && [ "$dlen" -le 1024 ]; then ok "$name/$sname: description is $dlen characters (limit 1024)"
        else fail "$name/$sname: description is $dlen characters; the limit is 1024"; fi
        # A skill that runs the plugin's script declares what it needs (packaging.md,
        # section 5). The tour teaches and runs nothing, so it carries no such line.
        case "$(awk 'NR>1 && /^---/{exit} /^description:/{print}' "$md")" in
            *"Teaching guide"*) ;;
            *) clen="$(awk 'NR>1 && /^---/{exit} /^compatibility:/{sub(/^compatibility:[ \t]*/,""); printf "%s", $0}' "$md" | wc -m | tr -d ' ')"
               if [ "$clen" -ge 1 ] && [ "$clen" -le 500 ]; then ok "$name/$sname: declares compatibility ($clen characters)"
               else fail "$name/$sname: must declare compatibility, 1 to 500 characters (has $clen)"; fi ;;
        esac
    done
done

# 3. bundled scripts compile / parse
for f in plugins/*/scripts/*.py; do
    [ -f "$f" ] || continue
    if python3 -m py_compile "$f" 2>/dev/null; then ok "py_compile $f"; else fail "py_compile $f"; fi
done
find plugins -name __pycache__ -type d -prune -exec rm -r {} + 2>/dev/null || true
for f in scripts/*.sh plugins/*/scripts/*.sh; do
    [ -f "$f" ] || continue
    if bash -n "$f" 2>/dev/null; then ok "syntax $f"; else fail "syntax $f"; fi
done

# 4. Claude Code's own validator, if available
if command -v claude >/dev/null 2>&1; then
    if out="$(claude plugin validate . 2>&1)"; then
        if printf '%s' "$out" | grep -q 'warning'; then warn "claude plugin validate passed with warnings"; else ok "claude plugin validate"; fi
    elif [ "$(printf '%s\n' "$out" | grep -c '❯')" -eq "$(printf '%s\n' "$out" | grep -c 'is reserved: it passes as one of Anthropic')" ]; then
        # Known and accepted: plugin names starting with "claude-" predate the reserved-name
        # rule (Claude Code 2.1.3xx). Deferred; see the catalog's ADR-006. Fail on anything else.
        warn "claude plugin validate: only the known reserved-name finding (claude- prefix); accepted for now"
    else fail "claude plugin validate"; printf '%s\n' "$out" | sed 's/^/      /'; fi
else
    warn "claude not on PATH; skipped claude plugin validate"
fi

echo
if [ "$fails" -eq 0 ]; then echo "check: all green"; else echo "check: $fails failure(s)"; exit 1; fi
