#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# The app's look comes from one place: colours and type from AstarUI's Design/
# folder, icons from AstarCore's AstarIcon table, controls from AstarUI's
# Controls/ folder. That is what makes the Mac, the iPhone and Android match.
#
#   [icon]     A `systemName:`, `systemImage:` or `systemSymbolName:` argument
#              reads an icon's `.sfSymbol` and has no quote anywhere in it, a
#              choice such as `on ? "plus" : "minus"` included, outside
#              AstarIcon.swift. So a name held in a variable is refused too.
#              This rule reads the Mac shell (apps/macos/Sources) and AstarCore
#              as well.
#   [type]     No `.font(.caption)` or other system style, and no
#              `Color.secondary.opacity(`, outside Design/.
#   [control]  No stock Toggle, Slider, Stepper, TextField, SecureField, Picker,
#              DisclosureGroup or stock `.buttonStyle(.…)`, the spelling
#              `PlainButtonStyle()` and its like included, outside Controls/.
#              Only what works a serial interface or a vocoder stick, which
#              just a Mac has, keeps them.
#
# Shots/, which draws the stock controls beside astar's, is exempt from all of
# it. Lines that are only a comment are not read.
#
# The guard reads one line at a time and does not know Swift, so it can't see:
#   - a loose name in a choice that is inside brackets of its own, as in
#     `f(on ? icon.sfSymbol : name)`;
#   - a call, or an argument, split over several lines;
#   - a button style chosen by a condition, `.buttonStyle(on ? .plain : …)`;
#   - a colour that is neither `Color.secondary.opacity(` nor a font, such as
#     `.fill(.secondary.opacity(0.1))` or `.foregroundStyle(.orange)`.
#
# UI_LOOK_ROOT points the guard at another tree; `--self-test` builds small
# trees that each break one rule, and checks the guard says which.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ui=apps/macos/Packages/AstarUI/Sources/AstarUI
core=apps/macos/Packages/AstarCore/Sources/AstarCore

if [ "${1:-}" = "--self-test" ]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  cases=0
  failures=0

  # A tree with one allowed use of everything the rules look for.
  clean() {
    local t
    t="$(mktemp -d "$tmp/t.XXXXXX")"
    mkdir -p "$t/$core" "$t/$ui/Design" "$t/$ui/Controls" "$t/$ui/Shots" \
      "$t/$ui/SetupWizard" "$t/apps/macos/Sources/Shots"
    echo 'case .plus: Image(systemName: "plus")' > "$t/$core/AstarIcon.swift"
    printf '%s\n' '.font(.caption)' 'Color.secondary.opacity(0.06)' > "$t/$ui/Design/AstarColor.swift"
    printf '%s\n' 'TextField("a", text: $a)' '.buttonStyle(.plain)' > "$t/$ui/Controls/AstarTextField.swift"
    printf '%s\n' 'Image(systemName: "plus")' '.font(.caption)' 'Toggle("a", isOn: $a)' \
      > "$t/$ui/Shots/ControlGallery.swift"
    echo 'Label("a", systemImage: "plus")' > "$t/apps/macos/Sources/Shots/ShotRenderer.swift"
    echo 'NSImage(systemSymbolName: AstarIcon.asterisk.sfSymbol)' > "$t/apps/macos/Sources/StatusItemController.swift"
    for f in SerialView HardwareSettingsView VocoderStickList SetupWizard/WizardDongleStep; do
      echo 'Picker("a", selection: $a) {}' > "$t/$ui/$f.swift"
    done
    printf '%s\n' '#if os(macOS)' '    private struct ConfigSerialEditor: View {' \
      '        Stepper("a", value: $a)' '    }' '#endif' > "$t/$ui/SetupsView.swift"
    printf '%s\n' '// A Toggle("a") with .font(.caption) and systemImage: "plus".' \
      '    /// Not a Picker("a").' 'AstarIconView(.plus).font(.astar(.caption))' \
      'AstarSlider(value: $a)' 'PTTHardwarePicker(a: a)' '.buttonStyle(AstarButtonStyle(.normal))' \
      '.foregroundStyle(AstarColor.secondary)' \
      'Image(systemName: icon.sfSymbol).help("plus")' \
      'Label(b, systemImage: icon(a, b).sfSymbol, hint: "plus")' \
      'Image(systemName: on ? a.sfSymbol : off ? b.sfSymbol : c?.sfSymbol ?? d.sfSymbol)' \
      'Image(systemName: (on ? a : b).sfSymbol)' > "$t/$ui/CleanView.swift"
    echo "$t"
  }

  # expect pass|fail <name> <tree> [tag]
  expect() {
    local got=0
    cases=$((cases + 1))
    UI_LOOK_ROOT="$3" "$here/guard-ui-look.sh" > "$3.out" 2>&1 || got=$?
    if [ "$1" = pass ] && [ "$got" -ne 0 ]; then
      echo "self-test FAIL: $2 should pass:"; cat "$3.out"; failures=$((failures + 1))
    elif [ "$1" = fail ] && { [ "$got" -eq 0 ] || ! grep -qF -- "$4" "$3.out"; }; then
      echo "self-test FAIL: $2 should fail with $4:"; cat "$3.out"; failures=$((failures + 1))
    fi
  }

  # breaks <tag> <file> <line>: a clean tree with the line added.
  breaks() {
    local t
    t="$(clean)"
    echo "$3" >> "$t/$2"
    expect fail "$3 in $2" "$t" "$1"
  }

  expect pass "a clean tree" "$(clean)"
  breaks "[icon]" "$ui/CleanView.swift" 'Image(systemName: "plus")'
  breaks "[icon]" "$ui/CleanView.swift" 'Label("a", systemImage: "plus")'
  breaks "[icon]" "$ui/CleanView.swift" 'Image(systemName: a ? "plus" : "minus")'
  breaks "[icon]" "$ui/CleanView.swift" 'Label("a", systemImage: on ? "x" : "y")'
  breaks "[icon]" "$ui/CleanView.swift" 'Image(systemName: f(a, b) ? "x" : "y")'
  breaks "[icon]" "$ui/CleanView.swift" 'Image(systemName: s[a, b] == .c ? d.sfSymbol : "y")'
  breaks "[icon]" "$ui/CleanView.swift" 'a ? Image(systemName: b.sfSymbol) : Image(systemName: "y")'
  breaks "[icon]" "apps/macos/Sources/StatusItemController.swift" 'NSImage(systemSymbolName: a ? "x" : "y")'
  breaks "[icon]" "$ui/CleanView.swift" 'Image(systemName: symbol)'
  breaks "[icon]" "$ui/CleanView.swift" 'Label(a, systemImage: name(a, b), hint: c.sfSymbol)'
  breaks "[icon]" "$ui/CleanView.swift" 'Image(systemName: on ? icon.sfSymbol : name)'
  breaks "[icon]" "$ui/CleanView.swift" 'Image(systemName: on ? name : icon.sfSymbol)'
  breaks "[icon]" "$ui/CleanView.swift" 'Image(systemName: a ? b.sfSymbol : c.sfSymbol.isEmpty ? d : e.sfSymbol)'
  breaks "[icon]" "$ui/CleanView.swift" 'Image(systemName: icon?.sfSymbol ?? name)'
  breaks "[icon]" "$ui/Controls/AstarTextField.swift" 'Image(systemName: "plus")'
  breaks "[icon]" "$ui/SerialView.swift" 'Image(systemName: "plus")'
  breaks "[icon]" "$core/Network.swift" 'let a = b(systemImage: "plus")'
  breaks "[icon]" "apps/macos/Sources/StatusItemController.swift" 'NSImage(systemSymbolName: "asterisk")'
  breaks "[type]" "$ui/CleanView.swift" 'Text("a").font(.caption.monospaced())'
  breaks "[type]" "$ui/CleanView.swift" 'Text("a").font(.system(size: 10))'
  breaks "[type]" "$ui/CleanView.swift" '.background(Color.secondary.opacity(0.06))'
  breaks "[type]" "$ui/Controls/AstarTextField.swift" '.font(.body)'
  breaks "[type]" "$ui/HardwareSettingsView.swift" '.font(.title2)'
  for control in Toggle Slider Stepper TextField SecureField Picker DisclosureGroup; do
    breaks "[control]" "$ui/CleanView.swift" "    $control(\"a\")"
  done
  breaks "[control]" "$ui/CleanView.swift" 'DisclosureGroup {'
  breaks "[control]" "$ui/CleanView.swift" '.buttonStyle(.borderless)'
  for style in Plain Bordered BorderedProminent Borderless Link Default; do
    breaks "[control]" "$ui/CleanView.swift" ".buttonStyle(${style}ButtonStyle())"
  done
  breaks "[control]" "$ui/SetupsView.swift" 'Stepper("a", value: $a)'

  if [ "$failures" -ne 0 ]; then
    echo "FAIL: ui-look guard self-test ($failures)"
    exit 1
  fi
  echo "ui-look guard self-test: ok ($cases cases)"
  exit 0
fi

cd "${UI_LOOK_ROOT:-$here/..}"
fail=0

# Every line of the given files that is not only a comment, as file:line:text.
# ConfigSerialEditor, the part of SetupsView.swift only a Mac has, is left out
# when asked: it ends at the first brace as far in as its own first line.
code() {
  local skip="$1"
  shift
  awk -v skip="$skip" '
    FNR == 1 { inside = 0 }
    skip && /struct ConfigSerialEditor/ { inside = 1; match($0, /^ */); close_at = RLENGTH }
    inside { match($0, /^ */); if ($0 ~ /^ *}$/ && RLENGTH == close_at) inside = 0; next }
    /^[ \t]*\/\// { next }
    { print FILENAME ":" FNR ":" $0 }
  ' "$@"
}

# report <tag> <what to do instead> <lines>
report() {
  [ -n "$3" ] || return 0
  echo "FAIL $1 $2"
  echo "$3"
  fail=1
}

# The lines where a symbol's argument has a quote in it, or does not read
# `.sfSymbol`. The argument ends at the first comma or closing bracket that is
# not inside brackets of its own. Of a choice, `a ? b : c` or `a ?? b`, each
# thing it can be is read by itself, and the question is not.
loose_symbols() {
  awk '
    function is_loose(name) { return name ~ /[^ \t]/ && name !~ /\.sfSymbol/ }
    {
      rest = $0
      while (match(rest, /system(Name|Image|SymbolName):/)) {
        rest = substr(rest, RSTART + RLENGTH)
        depth = 0
        start = 1
        for (i = 1; i <= length(rest); i++) {
          c = substr(rest, i, 1)
          if (c == "\"") { print; next }
          if (c == "(" || c == "[" || c == "{") depth++
          else if (c == ")" || c == "]" || c == "}") { if (depth-- == 0) break }
          else if (c == "," && depth == 0) break
          else if (depth == 0 && substr(rest, i, 3) == " ? ") start = i + 3
          else if (depth == 0 && (substr(rest, i, 3) == " : " || substr(rest, i, 4) == " ?? ")) {
            if (is_loose(substr(rest, start, i - start))) { print; next }
            start = i + 3
          }
        }
        if (is_loose(substr(rest, start, i - start))) { print; next }
      }
    }
  '
}

swift_files() { find "$@" -name '*.swift' -not -path '*/Shots/*' | sort; }

all=()
while IFS= read -r f; do all+=("$f"); done < <(swift_files "$ui" "$core" apps/macos/Sources)
views=()
while IFS= read -r f; do views+=("$f"); done < <(swift_files "$ui")
[ "${#views[@]}" -gt 0 ] || { echo "FAIL: no Swift files under $ui"; exit 1; }

report "[icon]" "a symbol's name that is not an AstarIcon's: use AstarIcon" \
  "$(code "" "${all[@]}" | loose_symbols | grep -v "^$core/AstarIcon\.swift:" || true)"

styles='largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2|system'
report "[type]" "a font or a colour of its own: use .astar(…) and AstarColor" \
  "$(code "" "${views[@]}" | grep -v "^$ui/Design/" \
    | grep -E "\.font\((Font)?\.($styles)([^A-Za-z0-9]|\$)|Color\.secondary\.opacity\(" || true)"

stock='(^|[^A-Za-z0-9_])(Toggle|Slider|Stepper|TextField|SecureField|Picker|DisclosureGroup)\(|(^|[^A-Za-z0-9_])DisclosureGroup *\{|(^|[^A-Za-z0-9_])buttonStyle\((\.|(Plain|Bordered|BorderedProminent|Borderless|Link|Default)ButtonStyle\()'
report "[control]" "a stock control: use the one in Controls/" \
  "$(code 1 "${views[@]}" | grep -E "$stock" \
    | grep -vE "^$ui/(Controls/|(SerialView|HardwareSettingsView|VocoderStickList|SetupWizard/WizardDongleStep)\.swift:)" || true)"

[ "$fail" -eq 0 ] || exit 1
echo "ui-look guard: ok (${#views[@]} view files)"
