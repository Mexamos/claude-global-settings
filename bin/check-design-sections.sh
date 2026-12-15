#!/bin/sh
set -u

DESIGN="${1:-}"
TEMPLATE="${2:-}"

if [ -z "$DESIGN" ] || [ ! -f "$DESIGN" ]; then
    echo "usage: check-design-sections.sh <design.md> [template.md]" >&2
    echo "exit 0: every mandatory section present and filled (a content table row or a line starting with 'Не применимо:')" >&2
    echo "exit 1: lists MISSING/EMPTY sections" >&2
    exit 2
fi

MANDATORY="Инварианты и их точки
Писатели и сериализация
Границы внешнего входа
Переиспользуемый код на пути денег
Исторические данные
Потребители и доставка
Decisions"

if [ -n "$TEMPLATE" ] && [ -f "$TEMPLATE" ]; then
    MANDATORY="$(grep '^## ' "$TEMPLATE" | sed 's/^## //' | grep -v -E '^(Context|Goals / Non-Goals|Risks / Trade-offs|Migration Plan)$')"
fi

REPORT="${TMPDIR:-/tmp}/check-design-sections.$$"
: > "$REPORT"

printf '%s\n' "$MANDATORY" | while IFS= read -r section; do
    [ -z "$section" ] && continue
    body="$(awk -v s="## $section" '
        $0 == s { inside = 1; next }
        inside && /^## / { exit }
        inside { print }
    ' "$DESIGN")"
    if [ -z "$body" ]; then
        if grep -q "^## $section" "$DESIGN"; then
            echo "EMPTY: $section" >> "$REPORT"
        else
            echo "MISSING: $section" >> "$REPORT"
        fi
        continue
    fi
    if [ "$section" = "Decisions" ]; then
        if ! printf '%s\n' "$body" | grep -v '^[[:space:]]*<!--' | grep -q '[^[:space:]]'; then
            echo "EMPTY: $section" >> "$REPORT"
        fi
        continue
    fi
    filled="$(printf '%s\n' "$body" \
        | grep -v '^[[:space:]]*<!--' \
        | grep -v '^|[- |]*$' \
        | grep -E '^\|.*[^|[:space:]].*\|[[:space:]]*$|^Не применимо:' \
        | grep -v -E '^\|[[:space:]]*(Инвариант|Состояние|Источник|Функция|Таблица|Изменяемый|Новые тесты)' || true)"
    if [ -z "$filled" ]; then
        echo "EMPTY: $section" >> "$REPORT"
    fi
done

if [ -s "$REPORT" ]; then
    cat "$REPORT" >&2
    rm -f "$REPORT"
    exit 1
fi
rm -f "$REPORT"
echo "design sections: ok"
exit 0
