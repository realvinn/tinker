# Glass lint, run by `make lint`: flags tinted Liquid Glass in Swift sources.
#
#     awk -f Tools/glass-lint.awk FILE...     prints file:line: for each hit, exits 1 if any
#
# The rule is in Sources/TinkerApp/Support/Glass.swift. A glass tint is not an alpha overlay:
# the glass pipeline saturates it, so tinted window- or panel-sized glass washes the whole surface
# in the hue (f6daaf6, where even a 12% accent did). Colour belongs on controls; only knob-sized
# glass may carry a tint. Two spellings are flagged:
#   - a SwiftUI Glass value that is tinted: `.regular.tint(`, `.clear.interactive().tint(`,
#     `Glass.identity.tint(`, wherever it appears (`.glassEffect(…)`, `.buttonStyle(.glass(…))`,
#     a stored Glass), including a chain split over any number of lines (Swift carries a chain
#     onto a line that starts with `.`, so such a line is read as part of the statement above);
#   - `tintColor =` in a file whose code names NSGlassEffectView (AppKit's only other
#     `tintColor`, on NSRefreshController, is left alone that way).
# `.tint(nil)` and `tintColor = nil` remove a tint and pass. A `.tint(…)` on a control or a view
# (`.buttonStyle(.glassProminent).tint(.red)`) is not glass and passes.
#
# Code is read the way the compiler reads it: comments (including nested block comments) and
# string literals (raw, multi-line, with their interpolations read as code) are skipped, so prose,
# docs and log text never trip it.
#
# Allowlist a knob-sized glass with a comment containing `glass-tint-ok`, saying what it is, either
# on the flagged line or alone on the line directly above it:
#     // glass-tint-ok: 22 pt record knob
#     .glassEffect(.regular.tint(.red), in: .circle)
# A marker after code covers that line only, so a tinted knob can't wave through the panel on the
# next line. For a Glass value split over lines, a marker on (or alone above) the line it starts on
# also counts.
#
# POSIX awk only (macOS ships the one-true-awk): no gawk extensions.

function report(line, text) {
    printf "%s:%d: %s\n", file, line, text
    hits++
}

# Reports this file's `tintColor =` lines if its code named NSGlassEffectView anywhere.
function flush_file(   k) {
    if (glass_view) for (k = 1; k <= npending; k++) report(pending_line[k], pending_text[k])
    npending = 0
}

function push(what, hash_count) {
    nstack++
    kind[nstack] = what
    hashes[nstack] = hash_count
    parens[nstack] = 0
}

function hash_run(n,   s) {
    s = ""
    while (n-- > 0) s = s "#"
    return s
}

function trim(s) {
    sub(/^[[:space:]]+/, "", s)
    sub(/[[:space:]]+$/, "", s)
    return s
}

# 1 if the statement so far holds a tinted Glass value whose `.tint(` is on the current line (at or
# after `from`) and that is not allowlisted: neither the current line nor the line the value
# starts on is marked. `.tint(nil)` removes a tint and passes.
function unmarked_tint(s, from,   rest, offset, start, end, k) {
    rest = s
    offset = 0
    while (match(rest, /\.(regular|clear|identity)([[:space:]]*\.interactive[[:space:]]*\([^()]*\))*[[:space:]]*\.tint[[:space:]]*\(/)) {
        start = offset + RSTART
        end = start + RLENGTH - 1          # the `(` after `.tint`
        offset = end
        rest = substr(s, offset + 1)
        if (end < from || rest ~ /^[[:space:]]*nil[[:space:]]*\)/) continue
        for (k = nseg; k > 1 && seg_start[k] > start; k--) ;
        if (!seg_marked[k] && !seg_marked[nseg]) return 1
    }
    return 0
}

FNR == 1 {
    if (NR > 1) flush_file()
    file = FILENAME
    depth = 0          # block-comment nesting
    nstack = 0         # open string literals and interpolations, innermost last
    stmt = ""          # the statement so far: its lines' code, trimmed and joined
    nseg = 0           # its lines: where each starts in stmt, and whether a marker covers it
    alone_above = 0    # the line above had no code...
    comment_above = "" # ...and this comment
    glass_view = 0
}

{
    code = ""
    comment = ""
    line = $0
    n = length(line)
    i = 1
    # Most lines have nothing open and nothing that could open a comment or a string: take them
    # whole instead of a character at a time.
    if (!depth && !nstack && line !~ /["\/]/) {
        code = line
        i = n + 1
    }
    while (i <= n) {
        c = substr(line, i, 1)
        c2 = substr(line, i, 2)

        if (depth > 0) {
            if (c2 == "/*") { depth++; comment = comment c2; i += 2 }
            else if (c2 == "*/") { depth--; comment = comment c2; i += 2 }
            else { comment = comment c; i++ }
            continue
        }

        top = nstack ? kind[nstack] : "code"
        if (top == "str" || top == "multi") {
            h = hash_run(hashes[nstack])
            if (top == "str" && substr(line, i, 1 + length(h)) == "\"" h) {
                nstack--; i += 1 + length(h); continue
            }
            if (top == "multi" && substr(line, i, 3 + length(h)) == "\"\"\"" h) {
                nstack--; i += 3 + length(h); continue
            }
            if (substr(line, i, 1 + length(h)) == "\\" h) {
                # An escape; `\(` (or `\#(` in a raw string) opens an interpolation, which is code.
                i += 1 + length(h)
                if (substr(line, i, 1) == "(") { push("interp", 0); parens[nstack] = 1; code = code "(" }
                i++
                continue
            }
            i++
            continue
        }

        # Code: top level, or inside an interpolation.
        if (c2 == "//") { comment = comment substr(line, i); break }
        if (c2 == "/*") { depth = 1; comment = comment c2; i += 2; continue }
        if (c == "#" || c == "\"") {
            j = i
            while (substr(line, j, 1) == "#") j++
            if (substr(line, j, 1) == "\"") {
                if (substr(line, j, 3) == "\"\"\"") { push("multi", j - i); i = j + 3 }
                else { push("str", j - i); i = j + 1 }
                code = code "\"\""
                continue
            }
        }
        if (top == "interp") {
            if (c == "(") parens[nstack]++
            else if (c == ")" && --parens[nstack] == 0) { nstack--; code = code c; i++; continue }
        }
        code = code c
        i++
    }
    # A single-line string can't run past its line; drop it (and anything open inside it) so one
    # unbalanced quote can't hide the rest of the file.
    while (nstack > 0 && (kind[nstack] == "str" || (kind[nstack] == "interp" && nstack > 1 && kind[nstack - 1] == "str")))
        nstack--

    if (code ~ /NSGlassEffectView/) glass_view = 1
    marked = comment ~ /glass-tint-ok/ || (alone_above && comment_above ~ /glass-tint-ok/)
    stripped = trim(code)
    if (stripped != "") {
        if (stripped ~ /^\./ && nseg > 0) {
            seg_start[++nseg] = length(stmt) + 1
            stmt = stmt stripped
        } else {
            nseg = 1
            seg_start[1] = 1
            stmt = stripped
        }
        seg_marked[nseg] = marked
        if (stripped ~ /\.tint[[:space:]]*\(/ && unmarked_tint(stmt, seg_start[nseg]))
            report(FNR, $0)
        padded = " " code " "
        if (!marked && padded ~ /[^A-Za-z0-9_]tintColor[[:space:]]*=[^=]/ && padded !~ /tintColor[[:space:]]*=[[:space:]]*nil[^A-Za-z0-9_]/) {
            npending++
            pending_line[npending] = FNR
            pending_text[npending] = $0
        }
    }
    # A line without code (a comment, a blank line, a line inside a multi-line string) leaves the
    # statement open: Swift allows those between the links of a chain.
    alone_above = stripped == ""
    comment_above = comment
}

END {
    flush_file()
    if (hits) {
        print "error: the lines above tint Liquid Glass; big glass stays untinted (Sources/TinkerApp/Support/Glass.swift). A knob-sized glass may keep its tint with a `// glass-tint-ok: <what it is>` comment on the line, or alone on the line above."
        exit 1
    }
}
